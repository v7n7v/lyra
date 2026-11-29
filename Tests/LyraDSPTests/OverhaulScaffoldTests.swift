import XCTest
import Foundation
@testable import LyraCore

/// Overhaul scaffold (C0): the frozen plain-data contracts that are fully implemented in the scaffold
/// (WaveformData, the crate drag payload, the settings additions and the AI DJ setup projection).
/// Package tests live in their own files (see docs/plans/overhaul-ownership.md).
final class OverhaulScaffoldTests: XCTestCase {

    // MARK: WaveformData

    func testPerceptualCurveRoundTripsAndOrders() {
        XCTAssertEqual(WaveformData.encode(0), 0)
        XCTAssertEqual(WaveformData.encode(-1), 0)
        XCTAssertEqual(WaveformData.encode(.nan), 0)
        XCTAssertEqual(WaveformData.encode(1), 255)
        XCTAssertEqual(WaveformData.encode(4), 255)
        XCTAssertEqual(WaveformData.decode(0), 0)
        XCTAssertEqual(WaveformData.decode(255), 1, accuracy: 0.0001)
        // -48 dBFS and below is silence; just above it is 1.
        XCTAssertEqual(WaveformData.encode(0.001), 0)
        var previous: UInt8 = 0
        for db in stride(from: -47.0, through: 0.0, by: 1.0) {
            let value = WaveformData.encode(Float(pow(10, db / 20)))
            XCTAssertGreaterThan(value, previous)
            previous = value
            XCTAssertEqual(WaveformData.encode(WaveformData.decode(value)), value)
        }
    }

    private func ramp(columns: Int) -> [WaveformColumn] {
        (0..<columns).map { i in
            let v = UInt8(truncatingIfNeeded: i % 256)
            return WaveformColumn(lowPeak: v, lowRMS: v / 2, midPeak: 10, midRMS: 5, highPeak: 0, highRMS: 0, peak: v, rms: v / 2)
        }
    }

    func testMipLevelsHalveDownToAboutAThousandColumns() {
        let data = WaveformData(duration: 240, columns: ramp(columns: 36_000))
        XCTAssertEqual(data.version, WaveformData.formatVersion)
        XCTAssertEqual(data.columnsPerSecond, 150)
        XCTAssertEqual(data.columnCount, 36_000)
        XCTAssertEqual(data.levels.map(\.columnCount), [36_000, 18_000, 9_000, 4_500, 2_250, 1_125, 563])
        XCTAssertEqual(data.levels[1].columnsPerSecond, 75)
        XCTAssertLessThanOrEqual(data.levels.last!.columnCount, WaveformData.minimumMipColumns)
        // Peaks take the max of the pair.
        XCTAssertEqual(data.levels[1].column(at: 3).lowPeak, 7)
        XCTAssertEqual(data.levels[0].column(at: 99_999), .silent)
    }

    func testOddCountKeepsTheLastColumn() {
        let data = WaveformData(duration: 10, columns: ramp(columns: 1_001))
        XCTAssertEqual(data.levels.map(\.columnCount), [1_001, 501])
        XCTAssertEqual(data.levels[1].column(at: 500).peak, data.levels[0].column(at: 1_000).peak)
    }

    func testSliceReturnsOneColumnPerPixelAndSilenceOutsideTheSong() {
        let data = WaveformData(duration: 240, columns: ramp(columns: 36_000))
        let slice = data.slice(from: -1, to: 1, pixels: 300)
        XCTAssertEqual(slice.count, 300)
        XCTAssertEqual(slice[0], .silent)                       // before the song
        XCTAssertNotEqual(slice[299], .silent)
        XCTAssertEqual(data.slice(from: 300, to: 301, pixels: 10), Array(repeating: .silent, count: 10))
        XCTAssertTrue(data.slice(from: 2, to: 1, pixels: 10).isEmpty)
        XCTAssertTrue(data.slice(from: 0, to: 1, pixels: 0).isEmpty)
        XCTAssertEqual(data.overview(pixels: 800).count, 800)
        XCTAssertEqual(WaveformData.empty.slice(from: 0, to: 1, pixels: 4), Array(repeating: .silent, count: 4))
    }

