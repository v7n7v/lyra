import XCTest
import LyraCore
import LyraWinSessionExport
@testable import LyraWinAudio
@testable import LyraWinAppModel

/// First-run behaviour on Windows: one YouTube Music sign-in for both decks (against the fake helper), the cards for a
/// missing audio device / WebView2 runtime, and the empty library's way in.
final class FirstRunTests: XCTestCase {
    private var envNames: [String] = []

    override func tearDown() {
        for name in envNames { setEnvironment(name, nil) }
        envNames = []
    }

    private func setEnv(_ name: String, _ value: String?) {
        setEnvironment(name, value)
        envNames.append(name)
    }

    // MARK: SessionExport codec

    func testSessionReplyRoundTripsAndKeepsOnlyTheServicesDomains() throws {
        let cookies = [
            SerializableCookie(name: "SAPISID", value: "secret-1", domain: ".youtube.com", path: "/", expiresDate: Date(timeIntervalSince1970: 2_000_000_000), isSecure: true, isHTTPOnly: false),
            SerializableCookie(name: "__Secure-3PAPISID", value: "secret-2", domain: ".google.com", path: "/", isSecure: true, isHTTPOnly: true),
            SerializableCookie(name: "unrelated", value: "x", domain: ".example.org", path: "/")
        ]
        let message = try XCTUnwrap(SessionExport.message(.init(service: .youtubeMusic, reason: .signIn, cookies: cookies)))
        XCTAssertTrue(message.hasPrefix(SessionExport.prefix))
        XCTAssertFalse(message.contains("secret-1"), "values travel encoded, never as readable text")
        let reply = try XCTUnwrap(SessionExport.parse(message))
        XCTAssertEqual(reply.service, .youtubeMusic)
        XCTAssertEqual(reply.reason, .signIn)
        XCTAssertEqual(reply.cookies.map(\.name), ["SAPISID", "__Secure-3PAPISID"], "a cookie outside youtube.com / google.com is dropped")
        XCTAssertEqual(reply.cookies.first?.value, "secret-1")
        XCTAssertEqual(reply.cookies.first?.expiresDate, Date(timeIntervalSince1970: 2_000_000_000))
        XCTAssertTrue(reply.cookies.last?.isHTTPOnly ?? false)
        XCTAssertTrue(SessionExport.hasYouTubeLogin(reply.cookies))
        XCTAssertFalse(SessionExport.hasYouTubeLogin([SerializableCookie(name: "CONSENT", value: "y", domain: ".youtube.com", path: "/")]))
    }

    func testOrdinaryErrorsAndGarbageAreNotSessionReplies() {
        XCTAssertNil(SessionExport.parse("adapter:youtubeMusic:off-player"))
        XCTAssertNil(SessionExport.parse("lyra-session:youtubeMusic:state:!!!not-base64"))
        XCTAssertNil(SessionExport.parse("lyra-session:nonsense:state:W10="))
        XCTAssertNil(SessionExport.parse("lyra-session:youtubeMusic:later:W10="))
        XCTAssertEqual(SessionExport.parse("lyra-session:youtubeMusic:state:W10=")?.cookies.count, 0)
    }

    func testOnlyAnEmptySyncIsAnExportRequest() {
        XCTAssertEqual(SessionExport.requestedService(SessionExport.request(for: .youtubeMusic)), .youtubeMusic)
        let real = AgentCommand.syncSession(service: .youtubeMusic, cookies: [SerializableCookie(name: "a", value: "b", domain: ".youtube.com", path: "/")], storage: [:])
        XCTAssertNil(SessionExport.requestedService(real))
        XCTAssertNil(SessionExport.requestedService(.play))
    }

    // MARK: One sign-in, both decks (fake helpers)

    func testSigningInOnOneDeckCopiesTheSessionToTheOther() async throws {
        let exe = try fakeAgentURL()
        let box = Sandbox(); defer { box.cleanUp() }
        let log = box.directory.appendingPathComponent("agent.log")
        setEnv("LYRA_FAKE_AGENT_LOG", log.path)
        setEnv("LYRA_FAKE_AGENT_SIGNIN_OK", "1")
        setEnv("LYRA_FAKE_AGENT_LOGIN", "")
        try await Self.signInScenario(box, exe, log)
    }

