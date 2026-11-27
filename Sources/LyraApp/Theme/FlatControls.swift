import SwiftUI

// Quiet, flat controls for the Library / crate area. The deck and mixer keep their hardware keycaps (they are
// the instrument); the crate is a browser, and its keycaps, pills and LED underlines read as clutter
// (user feedback, 2026-11-27). Text and icons only, a soft fill for the selected item and on hover.

/// Fill used by the flat controls: selected > pressed > hover > none.
private func flatFill(isOn: Bool, pressed: Bool, hovering: Bool) -> Color {
    if isOn { return Color.white.opacity(0.13) }
    if pressed { return Color.white.opacity(0.10) }
    if hovering { return Color.white.opacity(0.06) }
    return .clear
}

/// A flat text / icon button. `isOn` marks the selected tab; `prominent` tints the label (a call to action).
struct FlatButtonStyle: ButtonStyle {
    var isOn = false
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        FlatButtonBody(configuration: configuration, isOn: isOn, prominent: prominent)
    }
}

private struct FlatButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isOn: Bool
    let prominent: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .foregroundStyle(foreground)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(flatFill(isOn: isOn, pressed: configuration.isPressed, hovering: hovering && isEnabled))
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }

    private var foreground: Color {
        if !isEnabled { return Color.white.opacity(0.28) }
        if prominent { return StudioPalette.ledBlue }
        return isOn || hovering ? Color.white.opacity(0.95) : Color.white.opacity(0.62)
    }
}

/// The same look for a `Menu` label (menus ignore button styles' pressed state).
struct FlatChrome: ViewModifier {
    var isOn = false
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .foregroundStyle(isOn || hovering ? Color.white.opacity(0.95) : Color.white.opacity(0.62))
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(flatFill(isOn: isOn, pressed: false, hovering: hovering))
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

extension View {
    func flatChrome(isOn: Bool = false) -> some View { modifier(FlatChrome(isOn: isOn)) }
}

/// A tab or segment: a short title (and optional icon) in a flat button.
struct FlatTab: View {
    let title: String
    var symbol: String? = nil
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: isOn ? .semibold : .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
        }
        .buttonStyle(FlatButtonStyle(isOn: isOn))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A row of `FlatTab`s on one soft track.
struct FlatTabGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 2) { content }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.045)))
    }
}

/// A square icon-only flat button.
struct FlatIconButton: View {
    let symbol: String
    let help: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .frame(width: 26, height: 24)
        }
        .buttonStyle(FlatButtonStyle(isOn: isOn))
        .help(help)
        .accessibilityLabel(help)
    }
}
