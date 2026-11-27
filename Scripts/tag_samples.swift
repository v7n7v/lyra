#!/usr/bin/env swift
// Embeds title / artist / album / comment tags into Lyra's bundled sample songs.
//
//   swift Scripts/tag_samples.swift <file.m4a> [<file.m4a> ...]
//
// Lyra reads a local file's title and artist from AVAsset common metadata (LocalDeckPlayer.readMetadata),
// and falls back to the file name ("starting-over") when they are missing. The converted samples carry no
// tags, so this script writes them. It re-wraps the existing AAC stream with AVAssetExportSession's
// passthrough preset: the compressed audio packets are copied untouched (no re-encode), only the container
// metadata changes. Idempotent: tagging an already tagged file rewrites the same tags.
//
// Tags are written under the iTunes identifiers (the native m4a atoms) plus the common identifiers, so
// both AVFoundation's commonMetadata and Spotlight / afinfo / mdls see them.
import AVFoundation
import Foundation

struct Tags {
    let title: String
    let artist = "Tricks & Traps"
    let album = "Cutting Edge Music from the Past, Present and Future"
    let comment = "CC0 — opengameart.org"
}

// Keyed by file name (the sample id). Keep in step with TutorialSampleLibrary.
let tagsByFile: [String: Tags] = [
    "starting-over.m4a": Tags(title: "Starting Over"),
    "lost-utopia.m4a": Tags(title: "Lost Utopia"),
    "flying-temple.m4a": Tags(title: "Flying Temple"),
    "ascend.m4a": Tags(title: "Ascend"),
    "glory-days.m4a": Tags(title: "Glory Days"),
]

func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
    let m = AVMutableMetadataItem()
    m.identifier = identifier
    m.value = value as NSString
    m.dataType = kCMMetadataBaseDataType_UTF8 as String
    m.extendedLanguageTag = "und"
    return m
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("tag_samples: \(message)\n".utf8))
    exit(1)
}

/// Tags read back from the file.
func readBack(_ url: URL) async throws -> (title: String?, artist: String?, album: String?, comment: String?) {
    let asset = AVURLAsset(url: url)
    let all = try await asset.load(.metadata)
    func string(_ identifier: AVMetadataIdentifier) async -> String? {
        guard let first = AVMetadataItem.metadataItems(from: all, filteredByIdentifier: identifier).first else { return nil }
        return try? await first.load(.stringValue)
    }
    let title = await string(.commonIdentifierTitle)
    let artist = await string(.commonIdentifierArtist)
    let album = await string(.commonIdentifierAlbumName)
    let comment = await string(.iTunesMetadataUserComment)
    return (title, artist, album, comment)
}

func tag(_ source: URL) async throws {
    guard let tags = tagsByFile[source.lastPathComponent] else {
        fail("no tags defined for \(source.lastPathComponent)")
    }
    let asset = AVURLAsset(url: source)
    guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
        fail("cannot create a passthrough export for \(source.lastPathComponent)")
    }
    // Write next to the source (same volume) so the final replace is atomic.
    let temp = source.deletingLastPathComponent()
        .appendingPathComponent(".tagging-\(UUID().uuidString).m4a")
    defer { try? FileManager.default.removeItem(at: temp) }

    export.shouldOptimizeForNetworkUse = true   // moov atom first: opens instantly
    export.metadata = [
        item(.iTunesMetadataSongName, tags.title),
        item(.iTunesMetadataArtist, tags.artist),
        item(.iTunesMetadataAlbum, tags.album),
        item(.iTunesMetadataUserComment, tags.comment),
        item(.commonIdentifierTitle, tags.title),
        item(.commonIdentifierArtist, tags.artist),
        item(.commonIdentifierAlbumName, tags.album),
    ]
    try await export.export(to: temp, as: .m4a)

    let back = try await readBack(temp)
    guard back.title == tags.title, back.artist == tags.artist, back.album == tags.album else {
        fail("\(source.lastPathComponent): tags did not survive the export (title=\(back.title ?? "nil"))")
    }
    _ = try FileManager.default.replaceItemAt(source, withItemAt: temp)
    print("tagged \(source.lastPathComponent): \"\(tags.title)\" / \(tags.artist) / comment: \(back.comment ?? "(none)")")
}

let paths = CommandLine.arguments.dropFirst()
if paths.isEmpty { fail("usage: tag_samples.swift <file.m4a> [<file.m4a> ...]") }
for path in paths {
    let url = URL(fileURLWithPath: path)
    guard FileManager.default.fileExists(atPath: url.path) else { fail("missing file \(path)") }
    do { try await tag(url) } catch { fail("\(url.lastPathComponent): \(error.localizedDescription)") }
}
