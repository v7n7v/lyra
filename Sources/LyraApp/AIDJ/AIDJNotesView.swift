import SwiftUI
import LyraCore

/// DJ notes: why each song and transition was chosen, and when the AI was unavailable. Newest first.
struct AIDJNotesView: View {
    let notes: [AIDJNote]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AIDJSectionTitle("Why it plays this")
            if notes.isEmpty {
                Text("The reasons for each song and each mix appear here.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.45))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        ForEach(notes) { note in row(note) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 150)
            }
        }
    }

    static func label(for kind: AIDJNote.Kind) -> String {
        switch kind {
        case .song: return "Why this song"
        case .transition: return "Why this mix"
        case .fallback: return "Without the AI"
        case .info: return "Note"
        }
    }

    private func row(_ note: AIDJNote) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(Self.label(for: note.kind))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(note.kind == .fallback ? StudioPalette.amber : Color.white.opacity(0.45))
            Text(note.text)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
