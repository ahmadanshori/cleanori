import SwiftUI

/// The gradient capsule of a screen's main action (Clean, Scan, Move to Trash), as in the approved mockup.
struct PrimaryButtonStyle: ButtonStyle {
    /// Teal by default; Large Files passes its own orange.
    var gradient: LinearGradient = Theme.primaryGradient

    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration, gradient: gradient)
    }

    private struct Label: View {
        let configuration: ButtonStyleConfiguration
        let gradient: LinearGradient
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                .background(gradient, in: Capsule())
                .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
        }
    }
}

/// The outlined capsule of a secondary action (Reveal in Finder, Remove…).
/// It is smaller where the control size is, as in a notice or a report.
struct OutlineButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration)
    }

    private struct Label: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlSize) private var controlSize

        var body: some View {
            let isSmall = controlSize == .small || controlSize == .mini
            configuration.label
                .font(.system(size: isSmall ? 11.5 : 12))
                .lineLimit(1)
                .foregroundStyle(.primary)
                .padding(.horizontal, isSmall ? 10 : 14)
                .padding(.vertical, isSmall ? 3 : 5)
                .overlay(Capsule().strokeBorder(Color(light: Color(hex: 0x000000, opacity: 0.25), dark: Color(hex: 0xFFFFFF, opacity: 0.25))))
                .contentShape(Capsule())
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
        }
    }
}