    func testSliceAtFullResolutionReadsTheColumnsThemselves() {
        let data = WaveformData(duration: 240, columns: ramp(columns: 36_000))
        // 150 pixels for one second: exactly one column per pixel at level 0.
        let slice = data.slice(from: 10, to: 11, pixels: 150)
        XCTAssertEqual(slice[0], data.levels[0].column(at: 1_500))
        XCTAssertEqual(slice[149], data.levels[0].column(at: 1_649))
    }

    func testLevelChoiceFollowsColumnsPerPixel() {
        let data = WaveformData(duration: 240, columns: ramp(columns: 36_000))
        XCTAssertEqual(data.levelIndex(forColumnsPerPixel: 0.5), 0)
        XCTAssertEqual(data.levelIndex(forColumnsPerPixel: 1.9), 0)
        XCTAssertEqual(data.levelIndex(forColumnsPerPixel: 2), 1)
        XCTAssertEqual(data.levelIndex(forColumnsPerPixel: 9), 3)
        XCTAssertEqual(data.levelIndex(forColumnsPerPixel: 10_000), data.levels.count - 1)
    }

    func testSerializationRoundTripsAndRejectsDamage() throws {
        let data = WaveformData(duration: 12.5, columns: ramp(columns: 1_875))
        let bytes = data.serialized()
        let back = try XCTUnwrap(WaveformData(serialized: bytes))
        XCTAssertEqual(back, data)
        XCTAssertNil(WaveformData(serialized: Data()))
        XCTAssertNil(WaveformData(serialized: bytes.dropLast()))
        var wrongMagic = bytes
        wrongMagic[0] = 0x58
        XCTAssertNil(WaveformData(serialized: wrongMagic))
        var wrongVersion = bytes
        wrongVersion[4] = 0x7F
        XCTAssertNil(WaveformData(serialized: wrongVersion))
    }

    func testLegacyLearnedWaveformUpsamplesToFullResolution() {
        let slices = (0..<360).map { WaveformSlice(low: Float($0) / 360, mid: 0.5, high: 0.1, peak: 0.9) }
        let data = LearnedWaveformMigration.waveform(fromLegacySlices: slices, duration: 200)
        XCTAssertEqual(data.columnCount, 30_000)
        XCTAssertEqual(data.duration, 200)
        XCTAssertEqual(data.levels[0].column(at: 0).midRMS, WaveformData.encode(0.5))
        XCTAssertTrue(LearnedWaveformMigration.waveform(fromLegacySlices: [], duration: 200).isEmpty)
    }

    // MARK: Settings additions

    func testOldSettingsFilesDecodeWithRGBWaveformsAndKeepEverythingElse() throws {
        let old = #"{"autoPlayOnLoad": true, "interfaceMode": "lite", "autopilot": {"continueWhenQueueEnds": false}}"#
        let settings = try JSONDecoder().decode(StudioSettings.self, from: Data(old.utf8))
        XCTAssertEqual(settings.waveform, WaveformDisplaySettings())
        XCTAssertEqual(settings.waveform.style, .rgb)
        XCTAssertEqual(settings.waveform.defaultZoom, .bars8)
        XCTAssertTrue(settings.autoPlayOnLoad)
        XCTAssertEqual(settings.interfaceMode, .lite)
        XCTAssertFalse(settings.autopilot.continueWhenQueueEnds)
    }

    func testWaveformSettingsRoundTripAndTolerateUnknownValues() throws {
        var settings = StudioSettings()
        settings.waveform = WaveformDisplaySettings(style: .simple, defaultZoom: .bars16, showBarNumbers: false, showMixWindow: false)
        let back = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(back.waveform, settings.waveform)
        let odd = #"{"style": "laser", "defaultZoom": 3, "showBarNumbers": false}"#
        let partial = try JSONDecoder().decode(WaveformDisplaySettings.self, from: Data(odd.utf8))
        XCTAssertEqual(partial, WaveformDisplaySettings(showBarNumbers: false))
    }

