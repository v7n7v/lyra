import XCTest
@testable import LyraCore

/// U6: the filter chips under the search field.
final class CrateFilterChipsTests: XCTestCase {
    func testNoFiltersNoChips() {
        XCTAssertTrue(CrateFilterChips.chips(for: TrackFilters()).isEmpty)
    }

    func testChipsAppearInAFixedOrder() {
        let filters = TrackFilters(fitsDeck: .a, bpmRange: 124.3...131.2, genre: "Ethiopian", energyRange: 0.67...1, origins: [.youTubeMusic, .library])
        let chips = CrateFilterChips.chips(for: filters)
        XCTAssertEqual(chips.map(\.id), ["fits", "tempo", "genre", "energy", "origins"])
        XCTAssertEqual(chips.map(\.title), ["Fits deck A", "124–132 BPM", "Ethiopian", "High energy", "Library · YouTube Music"])
        XCTAssertTrue(chips[0].showsLight)
        XCTAssertFalse(chips[1].showsLight)
    }

    func testTempoTitleCollapsesAFlatRange() {
        XCTAssertEqual(CrateFilterChips.tempoTitle(128...128), "128 BPM")
        XCTAssertEqual(CrateFilterChips.tempoTitle(123.2...132.8), "123–133 BPM")
    }

    func testManySourcesAreCounted() {
        XCTAssertEqual(CrateFilterChips.originsTitle([.library, .history, .youTubeMusic]), "3 sources")
        XCTAssertEqual(CrateFilterChips.originsTitle([.spotify]), "Spotify")
    }

    func testBlankGenreMakesNoChip() {
        var filters = TrackFilters()
        filters.genre = "   "
        XCTAssertTrue(CrateFilterChips.chips(for: filters).isEmpty)
    }

    func testResultCountText() {
        XCTAssertEqual(CrateFilterChips.resultCountText(0, isSearching: true), "No results")
        XCTAssertEqual(CrateFilterChips.resultCountText(0, isSearching: false), "No songs")
        XCTAssertEqual(CrateFilterChips.resultCountText(1, isSearching: true), "1 result")
        XCTAssertEqual(CrateFilterChips.resultCountText(38, isSearching: true), "38 results")
        XCTAssertEqual(CrateFilterChips.resultCountText(12_410, isSearching: false), "12,410 songs")
        XCTAssertEqual(CrateFilterChips.resultCountText(1, isSearching: false), "1 song")
    }

    func testFitToggle() {
        let on = CrateFilterChips.togglingFit(TrackFilters(), deck: .a)
        XCTAssertEqual(on.fitsDeck, .a)
        XCTAssertEqual(CrateFilterChips.togglingFit(on, deck: .b).fitsDeck, .b)
        XCTAssertNil(CrateFilterChips.togglingFit(on, deck: .a).fitsDeck)
    }

    func testTempoToggleUsesFourPercentAroundThePlayingDeck() throws {
        let on = CrateFilterChips.togglingTempo(TrackFilters(), referenceBPM: 128)
        let range = try XCTUnwrap(on.bpmRange)
        XCTAssertEqual(range.lowerBound, 128 * 0.96, accuracy: 1e-9)
        XCTAssertEqual(range.upperBound, 128 * 1.04, accuracy: 1e-9)
        XCTAssertNil(CrateFilterChips.togglingTempo(on, referenceBPM: 128).bpmRange)
        XCTAssertNil(CrateFilterChips.togglingTempo(TrackFilters(), referenceBPM: nil).bpmRange, "nothing playing: nothing to centre on")
        XCTAssertNil(CrateFilterChips.togglingTempo(on, referenceBPM: nil).bpmRange, "an active chip can always be switched off")
    }

    func testGenreToggleIsCaseInsensitiveAndCapped() {
        let on = CrateFilterChips.togglingGenre(TrackFilters(), genre: " Ethiopian ")
        XCTAssertEqual(on.genre, "Ethiopian")
        XCTAssertNil(CrateFilterChips.togglingGenre(on, genre: "ethiopian").genre)
        XCTAssertEqual(CrateFilterChips.togglingGenre(on, genre: "House").genre, "House")
        XCTAssertNil(CrateFilterChips.togglingGenre(TrackFilters(), genre: "   ").genre)
        XCTAssertEqual(CrateFilterChips.togglingGenre(TrackFilters(), genre: String(repeating: "x", count: 500)).genre?.count, 60)
    }

    func testEnergyBands() {
        for band in CrateEnergyBand.allCases {
            XCTAssertEqual(CrateEnergyBand(range: band.range), band)
        }
        XCTAssertNil(CrateEnergyBand(range: 0.1...0.9))
        let on = CrateFilterChips.togglingEnergy(TrackFilters(), band: .high)
        XCTAssertEqual(on.energyRange, CrateEnergyBand.high.range)
        XCTAssertEqual(CrateFilterChips.togglingEnergy(on, band: .low).energyRange, CrateEnergyBand.low.range)
        XCTAssertNil(CrateFilterChips.togglingEnergy(on, band: .high).energyRange)
        // The bands cover 0...1 without a gap.
        XCTAssertEqual(CrateEnergyBand.low.range.upperBound, CrateEnergyBand.medium.range.lowerBound)
        XCTAssertEqual(CrateEnergyBand.medium.range.upperBound, CrateEnergyBand.high.range.lowerBound)
    }

    func testOriginToggle() {
        let on = CrateFilterChips.togglingOrigin(TrackFilters(), origin: .history)
        XCTAssertEqual(on.origins, [.history])
        XCTAssertTrue(CrateFilterChips.togglingOrigin(on, origin: .history).origins.isEmpty)
    }

    func testRemovingAChipRemovesOnlyItsFilter() {
        let filters = TrackFilters(fitsDeck: .b, bpmRange: 120...130, genre: "House", energyRange: 0...0.34, origins: [.library])
        let chips = CrateFilterChips.chips(for: filters)
        var rest = filters
        for chip in chips {
            let before = CrateFilterChips.chips(for: rest).count
            rest = CrateFilterChips.removing(chip, from: rest)
            XCTAssertEqual(CrateFilterChips.chips(for: rest).count, before - 1)
        }
        XCTAssertTrue(rest.isEmpty)
    }

    func testDefaultFitDeck() {
        XCTAssertEqual(CrateFilterChips.defaultFitDeck(playing: .b, loaded: [.a, .b]), .b)
        XCTAssertEqual(CrateFilterChips.defaultFitDeck(playing: nil, loaded: [.b]), .b)
        XCTAssertEqual(CrateFilterChips.defaultFitDeck(playing: nil, loaded: [.a, .b]), .a)
        XCTAssertNil(CrateFilterChips.defaultFitDeck(playing: nil, loaded: []))
    }
}
