import SwiftUI
import LyraCore

/// Co-pilot: the next songs the AI proposes, with reasons. Approve queues one; Swap offers three alternatives;
/// Remove drops it. With a song on air and nothing approved, a countdown shows what happens when it ends.
struct AIDJCoPilotCard: View {
    @ObservedObject var session: AIDJSessionController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                AIDJSectionTitle("The next song: you decide")
                Spacer()
                if let seconds = session.coPilotCountdown {
                    FlatTag(text: "\(seconds) s", tint: StudioPalette.amber)
                        .help(session.coPilotTimeout == .playAIPick
                              ? "When this reaches 0 the AI's top pick plays"
                              : "When this reaches 0 your own list plays")
                }
            }
            if let seconds = session.coPilotCountdown {
                Text(session.coPilotTimeout == .playAIPick
                     ? "No answer in \(seconds) s: the AI's top pick plays."
                     : "No answer in \(seconds) s: your own list plays.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
            if session.proposals.isEmpty {
                Text("Looking for the next songs…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.45))
            } else {
                ForEach(session.proposals) { proposal in
                    row(proposal)
                    if session.swappingVideoID == proposal.id { swapOptions }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.045)))
    }

    private func row(_ p: AIDJProposal) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(p.candidate.title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)
            Text(p.candidate.artist)
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.55))
                .lineLimit(1)
            Text(p.reason)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
            if let t = p.transitionNote, !t.isEmpty {
                Text("Mix: \(t)")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 2) {
                Button { session.approve(p.id) } label: {
                    Label("Play it", systemImage: "checkmark")
                        .font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 8).frame(height: 24)
                }
                .buttonStyle(FlatButtonStyle(prominent: true))
                .help("Play this song next")
                FlatTextButton(title: "Show others", help: "Shows three other songs to choose from") {
                    session.requestSwap(p.id)
                }
                FlatTextButton(title: "Not this one", help: "Drops this song. The AI DJ finds another one") {
                    session.remove(p.id)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var swapOptions: some View {
        VStack(alignment: .leading, spacing: 3) {
            AIDJSectionTitle("Play instead")
            ForEach(session.swapOptions) { option in
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(option.candidate.title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                        Text(option.candidate.artist).font(.system(size: 10.5)).foregroundStyle(Color.white.opacity(0.5)).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    FlatTextButton(title: "Use this", help: "Replace the proposal with this song") {
                        session.chooseSwap(option.id)
                    }
                }
            }
            FlatTextButton(title: "Cancel", help: "Keep the original proposal") { session.cancelSwap() }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.05)))
    }
}