    @MainActor
    private static func signInScenario(_ box: Sandbox, _ exe: URL, _ log: URL) async throws {
        var environment = StudioEnvironment.isolated(directory: box.directory, agentExecutable: { _ in exe }, runsDeckHelpers: true)
        environment.simulatesNoWebView2 = false
        let model = StudioViewModel(environment: environment)
        model.start()
        defer { model.shutdown() }
        await waitUntil(30, "both helpers connected") { model.deckA.isAgentConnected && model.deckB.isAgentConnected }
        XCTAssertFalse(model.isYouTubeSignedIn)

        model.signInToYouTubeMusic()
        // The sign-in window opens on one helper (deck A) only.
        await waitUntil(10, "signIn reached deck A") { readAgentLog(log).contains { $0.hasPrefix("[A] signIn(") } }
        XCTAssertFalse(readAgentLog(log).contains { $0.hasPrefix("[B] signIn(") }, "one window, not two")
        // The helper reports its session; the app copies it to deck B and not back to A.
        await waitUntil(10, "session copied to deck B") { readAgentLog(log).contains { $0.hasPrefix("[B] syncSession(") && $0.contains("fake-sapisid-A") } }
        XCTAssertTrue(model.isYouTubeSignedIn)
        XCTAssertEqual(model.statusMessage, "Signed in to YouTube Music on both decks")
        XCTAssertFalse(readAgentLog(log).contains { $0.hasPrefix("[A] syncSession(") && $0.contains("fake-sapisid-A") }, "the source deck is not sent its own cookies")
        XCTAssertFalse(model.statusMessage.contains("lyra-session"), "a session report is never shown as an error")
        XCTAssertEqual(model.youTubeLoginOnDeck[.b], true)
    }

    func testASessionAlreadyInOneProfileReachesAFreshDeckAtStartup() async throws {
        let exe = try fakeAgentURL()
        let box = Sandbox(); defer { box.cleanUp() }
        let log = box.directory.appendingPathComponent("agent.log")
        setEnv("LYRA_FAKE_AGENT_LOG", log.path)
        setEnv("LYRA_FAKE_AGENT_LOGIN", "A")      // deck A kept its login from last time, deck B's profile is fresh
        setEnv("LYRA_FAKE_AGENT_SIGNIN_OK", "")
        try await Self.coldStartScenario(box, exe, log)
    }

