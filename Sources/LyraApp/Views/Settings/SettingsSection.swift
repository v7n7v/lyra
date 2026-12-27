import SwiftUI

/// One block of Settings: a title, one plain sentence, then its controls. Flat, like every surface that is not the
/// instrument itself.
struct SettingsSection<Content: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let content: Content

    init(_ title: String, _ detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                if let detail { SettingsCaption(detail) }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.045)))
    }
}

/// The small line that explains a setting.
struct SettingsCaption: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color.white.opacity(0.6))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A row of choices with one line about the chosen one.
struct SettingsChoice<Value: Hashable>: View {
    var label: String?
    let options: [Value]
    let selection: Value
    let name: (Value) -> String
    var caption: String?
    let select: (Value) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                if let label {
                    Text(label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.8))
                        .frame(width: 84, alignment: .leading)
                }
                FlatTabGroup {
                    ForEach(options, id: \.self) { option in
                        FlatTab(title: name(option), isOn: option == selection) { select(option) }
                    }
                }
            }
            if let caption {
                SettingsCaption(caption).padding(.leading, label == nil ? 0 : 96)
            }
        }
    }
}

/// A switch with a title and, when it needs one, a line about it.
struct SettingsToggle: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail { SettingsCaption(detail) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }
}
