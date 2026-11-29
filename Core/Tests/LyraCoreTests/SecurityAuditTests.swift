import XCTest
@testable import LyraCore

/// Audit fixes: the legacy YouTube paths (dropped `lyra://load` links, the YouTube Music Library pane's
/// bridge and the deck's artwork fetch) use the same validation as the other streaming services.
final class SecurityAuditTests: XCTestCase {
    private let videoID = "dQw4w9WgXcQ"

    // MARK: Artwork URLs

    func testSafeArtworkURLAcceptsHttpsOnly() {
        let good = "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"
        XCTAssertEqual(LibraryBridge.safeArtworkURL(good), good)
        XCTAssertEqual(LibraryBridge.safeArtworkURL("https://lh3.googleusercontent.com/abc=w120-h120"), "https://lh3.googleusercontent.com/abc=w120-h120")

        XCTAssertNil(LibraryBridge.safeArtworkURL("http://192.168.1.20/art.jpg"), "plain HTTP (local network) is rejected")
        XCTAssertNil(LibraryBridge.safeArtworkURL("http://i.ytimg.com/vi/x/hqdefault.jpg"))
        XCTAssertNil(LibraryBridge.safeArtworkURL("file:///etc/passwd"))
        XCTAssertNil(LibraryBridge.safeArtworkURL("javascript:alert(1)"))
        XCTAssertNil(LibraryBridge.safeArtworkURL("data:image/png;base64,AAAA"))
        XCTAssertNil(LibraryBridge.safeArtworkURL("https://user:pass@example.com/a.jpg"), "credentials are rejected")
        XCTAssertNil(LibraryBridge.safeArtworkURL("https://user@example.com/a.jpg"), "a user name alone is rejected")
        XCTAssertNil(LibraryBridge.safeArtworkURL("https:///a.jpg"), "a host is required")
        XCTAssertNil(LibraryBridge.safeArtworkURL("https://example.com/" + String(repeating: "a", count: 2048)), "overlong URLs are rejected")
        XCTAssertNil(LibraryBridge.safeArtworkURL(""))
        XCTAssertNil(LibraryBridge.safeArtworkURL(nil))
    }

    // MARK: Dropped lyra://load links

    private func link(art: String?, extra: String = "") -> String {
        var text = "lyra://load?v=\(videoID)&title=Song%20Name&artist=The%20Artist"
        if let art {
            let encoded = art.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            text += "&art=\(encoded)"
        }
        return text + extra
    }

    func testDroppedLinkKeepsSafeArtwork() throws {
        let art = "https://lh3.googleusercontent.com/abc=w120-h120"
        let parsed = try XCTUnwrap(LibraryBridge.droppedYouTubeLink(from: link(art: art)))
        XCTAssertEqual(parsed.videoID, videoID)
        XCTAssertEqual(parsed.title, "Song Name")
        XCTAssertEqual(parsed.artist, "The Artist")
        XCTAssertEqual(parsed.artworkURL, art)
    }

    func testDroppedLinkDropsUnsafeArtworkButStillLoadsTheVideo() throws {
        let fallback = "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"
        let unsafe = [
            "http://192.168.1.20/art.jpg",
            "file:///Users/someone/secret.jpg",
            "javascript:alert(1)",
            "https://user:pass@example.com/a.jpg",
            "https://example.com/" + String(repeating: "a", count: 2100),
        ]
        for art in unsafe {
            let parsed = try XCTUnwrap(LibraryBridge.droppedYouTubeLink(from: link(art: art)), art)
            XCTAssertEqual(parsed.videoID, videoID, art)
            XCTAssertEqual(parsed.artworkURL, fallback, "unsafe art \(art.prefix(40)) falls back to YouTube's thumbnail")
        }
        let noArt = try XCTUnwrap(LibraryBridge.droppedYouTubeLink(from: link(art: nil)))
        XCTAssertEqual(noArt.artworkURL, fallback)
        let emptyArt = try XCTUnwrap(LibraryBridge.droppedYouTubeLink(from: link(art: "")))
        XCTAssertEqual(emptyArt.artworkURL, fallback)
    }

    func testDroppedLinkRejectsInvalidVideoIDsAndOtherServices() {
        XCTAssertNil(LibraryBridge.droppedYouTubeLink(from: "lyra://load?v=short"))
        XCTAssertNil(LibraryBridge.droppedYouTubeLink(from: "lyra://load?v=dQw4w9WgXc%27"), "quote in the ID")
        XCTAssertNil(LibraryBridge.droppedYouTubeLink(from: "lyra://load?title=x"))
        XCTAssertNil(LibraryBridge.droppedYouTubeLink(from: "https://music.youtube.com/watch?v=\(videoID)"), "not a lyra link")
        XCTAssertNil(LibraryBridge.droppedYouTubeLink(from: link(art: nil, extra: "&service=spotify")))
        XCTAssertNotNil(LibraryBridge.droppedYouTubeLink(from: link(art: nil, extra: "&service=youtubeMusic")))
    }