    @MainActor
    private static func coldStartScenario(_ box: Sandbox, _ exe: URL, _ log: URL) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory, agentExecutable: { _ in exe }, runsDeckHelpers: true))
        model.start()
        defer { model.shutdown() }
        // Each helper is asked what its profile holds; deck A has a login, so the app learns it ...
        await waitUntil(30, "signed in from deck A's profile") { model.isYouTubeSignedIn }
        // ... and deck B, which has none, is brought up to date.
        await waitUntil(15, "deck B received the login") { readAgentLog(log).contains { $0.hasPrefix("[B] syncSession(") && $0.contains("fake-sapisid-A") } }
        XCTAssertFalse(model.statusMessage.contains("lyra-session"))
    }

    func testSigningInWithNoHelperRunningSaysSoInsteadOfDoingNothing() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        await Self.noHelperScenario(box)
    }

    @MainActor
    private static func noHelperScenario(_ box: Sandbox) async {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.signInToYouTubeMusic()
        XCTAssertEqual(model.statusMessage, "The streaming decks are still starting. Try again in a moment.")
        model.shutdown()
    }

    // MARK: Cards for first-run problems

    func testNoAudioDevicePostsACardWithARetryThatClearsItOnceAnOutputOpens() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        await Self.noAudioScenario(box)
    }

    @MainActor
    private static func noAudioScenario(_ box: Sandbox) async {
        var environment = StudioEnvironment.isolated(directory: box.directory, startsAudioOutput: true)
        environment.simulatesNoAudioDevice = true
        let model = StudioViewModel(environment: environment)
        var opened: [String] = []
        model.installNoticeOpeners(url: { _ in }, settingsPage: { opened.append($0) })
        model.start()
        defer { model.shutdown() }

        let notice = model.systemNotice
        XCTAssertEqual(notice?.kind, .noAudioOutput)
        XCTAssertEqual(notice?.actions, [.retryAudio, .openSoundSettings, .dismiss])
        XCTAssertTrue(notice?.title.contains("sound output") ?? false)

        model.performSystemNotice(.openSoundSettings, for: .noAudioOutput)
        XCTAssertEqual(opened, ["ms-settings:sound"])

        // Still no device: Try again keeps the card.
        model.performSystemNotice(.retryAudio, for: .noAudioOutput)
        XCTAssertEqual(model.systemNotice?.kind, .noAudioOutput)

        // "Not now" removes it for this run.
        model.performSystemNotice(.dismiss, for: .noAudioOutput)
        XCTAssertNil(model.systemNotice)
    }

    func testMissingWebView2PostsACardWhoseButtonOpensMicrosoftsDownloadPage() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        await Self.noWebView2Scenario(box)
    }

    @MainActor
    private static func noWebView2Scenario(_ box: Sandbox) async {
        var environment = StudioEnvironment.isolated(directory: box.directory)
        environment.simulatesNoWebView2 = true
        let model = StudioViewModel(environment: environment)
        var opened: [URL] = []
        model.installNoticeOpeners(url: { opened.append($0) }, settingsPage: { _ in })
        model.start()
        defer { model.shutdown() }

        XCTAssertTrue(model.webView2RuntimeMissing)
        let notice = model.systemNotice
        XCTAssertEqual(notice?.kind, .webView2Missing)
        XCTAssertEqual(notice?.actions.first, .downloadWebView2)
        XCTAssertTrue(notice?.detail.contains("restart Lyra") ?? false)
        XCTAssertTrue(notice?.detail.contains("own music files work") ?? false)
        XCTAssertEqual(model.deckAdapterStatus[.a], "Install the Microsoft Edge WebView2 Runtime to play streaming services")

        model.performSystemNotice(.downloadWebView2, for: .webView2Missing)
        XCTAssertEqual(opened, [URL(string: "https://developer.microsoft.com/microsoft-edge/webview2/")!])
        XCTAssertEqual(opened.first?.scheme, "https", "UpdateChecker.shellOpen only opens https links")
    }

    func testAudioNoticeComesBeforeTheWebView2OneAndEachClearsAlone() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        await Self.bothScenario(box)
    }

    @MainActor
    private static func bothScenario(_ box: Sandbox) async {
        var environment = StudioEnvironment.isolated(directory: box.directory, startsAudioOutput: true)
        environment.simulatesNoAudioDevice = true
        environment.simulatesNoWebView2 = true
        let model = StudioViewModel(environment: environment)
        model.start()
        defer { model.shutdown() }
        XCTAssertEqual(model.systemNotice?.kind, .noAudioOutput)
        model.performSystemNotice(.dismiss, for: .noAudioOutput)
        XCTAssertEqual(model.systemNotice?.kind, .webView2Missing)
        model.performSystemNotice(.dismiss, for: .webView2Missing)
        XCTAssertNil(model.systemNotice)
    }

    // MARK: Empty library

    func testAnEmptyLibraryOffersAddMusicAndYouTubeSignInAndOpensTheCrate() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        await Self.emptyScenario(box)
    }

    @MainActor
    private static func emptyScenario(_ box: Sandbox) async {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.selectCrateSource(.library)
        let state = model.crateEmptyState()
        XCTAssertTrue(state.offersAdd)
        XCTAssertTrue(state.offersSignIn)
        XCTAssertTrue(model.isBrandNewInstall)
        model.crateBrowseState = .collapsed
        model.crateShell.launchStateApplied = false
        model.applyConsoleLaunchState()
        XCTAssertEqual(model.crateBrowseState, .collapsed, "the shared launch state still collapses the crate")
        model.openCrateForBrandNewInstall()
        XCTAssertEqual(model.crateBrowseState, .browse, "a new install opens the crate so the empty state is seen")

        // Signed in: the empty state stops asking.
        model.updateYouTubeSignInStatus(from: [SerializableCookie(name: "SAPISID", value: "x", domain: ".youtube.com", path: "/")])
        XCTAssertFalse(model.crateEmptyState().offersSignIn)
        model.shutdown()
    }

    func testAFolderDroppedOnTheCrateAddsItsSongs() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.folderScenario(box)
    }

    @MainActor
    private static func folderScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let folder = box.directory.appendingPathComponent("My Music", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        _ = try TestAudio.writeTone(named: "one", seconds: 2, in: folder)
        _ = try TestAudio.writeTone(named: "two", seconds: 2, in: folder.appendingPathComponent("sub"))
        model.addDroppedFiles([folder])
        await waitUntil(20, "both songs in the library") { model.trackLibrary.index.count == 2 }
        XCTAssertFalse(model.isBrandNewInstall)
        model.shutdown()
    }
}
