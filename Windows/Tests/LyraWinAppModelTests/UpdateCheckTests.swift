import XCTest
import LyraCore
@testable import LyraWinAppModel

/// The portable zip's update notice: version comparison, response parsing, the once-a-day throttle, the off switch and the
/// MSIX no-op. No network: the fetch is injected.
final class UpdateCheckTests: XCTestCase {
    // MARK: Fixtures

    private static func release(tag: String = "v1.2.0", draft: Bool = false, prerelease: Bool = false,
                                assets: [String] = ["Lyra-1.2.0-macOS.zip", "Lyra-1.2.0-windows-x64.zip", "Lyra-1.2.0-windows-x64.zip.sha256"],
                                htmlURL: String = "https://github.com/v7n7v/lyra/releases/tag/v1.2.0") -> Data {
        let assetJSON = assets.map { "{\"name\": \"\($0)\", \"size\": 1234, \"browser_download_url\": \"https://example.invalid/\($0)\"}" }
        let json = """
        {"url": "https://api.github.com/repos/v7n7v/lyra/releases/1", "html_url": "\(htmlURL)", "id": 1, "tag_name": "\(tag)",
         "name": "Lyra \(tag)", "draft": \(draft), "prerelease": \(prerelease), "published_at": "2026-11-01T10:00:00Z",
         "assets": [\(assetJSON.joined(separator: ","))], "body": "Release notes"}
        """
        return Data(json.utf8)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
        func bump() { lock.lock(); n += 1; lock.unlock() }
    }

    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private func makeDefaults() -> UserDefaults {
        let name = "lyra.tests.update." + UUID().uuidString
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @MainActor
    private func makeChecker(current: String? = "1.1.0", defaults: UserDefaults? = nil, packaged: Bool = false, clock: Clock = Clock(),
                             counter: Counter = Counter(), body: Data = UpdateCheckTests.release(), fails: Bool = false) -> UpdateChecker {
        UpdateChecker(currentVersion: current.flatMap(AppVersion.init), defaults: defaults ?? makeDefaults(), isPackaged: { packaged },
                      fetch: {
                          counter.bump()
                          if fails { throw GitHubLatestRelease.FetchError(status: 503) }
                          return body
                      },
                      now: { clock.now })
    }

    // MARK: Versions

    func testVersionParsingAndComparison() {
        XCTAssertEqual(AppVersion("v1.1.0"), AppVersion("1.1.0.0"))
        XCTAssertEqual(AppVersion("V1.1"), AppVersion("1.1.0"))
        XCTAssertGreaterThan(AppVersion("v1.10.0")!, AppVersion("1.9.9")!, "numeric, not textual")
        XCTAssertGreaterThan(AppVersion("1.1.0.1")!, AppVersion("1.1.0")!)
        XCTAssertLessThan(AppVersion("1.1")!, AppVersion("1.1.1")!)
        XCTAssertLessThan(AppVersion("0.9.9")!, AppVersion("1.0.0")!)
        XCTAssertEqual(AppVersion("1.1.0.0")?.description, "1.1.0")
        XCTAssertEqual(AppVersion("v2.0.0.3")?.description, "2.0.0.3")
        for bad in ["", "v", "latest", "1.x", "1..0", "1.2.3.4.5", "1.1.0-beta", "1.1.0+build", "v1.1.0 rc1", " ", "-1.0", "1.9999999"] {
            XCTAssertNil(AppVersion(bad), "'\(bad)' is not a version")
        }
    }

    func testVersionResourceBlobYieldsTheProductVersion() {
        func le(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }
        // VS_VERSIONINFO header + "VS_VERSION_INFO" key (UTF-16) padded to 4 bytes, then VS_FIXEDFILEINFO.
        var blob: [UInt8] = [0x9C, 0x02, 0x34, 0x00, 0x00, 0x00]
        blob += Array("VS_VERSION_INFO".utf16).flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] } + [0, 0]
        while blob.count % 4 != 0 { blob.append(0) }
        blob += le(0xFEEF04BD) + le(0x00010000) + le(0x0001_0001 /* file 1.1 */) + le(0x0000_0000)
        blob += le(0x0001_0001) + le(0x0003_0002)                      // product 1.1.3.2
        blob += le(0x3F) + le(0) + le(0x00040004) + le(1) + [UInt8](repeating: 0, count: 12)
        XCTAssertEqual(AppVersion.fromVersionResource(blob)?.parts, [1, 1, 3, 2])
        XCTAssertNil(AppVersion.fromVersionResource([UInt8](repeating: 0, count: 64)))
        XCTAssertNil(AppVersion.fromVersionResource([]))
    }

    func testTheRunningExecutableHasNoUpdateCheckVersionInATestProcess() {
        // The test runner has no version resource; the app's release build does (Packaging/Lyra.rc). It must not crash.
        _ = AppVersion.ofRunningExecutable()
    }

    // MARK: Response parsing

    func testParsesAGitHubLatestReleaseResponse() throws {
        let r = try XCTUnwrap(LatestRelease.parse(Self.release()))
        XCTAssertEqual(r.tag, "v1.2.0")
        XCTAssertEqual(r.version, AppVersion("1.2.0"))
        XCTAssertEqual(r.pageURL.absoluteString, "https://github.com/v7n7v/lyra/releases/tag/v1.2.0")
        XCTAssertTrue(r.hasWindowsAsset)
        let macOnly = try XCTUnwrap(LatestRelease.parse(Self.release(assets: ["Lyra-1.2.0-macOS.zip"])))
        XCTAssertFalse(macOnly.hasWindowsAsset, "a Mac-only release is not an update for the Windows app")
        XCTAssertFalse(try XCTUnwrap(LatestRelease.parse(Self.release(assets: []))).hasWindowsAsset)
    }

    func testIgnoresDraftsPrereleasesAndGarbage() {
        XCTAssertNil(LatestRelease.parse(Self.release(draft: true)))
        XCTAssertNil(LatestRelease.parse(Self.release(prerelease: true)))
        XCTAssertNil(LatestRelease.parse(Self.release(tag: "nightly")))
        XCTAssertNil(LatestRelease.parse(Data("not json".utf8)))
        XCTAssertNil(LatestRelease.parse(Data("[]".utf8)))
        XCTAssertNil(LatestRelease.parse(Data("{\"message\": \"API rate limit exceeded\"}".utf8)))
        XCTAssertNil(LatestRelease.parse(Data()))
    }

    func testOnlyThisRepositorysReleasePagesAreEverOpened() throws {
        for hostile in ["https://evil.example/v7n7v/lyra/releases/tag/v1.2.0", "http://github.com/v7n7v/lyra/releases/tag/v1.2.0",
                        "https://github.com/someone-else/lyra/releases/tag/v1.2.0", "https://github.com/v7n7v/lyra/releases.evil.example/x",
                        "file:///C:/Windows/System32/calc.exe", ""] {
            let r = try XCTUnwrap(LatestRelease.parse(Self.release(htmlURL: hostile)))
            XCTAssertEqual(r.pageURL.absoluteString, "https://github.com/v7n7v/lyra/releases/tag/v1.2.0", "fell back for '\(hostile)'")
        }
    }

    func testRequestCarriesNothingIdentifying() {
        let request = GitHubLatestRelease.request()
        XCTAssertEqual(request.url?.absoluteString, "https://api.github.com/repos/v7n7v/lyra/releases/latest")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Lyra-Windows-Updater")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.httpBody)
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertEqual(Set((request.allHTTPHeaderFields ?? [:]).keys), ["User-Agent", "Accept"])
    }

    // MARK: Throttle, switch, MSIX

    @MainActor func testCheckRunsAtMostOncePerDay() async {
        let clock = Clock(), counter = Counter()
        let checker = makeChecker(clock: clock, counter: counter)
        XCTAssertTrue(checker.isDue)
        let first = await checker.checkIfDue()
        XCTAssertTrue(first)
        XCTAssertEqual(counter.value, 1)
        XCTAssertEqual(checker.available?.version, "1.2.0")

        let sameMoment = await checker.checkIfDue()
        XCTAssertFalse(sameMoment)
        clock.now.addTimeInterval(23 * 3600)
        let almostADay = await checker.checkIfDue()
        XCTAssertFalse(almostADay)
        XCTAssertEqual(counter.value, 1, "no second request inside 24 hours")
        XCTAssertEqual(checker.available?.version, "1.2.0", "the note stays while the app is older")

        clock.now.addTimeInterval(2 * 3600)
        let nextDay = await checker.checkIfDue()
        XCTAssertTrue(nextDay)
        XCTAssertEqual(counter.value, 2)
    }

    @MainActor func testAClockSetBackDoesNotSilenceTheCheck() async {
        let clock = Clock(), counter = Counter()
        let checker = makeChecker(clock: clock, counter: counter)
        _ = await checker.checkIfDue()
        clock.now.addTimeInterval(-5 * 24 * 3600)
        XCTAssertTrue(checker.isDue)
    }

    @MainActor func testOffSwitchStopsRequestsAndHidesTheNote() async {
        let counter = Counter()
        let defaults = makeDefaults()
        let checker = makeChecker(defaults: defaults, counter: counter)
        XCTAssertTrue(checker.isEnabled, "on by default")
        _ = await checker.checkIfDue()
        XCTAssertNotNil(checker.available)

        checker.isEnabled = false
        XCTAssertNil(checker.available, "switching off hides the note")
        XCTAssertFalse(checker.isDue)
        let off = await checker.checkIfDue()
        XCTAssertFalse(off)
        XCTAssertEqual(counter.value, 1)
        XCTAssertEqual(defaults.object(forKey: UpdateChecker.enabledKey) as? Bool, false, "stored with the other preferences")

        let offAtLaunch = makeChecker(defaults: defaults, counter: counter)
        XCTAssertFalse(offAtLaunch.isEnabled, "the choice survives a restart")
        XCTAssertNil(offAtLaunch.available)
        _ = await offAtLaunch.checkIfDue()
        XCTAssertEqual(counter.value, 1)

        checker.isEnabled = true
        XCTAssertNotNil(checker.available, "switching on shows the remembered result without a request")
        XCTAssertEqual(counter.value, 1)
    }

    @MainActor func testMSIXDoesNothing() async {
        let counter = Counter()
        let defaults = makeDefaults()
        let packaged = makeChecker(defaults: defaults, packaged: true, counter: counter)
        XCTAssertTrue(packaged.isManagedByPackage)
        XCTAssertFalse(packaged.isActive)
        XCTAssertFalse(packaged.isDue)
        let ran = await packaged.checkIfDue()
        XCTAssertFalse(ran)
        XCTAssertEqual(counter.value, 0, "Windows updates the MSIX itself")
        XCTAssertNil(packaged.available)
        XCTAssertNil(defaults.object(forKey: UpdateChecker.lastCheckKey), "nothing is recorded either")
    }

    @MainActor func testUnknownCurrentVersionDoesNothing() async {
        let counter = Counter()
        let checker = makeChecker(current: nil, counter: counter)
        let ran = await checker.checkIfDue()
        XCTAssertFalse(ran)
        XCTAssertEqual(counter.value, 0)
    }

    // MARK: What it reports

    @MainActor func testOnlyANewerWindowsReleaseIsReported() async {
        let newer = makeChecker(current: "1.1.0", body: Self.release(tag: "v1.1.1"))
        _ = await newer.checkIfDue()
        XCTAssertEqual(newer.available?.version, "1.1.1")
        XCTAssertEqual(newer.available?.message, "Lyra 1.1.1 is available \u{2014} download it from GitHub Releases")

        let same = makeChecker(current: "1.1.0", body: Self.release(tag: "v1.1.0"))
        _ = await same.checkIfDue()
        XCTAssertNil(same.available)

        let older = makeChecker(current: "1.2.0", body: Self.release(tag: "v1.1.0"))
        _ = await older.checkIfDue()
        XCTAssertNil(older.available)

        let macOnly = makeChecker(body: Self.release(assets: ["Lyra-1.2.0-macOS.zip"]))
        _ = await macOnly.checkIfDue()
        XCTAssertNil(macOnly.available)

        let draft = makeChecker(body: Self.release(draft: true))
        _ = await draft.checkIfDue()
        XCTAssertNil(draft.available)
    }

    @MainActor func testAFailedRequestIsNotRetriedTheSameDay() async {
        let counter = Counter()
        let checker = makeChecker(counter: counter, fails: true)
        let ran = await checker.checkIfDue()
        XCTAssertTrue(ran)
        XCTAssertNil(checker.available)
        _ = await checker.checkIfDue()
        XCTAssertEqual(counter.value, 1, "offline or rate-limited: try again tomorrow, not in a loop")
    }

    @MainActor func testTheNoteSurvivesARestartAndGoesAwayWhenTheAppIsUpdated() async {
        let defaults = makeDefaults()
        let counter = Counter()
        let first = makeChecker(current: "1.1.0", defaults: defaults, counter: counter)
        _ = await first.checkIfDue()
        XCTAssertNotNil(first.available)

        let relaunched = makeChecker(current: "1.1.0", defaults: defaults, counter: counter)
        XCTAssertEqual(relaunched.available?.version, "1.2.0", "remembered, no request")
        let ran = await relaunched.checkIfDue()
        XCTAssertFalse(ran)
        XCTAssertEqual(counter.value, 1)

        let updated = makeChecker(current: "1.2.0", defaults: defaults, counter: counter)
        XCTAssertNil(updated.available, "the user installed it")
    }

    @MainActor func testClickingTheNoteOpensTheReleasePage() async {
        let checker = makeChecker()
        var opened: [URL] = []
        checker.openPage = { opened.append($0) }
        checker.openReleasePage()
        XCTAssertTrue(opened.isEmpty, "nothing to open before an update is known")
        _ = await checker.checkIfDue()
        checker.openReleasePage()
        XCTAssertEqual(opened.map(\.absoluteString), ["https://github.com/v7n7v/lyra/releases/tag/v1.2.0"])
    }

    @MainActor func testModelExposesTheNoticeAndTheSwitch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-update-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = StudioViewModel(environment: .isolated(directory: dir))
        let checker = makeChecker(defaults: model.defaults)
        model.installUpdateChecker(checker)
        XCTAssertNil(model.updateNotice)
        XCTAssertTrue(model.updateChecksEnabled)
        XCTAssertTrue(model.updateChecksApply)
        _ = await checker.checkIfDue()
        XCTAssertEqual(model.updateNotice?.version, "1.2.0")
        var opened: [URL] = []
        checker.openPage = { opened.append($0) }
        model.openUpdatePage()
        XCTAssertEqual(opened.count, 1)
        model.setUpdateChecksEnabled(false)
        XCTAssertNil(model.updateNotice)
        XCTAssertFalse(model.updateChecksEnabled)
    }

    /// Opt-in (`LYRA_LIVE_UPDATE_CHECK=1`): one real request to GitHub, to see that the live fetch and the parser agree with it.
    func testLiveFetchAgainstGitHub() async throws {
        guard ProcessInfo.processInfo.environment["LYRA_LIVE_UPDATE_CHECK"] == "1" else { throw XCTSkip("set LYRA_LIVE_UPDATE_CHECK=1 for the live request") }
        let data = try await GitHubLatestRelease.fetch()
        let release = LatestRelease.parse(data)
        print("live update check: \(data.count) bytes, tag=\(release?.tag ?? "(none)"), windows asset=\(release?.hasWindowsAsset ?? false), page=\(release?.pageURL.absoluteString ?? "-")")
        XCTAssertNotNil(release)
    }
}
