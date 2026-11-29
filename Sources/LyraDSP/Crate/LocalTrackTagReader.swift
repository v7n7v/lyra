#if canImport(AVFoundation)
import AVFoundation
import Foundation
import LyraCore

// Overhaul ownership: E2 (wave 1). Reads a local file's tags (title, artist, genre, length) without decoding any
// audio, so the crate can show real names and genres for a big import within moments. Runs off the main actor; the
// text is untrusted (a tag can hold anything), so it is cleaned and capped here and again by `TrackRecord`.

public enum LocalTrackTagReader {
    /// Longest file the reader reports a length for (the analysis refuses longer ones too).
    static let maxReasonableSeconds: Double = 24 * 3600

    /// The tags of `url`. Missing or unreadable tags are nil; this never throws.
    public static func read(_ url: URL) async -> LocalTrackTags {
        let asset = AVURLAsset(url: url)
        var tags = LocalTrackTags()
        if let duration = try? await asset.load(.duration) {
            let seconds = duration.seconds
            if seconds.isFinite, seconds > 0, seconds < maxReasonableSeconds { tags.durationSeconds = seconds }
        }
        if let common = try? await asset.load(.commonMetadata) {
            tags.title = await string(common, .commonIdentifierTitle)
            tags.artist = await string(common, .commonIdentifierArtist)
        }
        if let all = try? await asset.load(.metadata) {
            for identifier in genreIdentifiers {
                if let genre = await string(all, identifier) {
                    tags.genre = genre
                    break
                }
            }
        }
        return tags
    }

    private static let genreIdentifiers: [AVMetadataIdentifier] = [
        .id3MetadataContentType, .iTunesMetadataUserGenre, .quickTimeMetadataGenre, .commonIdentifierType
    ]

    private static func string(_ items: [AVMetadataItem], _ identifier: AVMetadataIdentifier) async -> String? {
        guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier).first,
              let value = try? await item.load(.stringValue) else { return nil }
        let cleaned = ResolverText.cleanField(value, max: TrackRecord.maxTextLength)
        return cleaned.isEmpty ? nil : cleaned
    }
}
#else
// Windows: title and artist through the C layer (Media Foundation property store); the length through the
// AVAudioFile stand-in. Genre needs a new C entry point (PKEY_Music_Genre via IPropertyStore) and is nil until then.
import Foundation
import CLyraWinAudio
import LyraCore

public enum LocalTrackTagReader {
    static let maxReasonableSeconds: Double = 24 * 3600

    public static func read(_ url: URL) async -> LocalTrackTags {
        var tags = LocalTrackTags()
        var title = [CChar](repeating: 0, count: 1024)
        var artist = [CChar](repeating: 0, count: 1024)
        let status = lyraWithWidePath(url) { lyra_read_tags($0, &title, 1024, &artist, 1024) }
        if status >= 0 {
            let t = ResolverText.cleanField(String(cString: title), max: TrackRecord.maxTextLength)
            let a = ResolverText.cleanField(String(cString: artist), max: TrackRecord.maxTextLength)
            tags.title = t.isEmpty ? nil : t
            tags.artist = a.isEmpty ? nil : a
        }
        if let file = try? AVAudioFile(forReading: url) {
            let seconds = Double(file.length) / file.processingFormat.sampleRate
            if seconds.isFinite, seconds > 0, seconds < maxReasonableSeconds { tags.durationSeconds = seconds }
        }
        return tags
    }
}
#endif
