import Foundation
import LyraCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(Windows)
import WinSDK
#endif

// The portable zip's update notice (Windows/docs/release.md, "Auto-update plan"). At most once a day the app asks GitHub for
// the latest release and, when it is newer than the running version, the header says so and links to the release page.
// Nothing is downloaded or installed, and the request carries no user data (a fixed User-Agent, no cookies, no token).
// The MSIX is updated by Windows through its App Installer file, so this does nothing there.

/// A dotted version ("1.1.0", "v1.2", "1.1.0.0"), compared numerically with missing parts counted as 0.
public struct AppVersion: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let parts: [Int]

    /// Parses release tags and file versions. A leading "v"/"V" is allowed; anything that is not 1 to 4 plain numbers
    /// (a pre-release suffix such as "-beta", "latest", an empty string) is not a version.
    public init?(_ text: String) {
        var s = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        let pieces = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(pieces.count) else { return nil }
        var numbers: [Int] = []
        for piece in pieces {
            guard !piece.isEmpty, piece.count <= 6, piece.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(piece) else { return nil }
            numbers.append(n)
        }
        self.init(parts: numbers)
    }

    public init(parts: [Int]) {
        var p = Array(parts.prefix(4))
        while p.count < 4 { p.append(0) }
        self.parts = p
    }

    public static func < (a: AppVersion, b: AppVersion) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }

    /// "1.1.0" (trailing zero parts beyond the third dropped, so a file version 1.1.0.0 reads like the tag).
    public var description: String {
        var p = parts
        while p.count > 3, p.last == 0 { p.removeLast() }
        return p.map(String.init).joined(separator: ".")
    }
}

extension AppVersion {
    /// The product version of a Win32 version resource (`VS_VERSIONINFO`): the `VS_FIXEDFILEINFO` follows the key and
    /// is found by its signature 0xFEEF04BD (4-byte aligned).
    public static func fromVersionResource(_ bytes: [UInt8]) -> AppVersion? {
        func u32(_ i: Int) -> UInt32 {
            UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24
        }
        var i = 0
        while i + 24 <= bytes.count {
            if u32(i) == 0xFEEF04BD {
                let ms = u32(i + 16), ls = u32(i + 20)   // dwProductVersionMS / dwProductVersionLS
                return AppVersion(parts: [Int(ms >> 16), Int(ms & 0xFFFF), Int(ls >> 16), Int(ls & 0xFFFF)])
            }
            i += 4
        }
        return nil
    }

    /// The version embedded in the running executable by the release build (`Packaging/Lyra.rc`, compiled into
    /// `Lyra.res` and linked by Package.swift). Nil where there is no version resource (a test process).
    public static func ofRunningExecutable() -> AppVersion? {
        #if os(Windows)
        guard let module = GetModuleHandleW(nil),
              let id = UnsafePointer<UInt16>(bitPattern: 1),         // MAKEINTRESOURCE(VS_VERSION_INFO)
              let type = UnsafePointer<UInt16>(bitPattern: 16),      // RT_VERSION
              let info = FindResourceW(module, id, type),
              let loaded = LoadResource(module, info),
              let pointer = LockResource(loaded) else { return nil }
        let size = Int(SizeofResource(module, info))
        guard size > 0 else { return nil }
        let bytes = Array(UnsafeBufferPointer(start: pointer.assumingMemoryBound(to: UInt8.self), count: size))
        return fromVersionResource(bytes)
        #else
        return nil
        #endif
    }
}

/// The parts of GitHub's "latest release" JSON the notice needs.
public struct LatestRelease: Equatable, Sendable {
    public let tag: String
    public let version: AppVersion
    /// The release page to open (always an https://github.com/v7n7v/lyra/releases/... address).
    public let pageURL: URL
    /// Whether the release carries a Windows build (an asset named `...windows-x64...`). Mac and Windows share one
    /// repository and one version; a release without a Windows build is not an update for this app.
    public let hasWindowsAsset: Bool

