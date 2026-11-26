import SwiftUI
import LyraCore

// Phase D / S3: the Library tab bar with one tab per enabled streaming service, and the "+" menu that
// adds a service and manages the ones already added (sign in, sign in on the decks, remove).

// MARK: - Tab model

struct LibraryTabItem: Identifiable {
    let tab: LibraryTab
    let title: String
    let symbol: String
    var id: String { tab.id }
}

extension StudioViewModel {
    /// Tabs in display order: one per enabled service (YouTube Music first), then Local Files,
    /// Mix History and Queue.
    func libraryTabItems(queueLabel: String) -> [LibraryTabItem] {
        let services = StreamingService.allCases.filter { settings.enabledServices.contains($0) }
        var items = services.map {
            LibraryTabItem(tab: .streaming($0), title: $0.displayName, symbol: $0.symbolName)
        }
        items.append(LibraryTabItem(tab: .localFiles, title: "Local Files", symbol: "folder"))
        items.append(LibraryTabItem(tab: .history, title: "Mix History", symbol: "clock.arrow.circlepath"))
        items.append(LibraryTabItem(tab: .queue, title: queueLabel, symbol: "list.number"))
        return items
    }
}

// MARK: - Expanded header tab bar

/// Keycap tab row for the expanded Library header. Service tabs show icon + name; when the row would not
/// fit (narrow window, three services) they shrink to icons only, so the header never wraps or jumps.
struct LibraryTabBar: View {
    @ObservedObject var viewModel: StudioViewModel
    let queueLabel: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(compact: false)
            row(compact: true)
        }
    }

    private func row(compact: Bool) -> some View {
        HStack(spacing: 5) {
            ForEach(viewModel.libraryTabItems(queueLabel: queueLabel)) { item in
                tabButton(item, compact: compact)
            }
            ServicesAddMenu(viewModel: viewModel)
        }
        .padding(.horizontal, 2.5)
    }

    private func tabButton(_ item: LibraryTabItem, compact: Bool) -> some View {
        let isOn = viewModel.selectedLibraryTab == item.tab
        let isService = item.tab.streamingService != nil
        let showIcon = isService
        let showTitle = !(isService && compact)
        return Button {
            viewModel.selectedLibraryTab = item.tab
        } label: {
            HStack(spacing: 4) {
                if showIcon {
                    Image(systemName: item.symbol)
                        .font(.system(size: 10, weight: .semibold))
                }
                if showTitle {
                    Text(item.title)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .ledLegend(StudioPalette.ledBlue, isOn: isOn, offColor: Color.white.opacity(0.72))
            .padding(.horizontal, 10)
            .offset(y: -1.5)
            .frame(minWidth: 30)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: StudioPalette.ledBlue, isActive: isOn, cornerRadius: 7)
        .help(item.title)
        .accessibilityLabel(item.title)
    }
}

// MARK: - "+" menu

/// The "+" keycap: adds a service that is not enabled yet, and manages the enabled non-YouTube ones.
struct ServicesAddMenu: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        Menu {
            ServicesMenuContent(viewModel: viewModel)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.85))
                .frame(width: 30, height: 26)
                .hardware3DKeycap(cornerRadius: 7)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Add a streaming service")
        .accessibilityLabel("Add a streaming service")
    }
}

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
