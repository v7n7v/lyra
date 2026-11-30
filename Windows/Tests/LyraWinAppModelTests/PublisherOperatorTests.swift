import XCTest
import LyraCore
@testable import LyraWinAppModel

/// The Combine operators the overhaul code uses on top of LyraCore's `CombineCompat` (PublisherOperators*.swift).
final class PublisherOperatorTests: XCTestCase {

    @MainActor
    private final class Box: ObservableObject {
        @Published var value = 0
        @Published var text = ""
    }

    func testFilterMergeCombineLatestAndErasure() async throws {
        try await Self.basicScenario()
    }

    @MainActor
    private static func basicScenario() async throws {
        let box = Box()
        var evens: [Int] = []
        let t1 = box.$value.dropFirst().filter { $0 % 2 == 0 }.sink { evens.append($0) }
        for n in 1...6 { box.value = n }
        XCTAssertEqual(evens, [2, 4, 6])
        t1.cancel()

        // merge: both sources reach one sink (the multi argument overloads too).
        var merged = 0
        let t2 = box.$value.dropFirst().map { _ in () }
            .merge(with: box.$text.dropFirst().map { _ in () },
                   box.$value.dropFirst().filter { $0 > 100 }.map { _ in () })
            .sink { merged += 1 }
        box.value = 7
        box.text = "x"
        box.value = 101   // reaches the first and the third source
        XCTAssertEqual(merged, 4)
        t2.cancel()

        // combineLatest emits only once both sides have a value, then on every change of either.
        var pairs: [String] = []
        let t3 = box.$value.dropFirst().combineLatest(box.$text.dropFirst()).sink { pairs.append("\($0.0)/\($0.1)") }
        box.value = 1
        XCTAssertTrue(pairs.isEmpty)
        box.text = "a"
        box.value = 2
        XCTAssertEqual(pairs, ["1/a", "2/a"])
        t3.cancel()

        // AnyPublisher is a plain wrapper; share() keeps each subscriber's own dropFirst.
        let erased: AnyPublisher<Int, Never> = box.$value.dropFirst().share().eraseToAnyPublisher()
        var seen: [Int] = []
        let t4 = erased.sink { seen.append($0) }
        box.value = 500
        XCTAssertEqual(seen, [500])
        t4.cancel()
        box.value = 501
        XCTAssertEqual(seen, [500], "a cancelled subscription is silent")
    }

    func testDebounceDeliversOnlyTheLastValueAfterTheQuietAndStopsWhenCancelled() async throws {
        try await Self.debounceScenario()
    }

    @MainActor
    private static func debounceScenario() async throws {
        let box = Box()
        var got: [Int] = []
        let token = box.$value.dropFirst().debounce(for: .milliseconds(60), scheduler: DispatchQueue.main).sink { got.append($0) }
        box.value = 1
        box.value = 2
        box.value = 3
        XCTAssertTrue(got.isEmpty, "nothing during the burst")
        await waitUntil(5, "debounced value") { got == [3] }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(got, [3], "one value for the burst")

        box.value = 4
        token.cancel()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(got, [3], "cancelling drops the pending value")
    }

    func testThrottleLatestDeliversTheFirstThenTheLatestOfEachWindow() async throws {
        try await Self.throttleScenario()
    }

    @MainActor
    private static func throttleScenario() async throws {
        let box = Box()
        var got: [Int] = []
        let token = box.$value.dropFirst().throttle(for: .milliseconds(120), scheduler: DispatchQueue.main, latest: true)
            .sink { got.append($0) }
        box.value = 1          // the first goes at once
        box.value = 2
        box.value = 3          // the latest of the window goes when it ends
        XCTAssertEqual(got, [1])
        await waitUntil(5, "end of the window") { got == [1, 3] }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(got, [1, 3], "nothing more once the window passed with nothing held")
        box.value = 4          // a new window opens at once
        XCTAssertEqual(got, [1, 3, 4])
        token.cancel()
        XCTAssertEqual(LyraInterval.milliseconds(150).seconds, 0.15, accuracy: 1e-12)
        XCTAssertEqual(LyraInterval.seconds(2).seconds, 2)
        XCTAssertEqual(LyraInterval.seconds(1.5).seconds, 1.5)
    }
}
