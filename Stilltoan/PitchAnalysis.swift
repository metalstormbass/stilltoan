import Accelerate
import Foundation

struct PitchReading {
    private static let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]

    let frequency: Double
    let note: String
    let octave: Int
    let midiNote: Int
    let deviation: Double
    let inTune: Bool
    var cents: Int { Int(deviation.rounded()) }

    init(frequency: Double, reference: Int, previous: PitchReading? = nil) {
        self.frequency = frequency
        let position = 69 + 12 * log2(frequency / Double(reference))
        // A small overlap prevents the note name flipping at a semitone boundary.
        if let previous, abs(position - Double(previous.midiNote)) < 0.54 {
            midiNote = previous.midiNote
        } else {
            midiNote = Int(position.rounded())
        }
        note = Self.names[midiNote % 12]
        octave = midiNote / 12 - 1
        deviation = (position - Double(midiNote)) * 100
        let wasInTune = previous?.midiNote == midiNote && previous?.inTune == true
        inTune = abs(deviation) <= (wasInTune ? 4.5 : 3.0)
    }
}

struct PitchDetector {
    static let minimumFrequency = 23.0
    static let maximumFrequency = 2_200.0

    static func frequency(in samples: [Float], sampleRate: Double) -> Double? {
        guard !samples.isEmpty, sampleRate.isFinite, sampleRate > 0 else { return nil }
        let minimumLag = max(2, Int(sampleRate / maximumFrequency))
        let maximumLag = Int(ceil(sampleRate / minimumFrequency))
        let comparisonCount = Int(sampleRate * 0.072)
        guard minimumLag < maximumLag, samples.count > comparisonCount + maximumLag else { return nil }

        return samples.withUnsafeBufferPointer { window in
            guard let start = window.baseAddress else { return nil }
            let recent = start + samples.count - comparisonCount
            var rms: Float = 0
            vDSP_rmsqv(recent, 1, &rms, vDSP_Length(comparisonCount))
            guard rms >= 0.0006 else { return nil }

            // YIN compares the newest waveform with progressively older copies.
            var differences = [Float](repeating: 1, count: maximumLag + 2)
            var squaredDistances = differences
            var sum: Float = 0
            for lag in 1...(maximumLag + 1) {
                var difference: Float = 0
                vDSP_distancesq(recent, 1, recent - lag, 1, &difference, vDSP_Length(comparisonCount))
                squaredDistances[lag] = difference
                sum += difference
                if sum > 0 {
                    differences[lag] = difference * Float(lag) / sum
                }
            }

            guard let first = (minimumLag...maximumLag).first(where: {
                differences[$0] < 0.16 && differences[$0] < differences[$0 - 1]
                    && differences[$0] <= differences[$0 + 1]
            }) else { return nil }

            // A loud second or third harmonic can hide a bass string's fundamental.
            // Only switch if a longer period matches the waveform much more closely.
            var lag = first
            if first >= 24, differences[first] > 0.012 {
                for multiple in 2...3 {
                    // The overtone's minimum can be several samples away from
                    // the true multiple. Follow the trough to its local minimum.
                    let center = first * multiple
                    let radius = max(2, first / 12)
                    let upper = min(maximumLag, center + radius)
                    guard center - radius <= upper else { break }
                    let range = (center - radius)...upper
                    if let candidate = range.min(by: { differences[$0] < differences[$1] }),
                       differences[candidate] < differences[first] * 0.32,
                       differences[candidate] <= differences[candidate - 1],
                       differences[candidate] <= differences[candidate + 1] {
                        lag = candidate
                        break
                    }
                }
            }

            // Interpolate the raw minimum to avoid bias from the cumulative normalization.
            let left = squaredDistances[lag - 1]
            let middle = squaredDistances[lag]
            let right = squaredDistances[lag + 1]
            let curvature = left - 2 * middle + right
            let correction = curvature > 0 ? (left - right) / (2 * curvature) : 0
            let period = Double(lag) + Double(max(-0.5, min(0.5, correction)))
            let frequency = sampleRate / period
            // Allow for fractional-sample error at the ends of the tuning range.
            guard frequency >= minimumFrequency * 0.995, frequency <= maximumFrequency * 1.005 else { return nil }
            return min(maximumFrequency, max(minimumFrequency, frequency))
        }
    }
}

struct PitchTracker {
    static let interval = 0.020
    private var history: [Double] = []
    private var filtered: Double?
    private var missedFrames = 0

