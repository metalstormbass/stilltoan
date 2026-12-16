import SwiftUI

enum Palette {
    static let background = Color(red: 0.047, green: 0.067, blue: 0.075)
    static let panel = Color(red: 0.075, green: 0.105, blue: 0.115)
    static let track = Color(red: 0.16, green: 0.21, blue: 0.22)
    static let line = Color(red: 0.17, green: 0.22, blue: 0.23)
    static let muted = Color(red: 0.39, green: 0.47, blue: 0.48)
    static let primary = Color(red: 0.95, green: 0.97, blue: 0.94)
    static let secondary = Color(red: 0.69, green: 0.75, blue: 0.74)
    static let signal = Color(red: 0.79, green: 0.97, blue: 0.42)
    static let ink = Color(red: 0.07, green: 0.11, blue: 0.06)
}

extension View {
    func practicePanel(padding: CGFloat) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity)
            .foregroundStyle(Palette.primary)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 22))
            .overlay {
                RoundedRectangle(cornerRadius: 22).strokeBorder(Palette.line)
                    .allowsHitTesting(false)
            }
    }
}

struct PitchMeter: View {
    let reading: PitchReading?
    private var cents: Int? { reading?.cents }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 7) {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width - 12)
                let offset = CGFloat(max(-50, min(50, reading?.deviation ?? 0))) / 100 * width

                ZStack {
                    ForEach(0...20, id: \.self) { tick in
                        let mark = tick.isMultiple(of: 5)
                        Capsule()
                            .fill(tick == 10 ? Palette.signal.opacity(0.55) : mark ? Palette.muted : Palette.track)
                            .frame(width: 2, height: mark ? 18 : 10)
                            .position(x: 6 + CGFloat(tick) / 20 * width, y: 19)
                    }
                    if let reading {
                        Capsule()
                            .fill(Palette.signal)
                            .frame(width: 4, height: 33)
                            .position(x: geometry.size.width / 2 + offset, y: 19)
                            .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: reading.deviation)
                            .id(reading.midiNote)
                    }
                }
            }
            .frame(height: 38)

            HStack {
                Text("−50")
                Spacer()
                Text(cents.map { value in
                    value > 0 ? "+\(value)¢" : "\(value)¢"
                } ?? "—")
                .foregroundStyle(cents == nil ? Palette.secondary : Palette.signal)
                Spacer()
                Text("+50")
            }
            .font(.system(.caption, design: .monospaced).monospacedDigit())
            .foregroundStyle(Palette.secondary)
            .padding(.horizontal, 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pitch deviation")
        .accessibilityValue(cents.map { "\($0) cents" } ?? "No note detected")
    }
}

struct AdjustButton: View {
    let symbol: String
    let label: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 44, height: 44)
                .foregroundStyle(enabled ? Palette.primary : Palette.muted)
                .background(Palette.track, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

struct ActionButton: View {
    let title: String
    let icon: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 13)
                .frame(maxWidth: .infinity, minHeight: 53)
                .foregroundStyle(active ? Palette.signal : Palette.ink)
                .background(active ? Palette.track : Palette.signal, in: RoundedRectangle(cornerRadius: 16))
                .overlay {
                    if active {
                        RoundedRectangle(cornerRadius: 16).strokeBorder(Palette.signal.opacity(0.45))
                            .allowsHitTesting(false)
                    }
                }
        }
        .buttonStyle(.plain)
    }
}
