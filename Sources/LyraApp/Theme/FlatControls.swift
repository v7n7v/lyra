import SwiftUI
import LyraStyle

// Quiet, flat controls for the Library / crate area. The deck and mixer keep their hardware keycaps (they are
// the instrument); the crate is a browser, and its keycaps, pills and LED underlines read as clutter
// (user feedback, 2026-11-27). Text and icons only, a soft fill for the selected item and on hover.

/// Fill used by the flat controls: selected > pressed > hover > none.
private func flatFill(isOn: Bool, pressed: Bool, hovering: Bool) -> Color {
    if isOn { return Color.white.opacity(FlatControlStyle.selectedFill) }
    if pressed { return Color.white.opacity(FlatControlStyle.pressedFill) }
    if hovering { return Color.white.opacity(FlatControlStyle.hoverFill) }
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
                RoundedRectangle(cornerRadius: FlatControlStyle.cornerRadius, style: .continuous)
                    .fill(flatFill(isOn: isOn, pressed: configuration.isPressed, hovering: hovering && isEnabled))
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }

    private var foreground: Color {
        if !isEnabled { return Color.white.opacity(FlatControlStyle.disabledLabel) }
        if prominent { return StudioPalette.ledBlue }
        return isOn || hovering ? Color.white.opacity(FlatControlStyle.highlightedLabel) : Color.white.opacity(FlatControlStyle.normalLabel)
    }
}

/// The same look for a `Menu` label (menus ignore button styles' pressed state).
struct FlatChrome: ViewModifier {
    var isOn = false
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .foregroundStyle(isOn || hovering ? Color.white.opacity(FlatControlStyle.highlightedLabel) : Color.white.opacity(FlatControlStyle.normalLabel))
            .background(
                RoundedRectangle(cornerRadius: FlatControlStyle.cornerRadius, style: .continuous)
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
            HStack(spacing: FlatControlStyle.tabSpacing) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: FlatControlStyle.tabSymbolSize, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: FlatControlStyle.tabFontSize, weight: isOn ? .semibold : .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, FlatControlStyle.tabHorizontalPadding)
            .frame(height: FlatControlStyle.controlHeight)
        }
        .buttonStyle(FlatButtonStyle(isOn: isOn))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A row of `FlatTab`s on one soft track.
struct FlatTabGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: FlatControlStyle.groupSpacing) { content }
            .padding(FlatControlStyle.groupPadding)
            .background(RoundedRectangle(cornerRadius: FlatControlStyle.groupCornerRadius, style: .continuous).fill(Color.white.opacity(FlatControlStyle.groupTrackWhite)))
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
                .font(.system(size: FlatControlStyle.iconSize, weight: .semibold))
                .frame(width: FlatControlStyle.iconButtonWidth, height: FlatControlStyle.controlHeight)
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
            HStack(spacing: FlatControlStyle.tabSpacing) {
                if let tint {
                    Circle().fill(tint).frame(width: FlatControlStyle.tintDotSize, height: FlatControlStyle.tintDotSize)
                }
                if let symbol {
                    Image(systemName: symbol).font(.system(size: FlatControlStyle.tabSymbolSize, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: FlatControlStyle.textButtonFontSize, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, FlatControlStyle.textButtonHorizontalPadding)
            .frame(height: FlatControlStyle.controlHeight)
        }
        .buttonStyle(FlatButtonStyle(isOn: isOn))
        .modifier(OptionalTooltip(text: help))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A tooltip only where there is one: a tooltip that repeats the title helps nobody, and it would hide the one that a
/// `.hint` around the button gives it.
private struct OptionalTooltip: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}

/// The label of a flat `Menu`: a word and a small arrow, so it reads as "there is more here".
struct FlatMenuLabel: View {
    let title: String
    var symbol: String? = nil
    /// The title's own colour (something is running); nil: the usual one.
    var tint: Color? = nil

    var body: some View {
        HStack(spacing: FlatControlStyle.tabSpacing) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: FlatControlStyle.tabSymbolSize, weight: .semibold))
            }
            Text(title)
                .font(.system(size: FlatControlStyle.textButtonFontSize, weight: .medium))
                .lineLimit(1)
                .fixedSize()
            Image(systemName: "chevron.down").font(.system(size: FlatControlStyle.menuArrowSize, weight: .bold))
        }
        .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.foreground))
        .padding(.horizontal, FlatControlStyle.textButtonHorizontalPadding)
        .frame(height: FlatControlStyle.controlHeight)
        .flatChrome()
    }
}

/// A small read-only label on a soft fill (BPM, key, "Auto").
struct FlatTag: View {
    let text: String
    var tint: Color? = nil

    var body: some View {
        Text(text)
            .font(.system(size: FlatControlStyle.tagFontSize, weight: .semibold, design: .monospaced))
            .foregroundStyle(tint ?? Color.white.opacity(FlatControlStyle.tagLabelWhite))
            .padding(.horizontal, FlatControlStyle.tagHorizontalPadding)
            .frame(height: FlatControlStyle.tagHeight)
            .background(RoundedRectangle(cornerRadius: FlatControlStyle.tagCornerRadius, style: .continuous).fill((tint ?? .white).opacity(FlatControlStyle.tagFillAlpha)))
            .fixedSize()
    }
}

/// A plain search field on a soft fill, matching the crate's YouTube search.
struct FlatSearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: FlatControlStyle.tabSpacing) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: FlatControlStyle.tabSymbolSize, weight: .semibold))
                .foregroundStyle(Color.white.opacity(FlatControlStyle.searchIconWhite))
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: FlatControlStyle.searchFontSize))
        }
        .padding(.horizontal, FlatControlStyle.textButtonHorizontalPadding)
        .frame(height: FlatControlStyle.controlHeight)
        .background(RoundedRectangle(cornerRadius: FlatControlStyle.cornerRadius, style: .continuous).fill(Color.white.opacity(FlatControlStyle.searchFillWhite)))
    }
}
