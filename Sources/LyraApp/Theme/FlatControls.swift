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

/// A flat button with a short title and optional icon (toolbar actions like "Add Files", "Clear").
/// `isOn` marks a toggled-on state (soft fill, bright label); `tint` colours a small dot before the title.
struct FlatTextButton: View {
    let title: String
    var symbol: String? = nil
    var isOn = false
    var tint: Color? = nil
    var help: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let tint {
                    Circle().fill(tint).frame(width: 6, height: 6)
                }
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
        }
        .buttonStyle(FlatButtonStyle(isOn: isOn))
        .help(help ?? title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A small read-only label on a soft fill (BPM, key, "Auto").
struct FlatTag: View {
    let text: String
    var tint: Color? = nil

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(tint ?? Color.white.opacity(0.78))
            .padding(.horizontal, 7)
            .frame(height: 18)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill((tint ?? .white).opacity(0.08)))
            .fixedSize()
    }
}

/// A plain search field on a soft fill, matching the crate's YouTube search.
struct FlatSearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.45))
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}