    func testDroppedLinkDefaultsAndCleansText() throws {
        let parsed = try XCTUnwrap(LibraryBridge.droppedYouTubeLink(from: "  lyra://load?v=\(videoID)&title=%20%0A%20  "))
        XCTAssertEqual(parsed.title, "YouTube Track")
        XCTAssertEqual(parsed.artist, "")
    }

    // MARK: YouTube Music Library pane bridge

    func testYouTubeLibraryLoadValidatesEveryField() throws {
        let body: [String: Any] = [
            "action": "load", "deck": "B", "videoID": videoID,
            "title": "  Song \n Name ", "artist": "Artist",
            "artworkURL": "http://192.168.1.20/art.jpg", "autoPlay": true,
        ]
        guard case let .load(deck, trackID, title, artist, artworkURL, autoPlay)? = LibraryBridge.parseYouTubeLibraryLoad(body) else {
            return XCTFail("expected a load")
        }
        XCTAssertEqual(deck, .b)
        XCTAssertEqual(trackID, videoID)
        XCTAssertEqual(title, "Song Name")
        XCTAssertEqual(artist, "Artist")
        XCTAssertNil(artworkURL, "plain-HTTP artwork is dropped")
        XCTAssertEqual(autoPlay, true)

        guard case let .load(deckA, _, defaultTitle, _, httpsArt, _)? = LibraryBridge.parseYouTubeLibraryLoad(
            ["videoID": videoID, "artworkURL": "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"]
        ) else { return XCTFail("expected a load") }
        XCTAssertEqual(deckA, .a, "a missing deck means deck A")
        XCTAssertEqual(defaultTitle, "YouTube Track")
        XCTAssertEqual(httpsArt, "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg")

        XCTAssertNil(LibraryBridge.parseYouTubeLibraryLoad(["videoID": "not-a-valid-id"]))
        XCTAssertNil(LibraryBridge.parseYouTubeLibraryLoad(["videoID": 42]))
        XCTAssertNil(LibraryBridge.parseYouTubeLibraryLoad([:]))
    }

    func testCopyLinkMustBeHttpsOnTheServiceAllowList() {
        let good = "https://music.youtube.com/watch?v=\(videoID)"
        XCTAssertEqual(LibraryBridge.safeCopyLinkURL(good, service: .youtubeMusic), good)
        XCTAssertNil(LibraryBridge.safeCopyLinkURL("http://music.youtube.com/watch?v=\(videoID)", service: .youtubeMusic))
        XCTAssertNil(LibraryBridge.safeCopyLinkURL("https://evil.example/phish", service: .youtubeMusic))
        XCTAssertNil(LibraryBridge.safeCopyLinkURL("https://music.youtube.com.evil.example/x", service: .youtubeMusic))
        XCTAssertNil(LibraryBridge.safeCopyLinkURL("javascript:alert(1)", service: .youtubeMusic))
        XCTAssertNil(LibraryBridge.safeCopyLinkURL("https://music.youtube.com/" + String(repeating: "a", count: 2048), service: .youtubeMusic))
        XCTAssertNil(LibraryBridge.safeCopyLinkURL("", service: .youtubeMusic))
        XCTAssertNil(LibraryBridge.safeCopyLinkURL(nil, service: .youtubeMusic))
        XCTAssertNil(LibraryBridge.safeCopyLinkURL(good, service: .spotify), "another service's link is rejected")
    }

    // MARK: Sign-in pop-ups

    func testSignInPopupCapAndAllowList() {
        let google = URL(string: "https://accounts.google.com/ServiceLogin")!
        XCTAssertTrue(LibraryBridge.allowsSignInPopup(service: .youtubeMusic, openPopups: 0, target: google))
        XCTAssertTrue(LibraryBridge.allowsSignInPopup(service: .youtubeMusic, openPopups: 1, target: google))
        XCTAssertFalse(LibraryBridge.allowsSignInPopup(service: .youtubeMusic, openPopups: 2, target: google), "at most two pop-ups")
        XCTAssertFalse(LibraryBridge.allowsSignInPopup(service: .youtubeMusic, openPopups: 2, target: nil))

        XCTAssertTrue(LibraryBridge.allowsSignInPopup(service: .youtubeMusic, openPopups: 0, target: nil), "WebKit often has no target yet")
        XCTAssertTrue(LibraryBridge.allowsSignInPopup(service: .youtubeMusic, openPopups: 0, target: URL(string: "about:blank")!))
        XCTAssertTrue(LibraryBridge.allowsSignInPopup(service: .youtubeMusic, openPopups: 0, target: URL(string: "https://www.facebook.com/login")!), "SSO provider")

        XCTAssertFalse(LibraryBridge.allowsSignInPopup(service: .youtubeMusic, openPopups: 0, target: URL(string: "https://evil.example/")!))
        XCTAssertFalse(LibraryBridge.allowsSignInPopup(service: .youtubeMusic, openPopups: 0, target: URL(string: "http://accounts.google.com/")!), "https only")
        XCTAssertFalse(LibraryBridge.allowsSignInPopup(service: .youtubeMusic, openPopups: 0, target: URL(string: "http://192.168.1.20/")!))
        XCTAssertEqual(LibraryBridge.maxSignInPopups, 2)
    }
}
