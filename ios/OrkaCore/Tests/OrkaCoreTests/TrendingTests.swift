import XCTest
@testable import OrkaCore

final class TrendingTests: XCTestCase {
    private func item(_ id: String, _ name: String, year: Int? = nil, rating: Double? = nil, poster: String? = "p") -> VodItem {
        VodItem(kind: .movies, itemId: id, name: name, categoryId: "1", poster: poster, rating: rating, year: year, added: nil, ext: "mp4")
    }

    func testKeyStripsTagsYearsAndQuality() {
        XCTAssertEqual(TitleMatch.key("EN - The Batman (2022) [4K]"), "the batman")
        XCTAssertEqual(TitleMatch.key("|EN| Wicked: For Good"), "wicked for good")
        XCTAssertEqual(TitleMatch.key("4K-EN - Dune Part Two 2024"), "dune part two")
        XCTAssertEqual(TitleMatch.key("Amélie"), "amelie")
        XCTAssertEqual(TitleMatch.key("1917"), "1917")
    }

    func testParseTrendingMoviesAndShows() {
        let movies = #"{"results":[{"title":"Dune: Part Two","original_title":"Dune: Part Two","release_date":"2024-02-27","vote_average":8.1,"backdrop_path":"/abc.jpg"},{"title":""}]}"#
        let m = TMDB.parseTrending(Data(movies.utf8), kind: .movies)
        XCTAssertEqual(m.count, 1)
        XCTAssertEqual(m[0].year, 2024)
        XCTAssertNil(m[0].originalTitle)
        XCTAssertEqual(m[0].rating ?? 0, 8.1, accuracy: 0.001)
        XCTAssertEqual(m[0].backdrop, "https://image.tmdb.org/t/p/w1280/abc.jpg")
        let tv = #"{"results":[{"name":"Shōgun","original_name":"SHOGUN","first_air_date":"2024-02-27","vote_average":8.6}]}"#
        let t = TMDB.parseTrending(Data(tv.utf8), kind: .series, startRank: 20)
        XCTAssertEqual(t[0].title, "Shōgun")
        XCTAssertEqual(t[0].originalTitle, "SHOGUN")
        XCTAssertEqual(t[0].rank, 20)
        XCTAssertNil(t[0].backdrop)
    }

    func testMatchingNeedsSameTitleAndCloseYear() {
        let t = TrendingTitle(title: "The Batman", originalTitle: nil, year: 2022, rating: 7.7, rank: 0)
        XCTAssertTrue(TitleMatch.matches(item("1", "EN - The Batman (2022)"), t))
        XCTAssertTrue(TitleMatch.matches(item("2", "The Batman", year: 2021), t))
        XCTAssertFalse(TitleMatch.matches(item("3", "The Batman", year: 1989), t))
        XCTAssertFalse(TitleMatch.matches(item("4", "The Batman Returns"), t))
    }

    func testTrendingPicksLibraryTitlesBestRatedFirst() {
        let titles = [
            TrendingTitle(title: "Alpha", originalTitle: nil, year: nil, rating: 6.0, rank: 0),
            TrendingTitle(title: "Beta", originalTitle: nil, year: nil, rating: 8.0, rank: 1),
            TrendingTitle(title: "Gamma", originalTitle: nil, year: nil, rating: 9.0, rank: 2),
        ]
        let library = [item("a", "EN - Alpha"), item("b", "Beta 4K"), item("b2", "Beta", poster: nil)]
        let picked = FeaturedPicker.trending(titles) { q in library.filter { TitleMatch.key($0.name).hasPrefix(q) } }
        XCTAssertEqual(picked.map(\.itemId), ["b", "a"])
    }

    func testWeeklyShuffleIsStableWithinAWeek() {
        let items = (0..<20).map { item("\($0)", "T\($0)") }
        let monday = Date(timeIntervalSince1970: 1_765_756_800) // 2025-12-15, a Monday (UTC)
        let a = FeaturedPicker.weeklyShuffle(items, now: monday)
        let b = FeaturedPicker.weeklyShuffle(items, now: monday.addingTimeInterval(3 * 86400))
        let c = FeaturedPicker.weeklyShuffle(items, now: monday.addingTimeInterval(8 * 86400))
        XCTAssertEqual(a.map(\.itemId), b.map(\.itemId))
        XCTAssertNotEqual(a.map(\.itemId), c.map(\.itemId))
        XCTAssertEqual(Set(a.map(\.itemId)), Set(items.map(\.itemId)))
    }
}
