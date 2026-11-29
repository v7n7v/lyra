#if os(Windows)
import XCTest
import Foundation
import CLyraWinAudio
import CLyraWinAudioTestSupport
import LyraCore
@testable import LyraWinAudio

/// `MFAudioFileDecoder.readTrackTags` reads the genre (`PKEY_Music_Genre`) next to the title and artist.
final class WinGenreTagTests: XCTestCase {
    private func wide(_ s: String) -> [UInt16] { Array(s.utf16) + [0] }

    /// A tagged file, or nil when this machine has no encoder (the MP3 encoder is missing on some editions) or cannot
    /// write tags into the format.
    private func taggedFile(codec: Int32, ext: String, genres: String?) throws -> URL? {
        let wav = tempURL("genre-in.wav")
        let out = tempURL("genre.\(ext)")
        try writeWAV(sineStereo(hz: 330, seconds: 1), to: wav)
        defer { try? FileManager.default.removeItem(at: wav) }
        let encoded = wide(wav.path).withUnsafeBufferPointer { a in
            wide(out.path).withUnsafeBufferPointer { b in lyra_test_encode(a.baseAddress, b.baseAddress, codec) }
        }
        guard encoded == 0 else { return nil }
        let wrote = wide(out.path).withUnsafeBufferPointer { lyra_test_write_tags($0.baseAddress, "Genre Song", "Genre Artist") }
        guard wrote == 0 else { try? FileManager.default.removeItem(at: out); return nil }
        if let genres {
            let g = wide(out.path).withUnsafeBufferPointer { lyra_test_write_genre($0.baseAddress, genres) }
            guard g == 0 else { try? FileManager.default.removeItem(at: out); return nil }
        }
        return out
    }

    func testTheGenreComesBackWithTheTitleAndArtist() async throws {
        var checked = 0
        for (codec, ext) in [(Int32(LYRA_TEST_CODEC_MP3), "mp3"), (Int32(LYRA_TEST_CODEC_AAC), "m4a")] {
            guard let url = try taggedFile(codec: codec, ext: ext, genres: "Ethiopian Jazz") else { continue }
            defer { try? FileManager.default.removeItem(at: url) }
            let tags = await MFAudioFileDecoder().readTrackTags(url: url)
            XCTAssertEqual(tags.genre, "Ethiopian Jazz", ext)
            XCTAssertEqual(tags.title, "Genre Song", ext)
            XCTAssertEqual(tags.artist, "Genre Artist", ext)
            checked += 1
        }
        if checked == 0 { throw XCTSkip("no encoder here can write a tagged file") }
    }

    func testAnUntaggedFileAndAMissingOneHaveNoGenre() async throws {
        guard let plain = try taggedFile(codec: Int32(LYRA_TEST_CODEC_AAC), ext: "m4a", genres: nil) else { throw XCTSkip("no AAC encoder here") }
        defer { try? FileManager.default.removeItem(at: plain) }
        let none = await MFAudioFileDecoder().readTrackTags(url: plain)
        XCTAssertNil(none.genre)
        XCTAssertEqual(none.title, "Genre Song")
        let missing = await MFAudioFileDecoder().readTrackTags(url: tempURL("nothing.mp3"))
        XCTAssertNil(missing.genre)
    }

    /// An MP4 tag holds one genre, so this needs a format whose property handler takes a vector (MP3's ID3).
    func testSeveralGenresAreJoinedWithACommaAndASpace() async throws {
        var checked = 0
        for (codec, ext) in [(Int32(LYRA_TEST_CODEC_MP3), "mp3"), (Int32(LYRA_TEST_CODEC_AAC), "m4a")] {
            guard let many = try taggedFile(codec: codec, ext: ext, genres: "House\nDeep House") else { continue }
            defer { try? FileManager.default.removeItem(at: many) }
            let joined = await MFAudioFileDecoder().readTrackTags(url: many)
            XCTAssertEqual(joined.genre, "House, Deep House", ext)
            checked += 1
        }
        if checked == 0 { throw XCTSkip("no encoder here writes a multi-valued genre (MP4 holds one, the MP3 encoder is missing)") }
    }
}
#endif
