import XCTest
import Foundation
import LyraCore
import LyraWinUI
@testable import LyraWinAppModel
@testable import LyraWinConsole

/// An in-memory waveform cache (the app's is a disk cache under Application Support; tests must not touch it).
final class MemoryWaveformCache: WaveformCaching, @unchecked Sendable {
    static var maximumBytes: Int64 { 1_000_000 }
    private let lock = NSLock()
    private var items: [String: WaveformData] = [:]
    func waveform(for key: WaveformCacheKey) -> WaveformData? { lock.lock(); defer { lock.unlock() }; return items[key.fileName] }
    func store(_ waveform: WaveformData, for key: WaveformCacheKey) { lock.lock(); items[key.fileName] = waveform; lock.unlock() }
    func trim(toBytes bytes: Int64) {}
}

/// A model with a small library (BPM, key and energy known), a playing deck, a queue and a crate, shown in a headless window.
@MainActor
enum CrateScenario {
    struct Song { var title: String; var artist: String; var bpm: Double; var pitch: Int; var minor: Bool; var energy: Double; var seconds: Double; var origin: TrackOrigin = .library }

    static let songs: [Song] = [
        Song(title: "Tizita Nights", artist: "Selam Band", bpm: 128.0, pitch: 0, minor: false, energy: 0.9, seconds: 312),
        Song(title: "Tizita (Club Edit)", artist: "Hewan K.", bpm: 127.0, pitch: 7, minor: false, energy: 1.0, seconds: 281, origin: .youTubeMusic),
        Song(title: "Addis Sunrise", artist: "Lij Dawit", bpm: 126.5, pitch: 9, minor: true, energy: 0.8, seconds: 363),
        Song(title: "Old Tizita Dub", artist: "Kebede Trio", bpm: 130.0, pitch: 4, minor: true, energy: 0.7, seconds: 347, origin: .youTubeMusic),
        Song(title: "Tizita Remembered", artist: "Meron A.", bpm: 124.0, pitch: 3, minor: false, energy: 0.4, seconds: 260),
        Song(title: "Merkato Run (Tizita mix)", artist: "Abel & Co", bpm: 132.0, pitch: 3, minor: true, energy: 1.0, seconds: 238, origin: .youTubeMusic),
        Song(title: "Gondar Tizita", artist: "Selam Band", bpm: 125.0, pitch: 0, minor: false, energy: 0.5, seconds: 330),
        Song(title: "Tizita Live at Fendika", artist: "House Ensemble", bpm: 128.0, pitch: 11, minor: false, energy: 0.8, seconds: 432, origin: .history),
        Song(title: "Blue Nile Tizita", artist: "Hewan K.", bpm: 129.0, pitch: 7, minor: false, energy: 0.9, seconds: 295, origin: .youTubeMusic),
        Song(title: "Tizita Instrumental", artist: "Kebede Trio", bpm: 126.0, pitch: 1, minor: false, energy: 0.3, seconds: 381),
        Song(title: "Tizita 2024", artist: "Lij Dawit", bpm: 127.5, pitch: 2, minor: false, energy: 1.0, seconds: 227, origin: .youTubeMusic),
        Song(title: "Tizita (Acoustic)", artist: "Meron A.", bpm: 124.5, pitch: 0, minor: false, energy: 0.2, seconds: 242),
    ]

    /// Real (tiny) files so a load has something to point at; each has distinct bytes (the cache key hashes content).
    static func fileURL(_ song: Song, in box: ConsoleSandbox) -> URL {
        let url = box.directory.appendingPathComponent(song.title.replacingOccurrences(of: "/", with: "-") + ".mp3")
        if !FileManager.default.fileExists(atPath: url.path) { try? Data(song.title.utf8 + [UInt8](repeating: 7, count: 64)).write(to: url) }
        return url
    }