    public static let repository = "v7n7v/lyra"

    /// Nil for anything that is not a published, parseable release (drafts and pre-releases never count).
    public static func parse(_ data: Data) -> LatestRelease? {
        guard data.count < 1_000_000,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String, let version = AppVersion(tag) else { return nil }
        if (object["draft"] as? Bool) == true || (object["prerelease"] as? Bool) == true { return nil }
        let names = (object["assets"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        let page = safePageURL(object["html_url"] as? String, tag: tag)
        return LatestRelease(tag: tag, version: version, pageURL: page,
                             hasWindowsAsset: names.contains { $0.lowercased().contains("windows-x64") })
    }

    /// Only this repository's release pages are ever opened; anything else in the response falls back to the tag's page.
    static func safePageURL(_ candidate: String?, tag: String) -> URL {
        let prefix = "https://github.com/\(repository)/releases"
        if let candidate, candidate == prefix || candidate.hasPrefix(prefix + "/"), let url = URL(string: candidate) { return url }
        let encoded = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag
        return URL(string: "\(prefix)/tag/\(encoded)") ?? URL(string: prefix)!
    }
}

/// What the header shows and where it leads.
public struct AvailableUpdate: Equatable, Sendable {
    public let version: String
    public let pageURL: URL
    public init(version: String, pageURL: URL) { self.version = version; self.pageURL = pageURL }
    public var message: String { "Lyra \(version) is available \u{2014} download it from GitHub Releases" }
}

/// The request: one GET, nothing identifying.
public enum GitHubLatestRelease {
    public static let url = URL(string: "https://api.github.com/repos/\(LatestRelease.repository)/releases/latest")!
    public static let userAgent = "Lyra-Windows-Updater"

    public static func request() -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.httpShouldHandleCookies = false
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        return request
    }

    public struct FetchError: Error { public let status: Int }

    /// The live fetch: an ephemeral session (no cookies, no cache), a short timeout, 200 only.
    @Sendable public static func fetch() async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            session.dataTask(with: request()) { data, response, error in
                if let error { continuation.resume(throwing: error); return }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200, let data else { continuation.resume(throwing: FetchError(status: status)); return }
                continuation.resume(returning: data)
            }.resume()
        }
    }
}

/// The policy and the state: whether a check is due, what the last one found.
@MainActor
public final class UpdateChecker: ObservableObject {
    public static let interval: TimeInterval = 24 * 3600
    public static let enabledKey = "lyra.windows.updateCheck.enabled"
    static let lastCheckKey = "lyra.windows.updateCheck.lastCheck"
    static let latestTagKey = "lyra.windows.updateCheck.latestTag"
    static let latestPageKey = "lyra.windows.updateCheck.latestPage"

    /// The newer release to tell the user about, or nil.
    @Published public private(set) var available: AvailableUpdate?

    public let currentVersion: AppVersion?
    private let defaults: UserDefaults
    private let packaged: () -> Bool
    private let fetch: @Sendable () async throws -> Data
    private let now: () -> Date
    /// Opens the release page (ShellExecuteW by default).
    public var openPage: (URL) -> Void = UpdateChecker.shellOpen

    public init(currentVersion: AppVersion?, defaults: UserDefaults, isPackaged: @escaping () -> Bool,
                fetch: @escaping @Sendable () async throws -> Data, now: @escaping () -> Date = Date.init) {
        self.currentVersion = currentVersion
        self.defaults = defaults
        self.packaged = isPackaged
        self.fetch = fetch
        self.now = now
        applyRemembered()
    }

    /// The real thing: this executable's version, GetCurrentPackageFullName, GitHub.
    public static func live(defaults: UserDefaults) -> UpdateChecker {
        UpdateChecker(currentVersion: AppVersion.ofRunningExecutable(), defaults: defaults,
                      isPackaged: UpdateChecker.runningFromMSIX, fetch: GitHubLatestRelease.fetch)
    }

