import AVFoundation
import Combine
import Foundation

@MainActor
final class AudioTools: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case tuner = "Tuner"
        case metronome = "Metronome"
        var id: Self { self }

        var icon: String {
            switch self {
            case .tuner: "waveform"
            case .metronome: "metronome"
            }
        }
    }

    enum TunerStatus: Equatable {
        case idle, requesting, listening, denied, reference
    }

    @Published private(set) var tunerStatus = TunerStatus.idle
    @Published private(set) var reading: PitchReading?
    @Published private(set) var isPlaying = false
    @Published private(set) var currentBeat: Int?
    @Published private(set) var errorMessage: String?

    var audioActive: Bool {
        tunerStatus == .listening || tunerStatus == .reference || isPlaying
    }

    private var reference = 440
    private var statusBeforeReference = TunerStatus.idle
    private var referenceTransition: Task<Void, Never>?
    private let session = AVAudioSession.sharedInstance()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var installedTap = false
    private var sessionIsActive = false
    private var tuningGeneration = UUID()
    private var beatTask: Task<Void, Never>?
    private var tapTimes: [TimeInterval] = []
    private let playbackSampleRate = 44_100.0

    func calibrate(to reference: Int) {
        self.reference = reference
        if tunerStatus == .reference {
            playReference()
        } else if let reading {
            self.reading = PitchReading(frequency: reading.frequency, reference: reference)
        }
    }

    func startTuner() async {
        stop()
        let generation = tuningGeneration
        tunerStatus = .requesting
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard tuningGeneration == generation, !Task.isCancelled else { return }
        guard allowed else {
            tunerStatus = .denied
            return
        }

        do {
            try session.setCategory(.record, mode: .measurement)
            try activateSession()

            let engine = AVAudioEngine()
            self.engine = engine
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioError.noInput }

            let stream = PitchStream { [weak self] frequency in
                Task { @MainActor in
                    guard let self, self.tuningGeneration == generation else { return }
                    self.reading = frequency.map {
                        PitchReading(frequency: $0, reference: self.reference, previous: self.reading)
                    }
                }
            }

            input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
                guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
                let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
                stream.append(samples, sampleRate: buffer.format.sampleRate)
            }
            installedTap = true
            engine.prepare()
            try engine.start()
            tunerStatus = .listening
        } catch {
            stop()
            errorMessage = "The microphone is unavailable. Check your audio input and try again."
        }
    }

    func playReference() {
        guard tunerStatus != .requesting else { return }
        let starting = tunerStatus != .reference
        if starting { statusBeforeReference = tunerStatus }

        do {
            if starting { try preparePlayback() }
            guard let player else { throw AudioError.noOutput }
            let tone = try Self.referenceTone(frequency: reference, format: player.outputFormat(forBus: 0))
            tunerStatus = .reference
            transitionReference(to: tone)
        } catch {
            stop()
            if statusBeforeReference == .denied { tunerStatus = .denied }
            errorMessage = "Couldn’t play the reference pitch. Check your audio output and try again."
        }
    }

    func stopReference() {
        guard tunerStatus == .reference else { return }
        transitionReference(to: nil)
    }

    static func referenceTone(frequency: Int, format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        // One second contains a whole number of A4 cycles at every calibration setting.
        let frames = AVAudioFrameCount(format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let samples = buffer.floatChannelData?[0] else { throw AudioError.noOutput }
        buffer.frameLength = frames
        let radiansPerFrame = 2 * Double.pi * Double(frequency) / format.sampleRate
        for frame in 0..<Int(frames) {
            samples[frame] = Float(sin(Double(frame) * radiansPerFrame))
        }
        return buffer
    }

    // Fade through silence before retuning or returning to microphone input.
    private func transitionReference(to tone: AVAudioPCMBuffer?) {
        referenceTransition?.cancel()
        referenceTransition = Task { [weak self] in
            guard let self, let player = self.player, !Task.isCancelled else { return }
            if player.isPlaying { await self.fade(player, to: 0) }
            guard !Task.isCancelled else { return }
            if let tone {
                player.volume = 0
                self.playLoop(tone, on: player)
                await self.fade(player, to: 0.2)
            } else {
                self.referenceTransition = nil
                if self.statusBeforeReference == .listening {
                    await self.startTuner()
                } else {
                    self.stop()
                    self.tunerStatus = self.statusBeforeReference
                }
            }
        }
    }

    private func fade(_ player: AVAudioPlayerNode, to volume: Float) async {
        let start = player.volume
        for step in 1...8 {
            guard !Task.isCancelled else { return }
            player.volume = start + (volume - start) * Float(step) / 8
            try? await Task.sleep(for: .milliseconds(4))
        }
    }

    func startMetronome(bpm: Int, beats: Int, accent: Bool) {
        do {
            try preparePlayback()
            scheduleBar(bpm: bpm, beats: beats, accent: accent)
        } catch {
            stop()
            errorMessage = "Audio playback is unavailable. Check your audio output and try again."
        }
    }

    private func preparePlayback() throws {
        stop()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try activateSession()

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        self.engine = engine
        self.player = player
        engine.attach(player)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: playbackSampleRate, channels: 1) else {
            throw AudioError.noOutput
        }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()
    }

    func updateMetronome(bpm: Int, beats: Int, accent: Bool) {
        guard isPlaying else { return }
        scheduleBar(bpm: bpm, beats: beats, accent: accent)
    }

    func registerTap(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int? {
        if let last = tapTimes.last {
            let interval = time - last
            if interval < 0.15 { return nil }
            if interval > 2.2 { tapTimes.removeAll(keepingCapacity: true) }
        }
        tapTimes.append(time)
        if tapTimes.count > 5 { tapTimes.removeFirst() }
        guard tapTimes.count >= 2, let first = tapTimes.first,
              let last = tapTimes.last, last > first else { return nil }
        return min(300, max(30, Int((60 * Double(tapTimes.count - 1) / (last - first)).rounded())))
    }

    func stop() {
        tuningGeneration = UUID()
        referenceTransition?.cancel()
        referenceTransition = nil
        beatTask?.cancel()
        beatTask = nil
        player?.stop()
        if installedTap { engine?.inputNode.removeTap(onBus: 0) }
        installedTap = false
        engine?.stop()
        player = nil
        engine = nil
        if sessionIsActive {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            sessionIsActive = false
        }
        isPlaying = false
        currentBeat = nil
        reading = nil
        errorMessage = nil
        tunerStatus = .idle
    }

    private func activateSession() throws {
        try session.setActive(true)
        sessionIsActive = true
    }

    private func playLoop(_ buffer: AVAudioPCMBuffer, on player: AVAudioPlayerNode) {
        player.stop()
        player.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
        player.play()
    }

    private func scheduleBar(bpm: Int, beats: Int, accent: Bool) {
        guard let player else { return }

        let framesPerBeat = playbackSampleRate * 60 / Double(bpm)
        let boundaries = (0...beats).map { Int((Double($0) * framesPerBeat).rounded()) }
        guard let frameCount = boundaries.last,
              let format = AVAudioFormat(standardFormatWithSampleRate: playbackSampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
              let channel = buffer.floatChannelData?[0] else {
            stop()
            errorMessage = "The metronome couldn’t prepare its audio. Try again."
            return
        }

        buffer.frameLength = AVAudioFrameCount(frameCount)
        for frame in 0..<frameCount { channel[frame] = 0 }

        let clickLength = Int(playbackSampleRate * 0.035)
        for (beat, start) in boundaries.dropLast().enumerated() {
            let downbeat = beat == 0 && accent
            let pitch = downbeat ? 1_760.0 : 1_150.0
            let gain = downbeat ? 0.78 : 0.56
            for frame in 0..<clickLength {
                let time = Double(frame) / playbackSampleRate
                let attack = min(1, time / 0.0008)
                let decay = pow(1 - Double(frame) / Double(clickLength), 4)
                channel[start + frame] = Float(gain * attack * decay * sin(2 * .pi * pitch * time))
            }
        }

        beatTask?.cancel()
        playLoop(buffer, on: player)
        isPlaying = true
        currentBeat = 0

        // Read the player clock so the markers follow the same timeline as the clicks.
        beatTask = Task { [weak self] in
            while !Task.isCancelled {
                if let renderTime = player.lastRenderTime,
                   let playerTime = player.playerTime(forNodeTime: renderTime),
                   playerTime.sampleTime >= 0 {
                    let frameInBar = Int(playerTime.sampleTime % Int64(frameCount))
                    let beat = boundaries.dropLast().lastIndex { $0 <= frameInBar }
                    if self?.currentBeat != beat { self?.currentBeat = beat }
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private enum AudioError: Error {
        case noInput, noOutput
    }
}