    func testZoomSteps() {
        XCTAssertEqual(WaveformZoom.bars8.zoomedIn, .bars4)
        XCTAssertEqual(WaveformZoom.bars2.zoomedIn, .bars2)
        XCTAssertEqual(WaveformZoom.bars8.zoomedOut, .bars16)
        XCTAssertEqual(WaveformZoom.bars16.zoomedOut, .bars16)
        XCTAssertEqual(WaveformZoom.bars8.visibleSeconds(bpm: 120), 16, accuracy: 1e-9)
        XCTAssertEqual(WaveformZoom.bars8.visibleSeconds(bpm: nil), 16)
    }

    func testAIDJSetupProjectionKeepsStoredValues() {
        var settings = StudioSettings()
        settings.autopilot.style = .classic
        settings.autopilot.preferredLengthBeats = 16
        settings.autopilot.tempoMode = .holdNative
        settings.autopilot.arc = .build
        settings.autopilot.continueWhenQueueEnds = false
        let setup = AIDJSetup(settings: settings)
        XCTAssertEqual(setup.mixing, AIDJMixingSetup(style: .classic, blendBeats: 16, tempoMode: .holdNative, arc: .build))
        XCTAssertEqual(setup.whenQueueEnds, .stop)
        XCTAssertEqual(setup.applied(to: settings), settings)
        var changed = setup
        changed.whenQueueEnds = .keepGoing
        XCTAssertTrue(changed.applied(to: settings).autopilot.continueWhenQueueEnds)
        XCTAssertEqual(AIDJSetupMigration.migrated(settings), settings)
    }

    // MARK: Crate contracts

    func testCrateDragRoundTripsAndRejectsForeignText() throws {
        let drag = CrateTrackDrag(source: .youtube(videoID: "dQw4w9WgXcQ"), title: "Tizita", artist: "Hewan K.", durationSeconds: 241)
        XCTAssertEqual(CrateTrackDrag(dragText: drag.dragText), drag)
        let local = CrateTrackDrag(source: .local(path: "/Music/a.mp3"), title: "A", artist: "")
        XCTAssertEqual(CrateTrackDrag(dragText: local.dragText), local)
        XCTAssertNil(CrateTrackDrag(dragText: "https://music.youtube.com/watch?v=dQw4w9WgXcQ"))
        XCTAssertNil(CrateTrackDrag(dragText: CrateTrackDrag.prefix + "not base64"))
        let badID = CrateTrackDrag(source: .youtube(videoID: "short"), title: "x", artist: "")
        XCTAssertNil(CrateTrackDrag(dragText: badID.dragText))
        let relative = CrateTrackDrag(source: .local(path: "relative.mp3"), title: "x", artist: "")
        XCTAssertNil(CrateTrackDrag(dragText: relative.dragText))
        XCTAssertNil(CrateTrackDrag(dragText: CrateTrackDrag.prefix + String(repeating: "A", count: 20_000)))
        let long = CrateTrackDrag(source: .local(path: "/a.mp3"), title: String(repeating: "t", count: 1_000), artist: "")
        XCTAssertEqual(long.title.count, TrackRecord.maxTextLength)
    }

    func testTrackRecordCapsUntrustedText() {
        let record = TrackRecord(source: .stream(service: .spotify, trackID: "4uLU6hMCjMI75M1A2tKUQC"),
                                 title: String(repeating: "x", count: 900), artist: "A",
                                 bpm: -3, energy: 4, genreTags: Array(repeating: "g", count: 40))
        XCTAssertEqual(record.title.count, TrackRecord.maxTextLength)
        XCTAssertNil(record.bpm)
        XCTAssertEqual(record.energy, 1)
        XCTAssertEqual(record.genreTags.count, 12)
        XCTAssertEqual(record.origin, .spotify)
        XCTAssertEqual(record.origin.tag, "SP")
        XCTAssertEqual(TrackOrigin.of(.local(path: "/a")), .library)
    }

