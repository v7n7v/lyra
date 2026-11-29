import Foundation
import LyraCore

// Windows only: the model side of the update notice (Services/UpdateCheck.swift). The app host starts the daily check;
// the header shows `updateNotice`; Settings > General holds the switch.

@MainActor
final class UpdateNoticeState {
    var checker: UpdateChecker
    private var token: AnyCancellable?

    init(model: StudioViewModel, checker: UpdateChecker) {
        self.checker = checker
        watch(model)
    }

    func replace(_ checker: UpdateChecker, model: StudioViewModel) {
        self.checker = checker
        watch(model)
        model.objectWillChange.send()
    }

    private func watch(_ model: StudioViewModel) {
        token = checker.$available.dropFirst().sink { [weak model] _ in
            MainActor.assumeIsolated { model?.objectWillChange.send() }
        }
    }
}

extension StudioViewModel {
    private var updateState: UpdateNoticeState {
        extensionState { UpdateNoticeState(model: self, checker: UpdateChecker.live(defaults: defaults)) }
    }

    public var updateChecker: UpdateChecker { updateState.checker }

    /// Replaces the checker (tests inject a fake fetch and clock).
    public func installUpdateChecker(_ checker: UpdateChecker) { updateState.replace(checker, model: self) }

    /// The newer release to tell the user about, or nil.
    public var updateNotice: AvailableUpdate? { updateChecker.available }

    /// The Settings switch (on by default).
    public var updateChecksEnabled: Bool { updateChecker.isEnabled }

    /// False for the MSIX, whose updates come from Windows: Settings then has nothing to switch.
    public var updateChecksApply: Bool { !updateChecker.isManagedByPackage }

    public func setUpdateChecksEnabled(_ on: Bool) {
        updateChecker.isEnabled = on
        objectWillChange.send()
        if on { startUpdateCheck() }
    }

    /// At most one request a day; a no-op when switched off, packaged, or the version is unknown. Called by the app host.
    public func startUpdateCheck() {
        let checker = updateChecker
        Task { @MainActor in await checker.checkIfDue() }
    }

    /// The header note was clicked.
    public func openUpdatePage() { updateChecker.openReleasePage() }
}
