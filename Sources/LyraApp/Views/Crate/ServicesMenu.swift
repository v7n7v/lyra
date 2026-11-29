import SwiftUI
import LyraCore

// The Library tab bar (Streaming, Local Files, History, Queue) and the shared service menus. Services are
// added, chosen and managed from each crate pane's service menu (CratePaneHeader).

// MARK: - Tab model

struct LibraryTabItem: Identifiable {
    let tab: LibraryTab
    let title: String
    var id: String { tab.streamingService != nil ? "streaming" : tab.id }
}

extension StudioViewModel {
    /// Tabs in display order: Streaming (every service, chosen per pane), Local Files, History, Queue.
    /// The streaming services share one crate, so they no longer need a tab each.
    func libraryTabItems(queueLabel: String) -> [LibraryTabItem] {
        let streaming = selectedLibraryTab.streamingService != nil ? selectedLibraryTab : .youtubeMusic
        return [
            LibraryTabItem(tab: streaming, title: "Streaming"),
            LibraryTabItem(tab: .localFiles, title: "Local Files"),
            LibraryTabItem(tab: .history, title: "History"),
            LibraryTabItem(tab: .queue, title: queueLabel),
        ]
    }

    /// Whether `tab` is the selected Library tab (any streaming tab counts as "Streaming").
    func isLibraryTabSelected(_ tab: LibraryTab) -> Bool {
        if tab.streamingService != nil { return selectedLibraryTab.streamingService != nil }
        return selectedLibraryTab == tab
    }
}

// MARK: - Tab bar

/// The Library's flat tab row (expanded header and collapsed dock).
struct LibraryTabBar: View {
    @ObservedObject var viewModel: StudioViewModel
    let queueLabel: String
    var onSelect: (LibraryTab) -> Void = { _ in }

    var body: some View {
        FlatTabGroup {
            ForEach(viewModel.libraryTabItems(queueLabel: queueLabel)) { item in
                FlatTab(title: item.title, isOn: viewModel.isLibraryTabSelected(item.tab)) {
                    viewModel.selectedLibraryTab = item.tab
                    onSelect(item.tab)
                }
            }
        }
        .tutorialAnchor(.crateTabs)
    }
}

// MARK: - "+" menu

/// Menu items shared by the "+" menu: services to add, then per-service account actions.
struct ServicesMenuContent: View {
    @ObservedObject var viewModel: StudioViewModel

    private var available: [StreamingService] {
        StreamingService.allCases.filter { !viewModel.settings.enabledServices.contains($0) }
    }

    private var added: [StreamingService] {
        StreamingService.allCases.filter { $0 != .youtubeMusic && viewModel.settings.enabledServices.contains($0) }
    }

    var body: some View {
        if available.isEmpty {
            Text("All services added")
        } else {
            Section("Add a service") {
                ForEach(available) { service in
                    Button {
                        viewModel.addService(service)
                    } label: {
                        Label(service.displayName, systemImage: service.symbolName)
                    }
                }
            }
        }
        if !added.isEmpty {
            Section("Your services") {
                ForEach(added) { service in
                    Menu {
                        ServiceAccountActions(viewModel: viewModel, service: service)
                    } label: {
                        Label(service.displayName, systemImage: service.symbolName)
                    }
                }
            }
        }
    }
}

/// Sign in…, Sign in on decks, Remove: for one enabled non-YouTube service.
struct ServiceAccountActions: View {
    @ObservedObject var viewModel: StudioViewModel
    let service: StreamingService

    var body: some View {
        Button(viewModel.serviceSignedIn.contains(service) ? "Switch Account…" : "Sign in…") {
            viewModel.selectedLibraryTab = .streaming(service)
            viewModel.isLibraryExpanded = true
            ServiceLibraryStore.shared.browser(for: service, viewModel: viewModel).beginSignIn()
        }
        Button("Sign in on decks") {
            viewModel.signInOnDecks(service)
        }
        Divider()
        Button("Remove \(service.displayName) Tab", role: .destructive) {
            viewModel.removeService(service)
        }
    }
}

/// Toolbar chip for a service tab: shows the sign-in hint and opens the account actions.
struct ServiceAccountMenu: View {
    @ObservedObject var viewModel: StudioViewModel
    let service: StreamingService

    var body: some View {
        let signedIn = viewModel.serviceSignedIn.contains(service)
        Menu {
            ServiceAccountActions(viewModel: viewModel, service: service)
        } label: {
            Label(signedIn ? "Signed In" : "Sign In", systemImage: signedIn ? "checkmark.circle" : "person.crop.circle")
                .font(.system(size: 11.5, weight: signedIn ? .medium : .semibold))
                .foregroundStyle(signedIn ? Color.secondary : Color.primary)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .hardwarePill(tint: nil, interactive: true)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
    }
}