    func testMixFitLightsUseTheFrozenThresholds() {
        let ref = MixFitTrack(bpm: 128)
        XCTAssertEqual(MixFit.evaluate(MixFitTrack(bpm: 129), against: ref).tempoLight, .green)
        XCTAssertEqual(MixFit.evaluate(MixFitTrack(bpm: 131.5), against: ref).tempoLight, .amber)
        XCTAssertEqual(MixFit.evaluate(MixFitTrack(bpm: 140), against: ref).tempoLight, .grey)
        let half = MixFit.evaluate(MixFitTrack(bpm: 64), against: ref)
        XCTAssertTrue(half.usesHalving)
        XCTAssertEqual(half.tempoLight, .green)
        XCTAssertEqual(MixFit.evaluate(MixFitTrack(), against: ref).tempoLight, .unknown)
    }

    func testTrackIndexUpsertsRemovesAndFinds() {
        var index = TrackIndex()
        index.upsert([TrackRecord(source: .local(path: "/a.mp3"), title: "Tizita Nights", artist: "Selam Band"),
                      TrackRecord(source: .local(path: "/b.mp3"), title: "Addis Sunrise", artist: "Lij Dawit")])
        index.upsert([TrackRecord(source: .local(path: "/a.mp3"), title: "Tizita Nights (Edit)", artist: "Selam Band")])
        XCTAssertEqual(index.count, 2)
        XCTAssertEqual(index.search(TrackSearchQuery(text: "tizita")).map(\.record.title), ["Tizita Nights (Edit)"])
        XCTAssertEqual(index.search(TrackSearchQuery()).count, 2)
        index.remove(ids: ["/a.mp3"])
        XCTAssertEqual(index.records.map(\.title), ["Addis Sunrise"])
    }

    @MainActor
    func testCrateStoreKeepsOrderAndSkipsDuplicates() {
        let store = CrateStore()
        let crate = store.create(name: "  ")
        XCTAssertEqual(crate.name, "Untitled crate")
        let refs = ["/1", "/2", "/3"].map { CrateTrackRef(source: .local(path: $0), title: $0, artist: "") }
        store.add(refs, to: crate.id, at: nil)
        store.add([CrateTrackRef(source: .local(path: "/2"), title: "dup", artist: "")], to: crate.id, at: 0)
        XCTAssertEqual(store.crates[0].tracks.map(\.title), ["/1", "/2", "/3"])
        store.move(in: crate.id, fromOffsets: IndexSet(integer: 2), toOffset: 0)
        XCTAssertEqual(store.crates[0].tracks.map(\.title), ["/3", "/1", "/2"])
        store.rename(crate.id, to: "Warm-up")
        XCTAssertEqual(store.crates[0].name, "Warm-up")
        store.delete(crate.id)
        XCTAssertTrue(store.crates.isEmpty)
    }

    func testCacheKeyFileNameHoldsNoUserText() {
        let key = WaveformCacheKey(contentHash: "AB/../cd ef", byteSize: 1_234, modificationTime: 99.9)
        XCTAssertEqual(key.contentHash, "abcdef")
        XCTAssertEqual(key.fileName, "abcdef-1234-99-v\(WaveformData.formatVersion).lywf")
    }

    func testLearnedWaveformFlagFollowsTheStoredSlices() {
        XCTAssertFalse(TrackMemory(trackID: "a").hasLearnedWaveform)
        XCTAssertFalse(TrackMemory(trackID: "b", learnedWaveform: []).hasLearnedWaveform)
        XCTAssertTrue(TrackMemory(trackID: "c", learnedWaveform: [WaveformSlice()]).hasLearnedWaveform)
    }

    // MARK: Anchors

    func testNewAnchorsBelongToTheirConsole() {
        XCTAssertEqual(TutorialAnchor.aiDJKey.console, .advanced)
        XCTAssertEqual(TutorialAnchor.aiDJHeaderKey.console, .both)
        XCTAssertEqual(TutorialAnchor.crateSongTable.console, .both)
        XCTAssertTrue(TutorialAnchor.crateUpNext.isInCrate)
        XCTAssertFalse(TutorialAnchor.headerMenu.isInCrate)
    }
}