    mutating func update(_ frequency: Double?) -> Double? {
        // Measure pitch changes in cents so the response is consistent across octaves.
        missedFrames += 1
        if missedFrames >= 12 { filtered = nil }
        let held = filtered.map { exp2($0 / 1200) }
        guard let frequency else {
            history.removeAll(keepingCapacity: true)
            return held
        }

        let pitch = 1200 * log2(frequency)
        history.append(pitch)
        if history.count > 5 { history.removeFirst() }

        if let current = filtered, abs(pitch - current) < 45 {
            // Ignore brief outliers, then damp vibrato without slowing larger adjustments.
            let nearby = history.filter { abs($0 - current) < 45 }.sorted()
            guard nearby.count >= 3 else { return held }
            let change = nearby[nearby.count / 2] - current
            let gain = min(0.52, 0.085 + max(0, abs(change) - 5) / 55)
            if abs(change) > 0.5 {
                filtered = current + gain * change
            }
        } else {
            // Overtones can dominate a bass pluck for several frames. Require
            // a longer run of consistent estimates for jumps to a harmonic.
            let distance = abs(pitch - (filtered ?? pitch))
            let harmonic = [1200.0, 1901.96, 2400.0].contains { abs(distance - $0) < 45 }
            let required = harmonic ? 5 : 3
            let candidates = history.suffix(required)
            guard candidates.count == required,
                  candidates.allSatisfy({ abs($0 - pitch) < 35 }) else { return held }
            filtered = candidates.sorted()[required / 2]
        }
        missedFrames = 0
        return filtered.map { exp2($0 / 1200) }
    }
}

// Remove low rumble and attenuate pick noise before downsampling.
// Keep several overtones so a weak fundamental still has a recognizable period.
private struct BassFilter {
    private var baseline: Float = 0
    private var first: Float = 0
    private var second: Float = 0
    private let highPass: Float
    private let lowPass: Float

    init(sampleRate: Double) {
        highPass = Float(1 - exp(-2 * .pi * 16 / sampleRate))
        lowPass = Float(1 - exp(-2 * .pi * 550 / sampleRate))
    }

    mutating func process(_ sample: Float) -> Float {
        baseline += highPass * (sample - baseline)
        first += lowPass * (sample - baseline - first)
        second += lowPass * (first - second)
        return second
    }
}

struct PitchAnalyzer {
    private var filter: BassFilter?

    private var samples: [Float] = []
    private var sampleRate = 0.0
    private var tracker = PitchTracker()
    private var accumulated: Float = 0
    private var accumulatedCount = 0
    private(set) var frequency: Double?

    mutating func append(_ input: [Float], sampleRate: Double) {
        guard sampleRate.isFinite, sampleRate > 0 else { return }
        if self.sampleRate != sampleRate {
            self = PitchAnalyzer()
            filter = BassFilter(sampleRate: sampleRate)
            self.sampleRate = sampleRate
        }

        let decimation = max(1, Int(sampleRate / 22_050))
        let analysisRate = sampleRate / Double(decimation)
        let windowSize = Int(ceil(analysisRate * 0.12))
        let hop = max(1, Int((analysisRate * PitchTracker.interval).rounded()))

        // Preserve partial groups and overlapping windows across audio callbacks.
        for sample in input {
            accumulated += filter?.process(sample) ?? sample
            accumulatedCount += 1
            guard accumulatedCount == decimation else { continue }
            samples.append(accumulated / Float(decimation))
            accumulated = 0
            accumulatedCount = 0
            if samples.count == windowSize {
                let estimate = PitchDetector.frequency(in: samples, sampleRate: analysisRate)
                frequency = tracker.update(estimate)
                samples.removeFirst(hop)
            }
        }
    }
}

final class PitchStream {
    private let queue = DispatchQueue(label: "Stilltoan.pitch", qos: .userInitiated)
    private let onFrequency: (Double?) -> Void
    private var analyzer = PitchAnalyzer()

    init(onFrequency: @escaping (Double?) -> Void) {
        self.onFrequency = onFrequency
    }

    func append(_ input: [Float], sampleRate: Double) {
        queue.async { [self] in
            let previous = analyzer.frequency
            analyzer.append(input, sampleRate: sampleRate)
            if analyzer.frequency != previous {
                onFrequency(analyzer.frequency)
            }
        }
    }
}
