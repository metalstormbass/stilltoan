import AVFoundation
import SwiftUI
import UIKit

@main
struct StilltoanApp: App {
    var body: some Scene {
        WindowGroup {
            PracticeView()
                .preferredColorScheme(.dark)
        }
    }
}

struct PracticeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var audio = AudioTools()
    @State private var mode = AudioTools.Mode.tuner
    @State private var tempoIsDragging = false
    @State private var foreground = false
    @State private var paused = false
    @AppStorage("referencePitch") private var reference = 440
    @AppStorage("tempo") private var tempo = 100
    @AppStorage("beatsPerBar") private var beats = 4
    @AppStorage("accentDownbeat") private var accent = true

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    modePicker
                    switch mode {
                    case .tuner:
                        tuner
                    case .metronome:
                        metronome
                    }
                }
                .frame(maxWidth: 490)
                .padding(.horizontal, 22)
                .padding(.vertical, 20)
                .frame(minHeight: geometry.size.height, alignment: .top)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.top)
            .scrollIndicators(.hidden)
        }
        .background(Palette.background.ignoresSafeArea())
        .tint(Palette.signal)
        .onChange(of: reference, initial: true) { audio.calibrate(to: reference) }
        .onChange(of: scenePhase, initial: true) {
            // Permission prompts cause a temporary inactive phase.
            if scenePhase == .active { foreground = true }
            if scenePhase == .background { foreground = false }
        }
        .task(id: foreground ? mode : nil) {
            guard !Task.isCancelled else { return }
            if foreground && mode == .tuner && !paused {
                await audio.startTuner()
            } else {
                audio.stop()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if type == AVAudioSession.InterruptionType.began.rawValue { audio.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)) { _ in
            audio.stop()
        }
        .onChange(of: audio.audioActive) {
            UIApplication.shared.isIdleTimerDisabled = audio.audioActive
        }
        .onChange(of: tempo) {
            if !tempoIsDragging { updatePlayback() }
        }
        .onChange(of: beats) { updatePlayback() }
        .onChange(of: accent) { updatePlayback() }
    }

    private var header: some View {
        HStack(spacing: 13) {
            Image(systemName: "waveform")
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .frame(width: 48, height: 48)
                .background(Palette.signal, in: RoundedRectangle(cornerRadius: 15))
                .accessibilityHidden(true)
            Text("stilltoan")
                .font(.system(size: 32, weight: .semibold, design: .rounded))
                .tracking(-1.4)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
    }

    private var modePicker: some View {
        HStack(spacing: 5) {
            ForEach(AudioTools.Mode.allCases) { item in
                Button {
                    mode = item
                } label: {
                    Label(item.rawValue, systemImage: item.icon)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 45)
                        .padding(.horizontal, 5)
                        .foregroundStyle(mode == item ? Palette.ink : Palette.secondary)
                        .background {
                            if mode == item {
                                RoundedRectangle(cornerRadius: 12).fill(Palette.signal)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
        }
        .padding(5)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 17))
        .overlay {
            RoundedRectangle(cornerRadius: 17).strokeBorder(Palette.line)
                .allowsHitTesting(false)
        }
    }

    private var tuner: some View {
        let reading = audio.reading
        let playingTone = audio.tunerStatus == .reference
        let note = playingTone ? "A" : reading?.note
        let octave = playingTone ? 4 : reading?.octave
        let frequency = playingTone ? Double(reference) : reading?.frequency

        return VStack(spacing: 14) {
            VStack(spacing: 17) {
                HStack {
                    Text(playingTone ? "REFERENCE" : "AUTO")
                        .font(.caption.weight(.semibold))
                        .tracking(2)
                    Spacer()
                    Circle()
                        .fill(audio.tunerStatus == .listening ? Palette.signal : Palette.muted)
                        .frame(width: 7, height: 7)
                    Text(audio.tunerStatus == .listening ? "Listening" : "Mic off")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(Palette.secondary)

                VStack(spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(note ?? "–")
                            .font(.system(size: 96, weight: .medium, design: .rounded))
                            .tracking(-4)
                            .foregroundStyle(note == nil ? Palette.muted : Palette.primary)
                        if let octave {
                            Text("\(octave)")
                                .font(.system(size: 27, weight: .medium, design: .monospaced))
                                .foregroundStyle(Palette.secondary)
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(playingTone ? "A4 reference" : reading.map { "\($0.note) \($0.octave)" } ?? "No note detected")

                    Text(frequency.map { "\($0.formatted(.number.precision(.fractionLength(1)))) Hz" } ?? "— Hz")
                        .font(.system(.subheadline, design: .monospaced).monospacedDigit())
                        .foregroundStyle(Palette.secondary)
                }

                if playingTone {
                    Image(systemName: "speaker.wave.3.fill")
                        .font(.title)
                        .foregroundStyle(Palette.signal)
                        .frame(height: 60)
                        .accessibilityHidden(true)
                } else {
                    PitchMeter(reading: reading)
                }

                Text(tuningHint(for: reading))
                    .font(reading == nil ? .subheadline.weight(.medium) : .title2.bold())
                    .multilineTextAlignment(.center)
                    .foregroundStyle(playingTone || reading?.inTune == true ? Palette.signal : Palette.secondary)
                    .frame(minHeight: 32)
            }
            .practicePanel(padding: 20)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    referenceButton
                    Spacer(minLength: 0)
                    referenceControls
                }
                VStack(spacing: 12) {
                    referenceButton
                    referenceControls
                }
            }
            .practicePanel(padding: 12)

            switch audio.tunerStatus {
            case .reference:
                EmptyView()
            case .idle:
                ActionButton(title: "Start listening", icon: "mic.fill") {
                    paused = false
                    Task {
                        if foreground && mode == .tuner { await audio.startTuner() }
                    }
                }
            case .listening:
                ActionButton(title: "Stop listening", icon: "stop.fill", active: true) {
                    paused = true
                    audio.stop()
                }
            case .requesting:
                ActionButton(title: "Requesting access", icon: "mic") {}
                    .disabled(true)
            case .denied:
                ActionButton(title: "Open microphone settings", icon: "gearshape") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
            }
            audioError
        }
    }

    private var referenceButton: some View {
        let playing = audio.tunerStatus == .reference
        return Button {
            if playing {
                audio.stopReference()
            } else {
                audio.playReference()
            }
        } label: {
            Label(playing ? "Stop A4" : "Play A4", systemImage: playing ? "stop.fill" : "play.fill")
                .font(.subheadline.weight(.semibold))
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .foregroundStyle(playing ? Palette.ink : Palette.signal)
                .background(playing ? Palette.signal : Palette.track, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(audio.tunerStatus == .requesting)
        .accessibilityLabel(playing ? "Stop A4 reference pitch" : "Play A4 reference pitch")
        .accessibilityValue("\(reference) hertz")
    }

    private var referenceControls: some View {
        HStack(spacing: 8) {
            AdjustButton(symbol: "minus", label: "Lower reference pitch", enabled: reference > 415) { reference -= 1 }
            Text("\(reference) Hz")
                .font(.system(.subheadline, design: .monospaced).weight(.semibold).monospacedDigit())
                .fixedSize()
                .accessibilityLabel("Reference pitch \(reference) hertz")
            AdjustButton(symbol: "plus", label: "Raise reference pitch", enabled: reference < 466) { reference += 1 }
        }
    }

    private var metronome: some View {
        VStack(spacing: 14) {
            VStack(spacing: 18) {
                HStack {
                    Text("TEMPO")
                        .font(.caption.weight(.semibold))
                        .tracking(2)
                    Spacer()
                    Text(tempoName)
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(Palette.secondary)

                HStack(spacing: 10) {
                    AdjustButton(symbol: "minus", label: "Decrease tempo", enabled: tempo > 30) { tempo -= 1 }
                    Spacer(minLength: 0)
                    VStack(spacing: -2) {
                        Text(tempo.formatted())
                            .font(.system(size: 82, weight: .medium, design: .rounded).monospacedDigit())
                            .tracking(-5)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .accessibilityLabel("\(tempo) beats per minute")
                        Text("BPM")
                            .font(.caption.weight(.semibold))
                            .tracking(3)
                            .foregroundStyle(Palette.secondary)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 0)
                    AdjustButton(symbol: "plus", label: "Increase tempo", enabled: tempo < 300) { tempo += 1 }
                }

                Slider(
                    value: Binding(get: { Double(tempo) }, set: { tempo = Int($0) }),
                    in: 30...300,
                    step: 1,
                    onEditingChanged: { editing in
                        tempoIsDragging = editing
                        if !editing { updatePlayback() }
                    }
                )
                    .accessibilityLabel("Tempo")
                    .accessibilityValue("\(tempo) beats per minute")

                HStack(spacing: 7) {
                    ForEach(0..<beats, id: \.self) { beat in
                        let active = audio.currentBeat == beat
                        Capsule()
                            .fill(active ? Palette.signal : Palette.track)
                            .frame(height: 8)
                            .overlay {
                                if beat == 0 && accent && !active {
                                    Capsule().strokeBorder(Palette.signal.opacity(0.55))
                                }
                            }
                    }
                }
                .accessibilityHidden(true)
            }
            .practicePanel(padding: 20)

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text("Beats per bar")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    AdjustButton(symbol: "minus", label: "Remove a beat", enabled: beats > 1) { beats -= 1 }
                    Text("\(beats)")
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold).monospacedDigit())
                        .frame(minWidth: 20)
                        .accessibilityLabel("\(beats) beats per bar")
                    AdjustButton(symbol: "plus", label: "Add a beat", enabled: beats < 8) { beats += 1 }
                }
                Rectangle()
                    .fill(Palette.line)
                    .frame(height: 1)
                Toggle("Accent first beat", isOn: $accent)
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 42)
            }
            .practicePanel(padding: 12)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    tapTempoButton
                        .fixedSize(horizontal: true, vertical: false)
                    playbackButton
                }
                VStack(spacing: 10) {
                    playbackButton
                    tapTempoButton
                }
            }
            audioError
        }
    }

    private var tapTempoButton: some View {
        Button {
            if let tapped = audio.registerTap() { tempo = tapped }
        } label: {
            Label("Tap tempo", systemImage: "hand.tap")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .frame(minHeight: 53)
                .background(Palette.panel, in: RoundedRectangle(cornerRadius: 16))
                .overlay {
                    RoundedRectangle(cornerRadius: 16).strokeBorder(Palette.line)
                        .allowsHitTesting(false)
                }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Tap repeatedly in time to set the tempo")
    }

    private var playbackButton: some View {
        ActionButton(title: audio.isPlaying ? "Stop" : "Start",
                     icon: audio.isPlaying ? "stop.fill" : "play.fill",
                     active: audio.isPlaying) {
            if audio.isPlaying {
                audio.stop()
            } else {
                audio.startMetronome(bpm: tempo, beats: beats, accent: accent)
            }
        }
    }

    @ViewBuilder private var audioError: some View {
        if let message = audio.errorMessage {
            Text(message)
                .font(.footnote)
                .foregroundStyle(Palette.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func tuningHint(for reading: PitchReading?) -> String {
        if let reading {
            if reading.inTune { return "In tune" }
            return reading.cents < 0 ? "Flat · Tune up" : "Sharp · Tune down"
        }
        switch audio.tunerStatus {
        case .reference: return "Playing reference pitch"
        case .idle: return "Start listening to find your note"
        case .requesting: return "Allow microphone access to tune"
        case .listening: return "Play a note"
        case .denied: return "Enable microphone access in Settings"
        }
    }

    private var tempoName: String {
        switch tempo {
        case ..<60: "Largo"
        case 60..<76: "Adagio"
        case 76..<108: "Andante"
        case 108..<120: "Moderato"
        case 120..<168: "Allegro"
        case 168..<200: "Presto"
        default: "Prestissimo"
        }
    }

    private func updatePlayback() {
        audio.updateMetronome(bpm: tempo, beats: beats, accent: accent)
    }
}
