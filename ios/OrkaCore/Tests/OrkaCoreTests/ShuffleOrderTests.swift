import XCTest
@testable import OrkaCore

final class ShuffleOrderTests: XCTestCase {
    private func episodes(_ numbers: ClosedRange<Int>) -> [Episode] {
        numbers.map { Episode(id: "ep\($0)", season: 1, number: $0, title: "E\($0)", ext: "mp4", plot: nil, duration: nil, image: nil) }
    }

    /// These exact orders are what the Android app gets too (data/ShuffleOrder.kt). If this changes, a show
    /// shuffled on one device would go on in another order on the next.
    func testSameOrderAsAndroid() {
        XCTAssertEqual(ShuffleOrder.rank("ep1", seed: "abc123def456"), 15208934639234037646)
        XCTAssertEqual(ShuffleOrder.sorted(episodes(1...10), seed: "abc123def456").map(\.number), [8, 10, 7, 6, 3, 2, 9, 1, 5, 4])
        XCTAssertEqual(ShuffleOrder.sorted(episodes(1...10), seed: "000000000001").map(\.number), [8, 6, 3, 1, 7, 4, 9, 2, 5, 10])
    }

    func testAnyStartingOrderAndNewEpisodesKeepThePlaces() {
        let before = ShuffleOrder.sorted(episodes(1...9), seed: "abc123def456").map(\.number)
        let after = ShuffleOrder.sorted(episodes(1...10).reversed() + episodes(1...3), seed: "abc123def456").map(\.number)
        XCTAssertEqual(after.filter { $0 != 10 }, before)
        XCTAssertEqual(after.count, 10)
    }

    func testMarkGoesThroughTheServerAndJSON() throws {
        let mark = ShuffleMark.fresh()
        XCTAssertEqual(ShuffleMark(encoded: mark.encoded), mark)
        XCTAssertEqual(try JSONDecoder().decode(ShuffleMark.self, from: JSONEncoder().encode(mark)), mark)
        XCTAssertEqual(ShuffleMark(encoded: "1|abc|1766500000000")?.updated, Date(timeIntervalSince1970: 1_766_500_000))
        for bad in ["", "1|abc", "2|abc|5", "1|abc|x"] { XCTAssertNil(ShuffleMark(encoded: bad)) }
    }

    func testNewerMarkWins() {
        let a = ShuffleMark(seed: "a", on: true, updated: Date(timeIntervalSince1970: 10))
        let b = ShuffleMark(seed: "b", on: false, updated: Date(timeIntervalSince1970: 20))
        XCTAssertEqual(ShuffleMark.newer(a, b), b)
        XCTAssertEqual(ShuffleMark.newer(b, a), b)
        XCTAssertEqual(ShuffleMark.newer(a, nil), a)
        XCTAssertNil(ShuffleMark.newer(nil, nil))
    }

    func testMarkFromServerPreferences() {
        XCTAssertEqual(JellyfinClient.shuffleMark(["CustomPrefs": ["kromaShuffle": "1|abc|1000", "tvhome": NSNull()]])?.seed, "abc")
        XCTAssertNil(JellyfinClient.shuffleMark(["CustomPrefs": [String: Any]()]))
        XCTAssertNil(JellyfinClient.shuffleMark([:]))
    }
}