    /// On by default; the Settings switch writes it.
    public var isEnabled: Bool {
        get { (defaults.object(forKey: Self.enabledKey) as? Bool) ?? true }
        set {
            defaults.set(newValue, forKey: Self.enabledKey)
            defaults.synchronize()
            applyRemembered()
        }
    }

    /// Updates come from Windows when the app is installed from the MSIX.
    public var isManagedByPackage: Bool { packaged() }

    /// Whether this run may check at all.
    public var isActive: Bool { isEnabled && !packaged() && currentVersion != nil }

    /// True when a check is allowed now: enabled, not packaged, a known version, and none in the last 24 hours (a clock set
    /// back counts as due, so a wrong date cannot silence the check for good).
    public var isDue: Bool {
        guard isActive else { return false }
        guard let last = lastCheck else { return true }
        let elapsed = now().timeIntervalSince(last)
        return elapsed >= Self.interval || elapsed < 0
    }

    public var lastCheck: Date? {
        guard let t = defaults.object(forKey: Self.lastCheckKey) as? Double else { return nil }
        return Date(timeIntervalSince1970: t)
    }

    /// Asks GitHub when a check is due. Returns whether a request was made. The attempt is recorded before the request, so
    /// being offline (or GitHub failing) does not cause a retry storm: the next try is the next day.
    @discardableResult
    public func checkIfDue() async -> Bool {
        applyRemembered()
        guard isDue else { return false }
        defaults.set(now().timeIntervalSince1970, forKey: Self.lastCheckKey)
        defaults.synchronize()   // the throttle must survive a restart even if the app is closed abruptly
        guard let data = try? await fetch() else { return true }
        handle(response: data)
        return true
    }

    /// Takes a response body (also used by tests): remembers a newer Windows release, forgets a stale one.
    func handle(response data: Data) {
        guard let release = LatestRelease.parse(data), release.hasWindowsAsset else {
            defaults.removeObject(forKey: Self.latestTagKey)
            defaults.removeObject(forKey: Self.latestPageKey)
            applyRemembered()
            return
        }
        defaults.set(release.tag, forKey: Self.latestTagKey)
        defaults.set(release.pageURL.absoluteString, forKey: Self.latestPageKey)
        defaults.synchronize()
        applyRemembered()
    }

    /// Shows the last result found (so the note stays up across launches until the app is updated).
    private func applyRemembered() {
        guard isActive, let current = currentVersion,
              let tag = defaults.string(forKey: Self.latestTagKey), let latest = AppVersion(tag), latest > current else {
            if available != nil { available = nil }
            return
        }
        let page = LatestRelease.safePageURL(defaults.string(forKey: Self.latestPageKey), tag: tag)
        let update = AvailableUpdate(version: latest.description, pageURL: page)
        if available != update { available = update }
    }

    /// Clicked: opens the release page.
    public func openReleasePage() {
        guard let update = available else { return }
        openPage(update.pageURL)
    }

    // MARK: System

    /// `GetCurrentPackageFullName` succeeds only for a packaged (MSIX) process.
    public nonisolated static func runningFromMSIX() -> Bool {
        #if os(Windows)
        var length: UINT32 = 0
        let result = GetCurrentPackageFullName(&length, nil)
        return result != 15700   // APPMODEL_ERROR_NO_PACKAGE
        #else
        return false
        #endif
    }

    public nonisolated static func shellOpen(_ url: URL) {
        #if os(Windows)
        guard url.scheme == "https" else { return }
        let verb = Array("open".utf16) + [0]
        let file = Array(url.absoluteString.utf16) + [0]
        verb.withUnsafeBufferPointer { v in
            file.withUnsafeBufferPointer { f in
                _ = ShellExecuteW(nil, v.baseAddress, f.baseAddress, nil, nil, Int32(SW_SHOWNORMAL))
            }
        }
        #endif
    }
}
