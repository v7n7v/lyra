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