    static func record(_ song: Song, in box: ConsoleSandbox, hasWaveform: Bool = false) -> TrackRecord {
        let source: QueueSource
        switch song.origin {
        case .youTubeMusic:
            let digits = String(song.title.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) % 99_999_999_999 })
            source = .youtube(videoID: String(repeating: "0", count: 11 - digits.count) + digits)
        default: source = .local(path: fileURL(song, in: box).path)
        }
        return TrackRecord(source: source, origin: song.origin, title: song.title, artist: song.artist, durationSeconds: song.seconds,
                           bpm: song.bpm, key: MusicalKey(pitchClass: song.pitch, isMinor: song.minor), energy: song.energy,
                           genreTags: ["Ethiopian"], hasWaveform: hasWaveform)
    }

    static func model(in box: ConsoleSandbox, withWaveforms: Bool = true) -> StudioViewModel {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.chooseInterfaceModeAtFirstLaunch(.advanced)
        box.track(model)
        // Deck A plays Flying Temple at 128 BPM in 8B, the reference for the fit lights.
        StageScenario.load(model, .a, title: "Flying Temple", bpm: 128, seconds: 200, position: 101, playing: true)
        model.deckAnalysis[.a] = TrackAnalysis(source: .offline, durationSeconds: 200,
                                               grid: BeatGrid(bpm: 128, firstBeatSeconds: 0.2, confidence: 0.95),
                                               key: MusicalKey(pitchClass: 0, isMinor: false, confidence: 0.9))
        let blueNile = record(songs[8], in: box)
        model.modifyDeck(.b) { $0.track = TrackMetadata(id: blueNile.source.trackID, title: "Blue Nile Tizita", artist: "Hewan K.", duration: 200, source: .youtubeMusic(videoID: "00000000000", url: "https://music.youtube.com/watch?v=00000000000")) }
        let records = songs.map { record($0, in: box, hasWaveform: withWaveforms) }
        model.trackLibrary.index.upsert(records)
        for r in records where r.origin == .library { model.localLibraryFiles.append(URL(fileURLWithPath: r.source.trackID)) }
        // The queue: three songs, one pinned.
        let items = [records[8], records[2], records[7]].map { $0.queueItem }
        model.queue.append(items)
        model.queue.setPinned(items[2].id, true)
        // A crate.
        let crate = model.trackLibrary.crates.create(name: "Warm-up")
        model.trackLibrary.crates.add(records.prefix(4).map { CrateTrackRef(source: $0.source, title: $0.title, artist: $0.artist, durationSeconds: $0.durationSeconds) }, to: crate.id, at: nil)
        return model
    }

    /// The mini-waveform source for the scenario: every file song has a stored waveform in a memory cache.
    static func miniSource(for box: ConsoleSandbox) -> MiniWaveformSource {
        let cache = MemoryWaveformCache()
        for (i, song) in songs.enumerated() where song.origin != .youTubeMusic {
            let url = fileURL(song, in: box)
            if let key = WaveformContentHash.cacheKey(for: url) {
                cache.store(TestWaveforms.data(seconds: 40, bpm: song.bpm + Double(i % 3)), for: key)
            }
        }
        return MiniWaveformSource(cache: cache, learned: LearnedWaveformStore(directory: box.directory.appendingPathComponent("learned")))
    }

    /// The crate in a headless window of `width` x `height`, open in `state`.
    static func crateWindow(_ model: StudioViewModel, box: ConsoleSandbox, width: Double = 1440, height: Double = 900,
                            state: CrateBrowseState = .browse, frame: Rect? = nil) -> (window: Window, crate: CrateView) {
        model.crateBrowseState = state
        let window = ConsoleTestEnv.headlessWindow(width, height)
        let crate = CrateView(model: model)
        window.rootView.addSubview(crate)
        crate.frame = frame ?? (state == .collapsed ? Rect(14, height - 50, width - 28, 40) : Rect(14, 286, width - 28, height - 286 - 10))
        let gfx = ConsoleTestEnv.graphics
        crate.centre.table.miniWaveformProvider.runsSynchronously = true
        crate.centre.table.miniWaveformProvider.configure(source: miniSource(for: box), graphics: gfx)
        crate.refresh()
        window.rootView.layoutIfNeeded()
        _ = window.renderToBitmap()      // a first draw asks for the mini waveforms; the next one has them
        return (window, crate)
    }
}

/// Synthetic rows for the virtualisation tests.
enum SyntheticRows {
    static func make(_ n: Int) -> [SongTableRow] {
        (0..<n).map { i in
            let record = TrackRecord(source: .local(path: "C:\\Music\\song \(i).mp3"), title: "Song \(i)", artist: "Artist \(i % 50)",
                                     durationSeconds: 200 + Double(i % 120), bpm: 100 + Double(i % 60),
                                     key: MusicalKey(pitchClass: i % 12, isMinor: i % 2 == 0), energy: Double(i % 10) / 10)
            return SongTableRow.make(result: TrackSearchResult(record: record, matchScore: 1, fit: nil), position: i + 1, loadedOn: nil, isPlayed: false)
        }
    }
}
