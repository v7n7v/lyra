import SwiftUI
import LyraStyle

// The small controls of the panels, menus and the song list, all drawn as keys (`ConsoleKey.swift`): buttons with a word,
// tabs, menus, icon buttons, tags and the search field. `.controlSize` picks their height.

/// A button with its own label. `prominent` marks the one thing to do here (filled blue); `isOn` a chosen one.
struct FlatButtonStyle: ButtonStyle {
    var isOn = false
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        KeyButtonStyle(color: prominent ? KeyLook.blue : nil, isOn: isOn || prominent).makeBody(configuration: configuration)
    }
}

/// A tab: a short title (and optional icon). The chosen one has a plate.
struct FlatTab: View {
    let title: String
    var symbol: String? = nil
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            KeyLine(title: title, symbol: symbol)
                .fixedSize()
                .opacity(isOn ? 1 : 0.72)
                .padding(.horizontal, FlatControlStyle.tabHorizontalPadding)
                .frame(height: FlatControlStyle.controlHeight)
        }
        .buttonStyle(KeyButtonStyle(fill: .none, color: nil, isOn: isOn, radius: KeyLook.smallRadius))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A row of `FlatTab`s on one soft track.
struct FlatTabGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: FlatControlStyle.groupSpacing) { content }
            .padding(FlatControlStyle.groupPadding)
            .background(RoundedRectangle(cornerRadius: KeyLook.smallRadius + FlatControlStyle.groupPadding, style: .continuous)
                .fill(Color.white.opacity(0.05)))
    }
}

/// A square button with only an icon. It repeats on many rows and in corners, so it has no plate until the pointer is on it.
struct FlatIconButton: View {
    let symbol: String
    let help: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: FlatControlStyle.iconSize, weight: .semibold))
                .opacity(isOn ? 1 : 0.75)
                .frame(width: FlatControlStyle.iconButtonWidth, height: FlatControlStyle.controlHeight)
        }
        .buttonStyle(KeyButtonStyle(fill: .none, color: nil, isOn: isOn, radius: KeyLook.smallRadius))
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A button with a word on it and an optional icon ("Help", "Reset"). While `isOn` it looks chosen; `prominent` marks the
/// one thing to do here (filled blue).
struct FlatTextButton: View {
    let title: String
    var symbol: String? = nil
    var isOn = false
    var prominent = false
    var help: String? = nil
    let action: () -> Void
    @Environment(\.controlSize) private var size

    var body: some View {
        Button(action: action) {
            KeyLine(title: title, symbol: symbol)
                .fixedSize()
                .padding(.horizontal, size.keyPadding)
                .frame(height: size.keyHeight)
        }
        .buttonStyle(FlatButtonStyle(isOn: isOn, prominent: prominent))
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

/// The label of a `Menu`: a key with a word and a small arrow.
struct FlatMenuLabel: View {
    let title: String
    var symbol: String? = nil
    /// Something behind this menu is on: the key is green.
    var isOn = false
    @Environment(\.controlSize) private var size

    var body: some View {
        KeyLine(title: title, symbol: symbol, arrow: "chevron.down")
            .fixedSize()
            .padding(.horizontal, size.keyPadding)
            .frame(height: size.keyHeight)
            .contentShape(Rectangle())
            .keyPlate(isOn: isOn)
    }
}

/// A small label that only tells you something (a count, "yours"): a soft field, no plate.
struct FlatTag: View {
    let text: String
    var tint: Color? = nil

    var body: some View {
        Text(text)
            .font(.system(size: FlatControlStyle.tagFontSize, weight: .semibold).monospacedDigit())
            .foregroundStyle(tint ?? Color.white.opacity(FlatControlStyle.tagLabelWhite))
            .padding(.horizontal, FlatControlStyle.tagHorizontalPadding)
            .frame(height: FlatControlStyle.tagHeight)
            .background(RoundedRectangle(cornerRadius: FlatControlStyle.tagCornerRadius, style: .continuous).fill((tint ?? .white).opacity(FlatControlStyle.tagFillAlpha)))
            .fixedSize()
    }
}

/// The field behind text you type: darker than the panel, where a key is lighter.
struct FieldBackground: ViewModifier {
    var isFocused = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: KeyLook.radius, style: .continuous)
        content
            .background(shape.fill(Color.black.opacity(0.34)))
            .overlay(shape.strokeBorder(isFocused ? KeyLook.blue.opacity(0.8) : Color.white.opacity(0.10), lineWidth: 1).allowsHitTesting(false))
    }
}

/// A plain search field.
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
        .padding(.horizontal, ControlSize.regular.keyPadding)
        .frame(height: ControlSize.regular.keyHeight)
        .modifier(FieldBackground())
    }
}
