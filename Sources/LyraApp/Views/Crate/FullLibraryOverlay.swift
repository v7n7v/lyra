import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). The full-height crate sheet. See docs/plans/overhaul-ownership.md.

/// The full-height library crate sheet (dimmed scrim + the drawer), shared by both consoles.
@MainActor
struct FullLibraryOverlay: View {
    @ObservedObject var viewModel: StudioViewModel
    var size: CGSize

    var body: some View {
        let sheetWidth = max(960, size.width * 0.92)
        let sheetHeight = min(size.height - 28, max(640, size.height * 0.88))

        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                        viewModel.showFullLibrarySheet = false
                    }
                }

            LibraryDrawerView(viewModel: viewModel, isFullOverlay: true)
                .frame(width: sheetWidth, height: sheetHeight)
                .shadow(color: .black.opacity(0.45), radius: 28, y: 8)
                .transition(.scale(scale: 0.97).combined(with: .opacity))
        }
        .zIndex(50)
    }
}
