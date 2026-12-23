import XCTest
@testable import OrkaCore

final class BackdropTests: XCTestCase {
    private func item(_ name: String, year: Int? = nil) -> VodItem {
        VodItem(kind: .movies, itemId: "1", name: name, categoryId: "1", poster: nil, rating: nil, year: year, added: nil, ext: "mp4")
    }

    func testSizes() {
        XCTAssertEqual(BackdropURL.sized("http://den:8096/Items/a/Images/Backdrop/0?maxWidth=1280&quality=90&tag=t", width: 2048),
                       "http://den:8096/Items/a/Images/Backdrop/0?maxWidth=2048&quality=90&tag=t")
        XCTAssertEqual(BackdropURL.sized("https://image.tmdb.org/t/p/w780/x.jpg", width: 2048), "https://image.tmdb.org/t/p/original/x.jpg")
        XCTAssertEqual(BackdropURL.sized("https://image.tmdb.org/t/p/original/x.jpg", width: 1280), "https://image.tmdb.org/t/p/w1280/x.jpg")
        XCTAssertEqual(BackdropURL.sized("http://provider/pic.jpg?maxWidth=100", width: 2048), "http://provider/pic.jpg?maxWidth=100")
        XCTAssertFalse(BackdropURL.isTMDB("http://provider/image.tmdb.org/x.jpg"))
        XCTAssertFalse(BackdropURL.isTMDB(nil))
    }

    func testPosterSizes() {
        XCTAssertEqual(BackdropURL.poster("http://den:8096/Items/a/Images/Primary?maxWidth=400&quality=90&tag=t", width: 720),
                       "http://den:8096/Items/a/Images/Primary?maxWidth=720&quality=90&tag=t")
        XCTAssertEqual(BackdropURL.poster("http://provider/pic.jpg?maxWidth=100", width: 720), "http://provider/pic.jpg?maxWidth=100")
    }

    func testPicksOnlyTheSameTitle() {
        let found = [
            TrendingTitle(title: "The Batman", originalTitle: nil, year: 2021, rating: nil, rank: 0, backdrop: "a"),
            TrendingTitle(title: "The Batman", originalTitle: nil, year: 2022, rating: nil, rank: 1, backdrop: "b"),
            TrendingTitle(title: "The Batman Returns", originalTitle: nil, year: 2022, rating: nil, rank: 2, backdrop: "c"),
        ]
        XCTAssertEqual(TMDB.pickBackdrop(item("EN - The Batman (2022)", year: 2022), from: found), "b")
        XCTAssertNil(TMDB.pickBackdrop(item("The Batman"), from: found)) // two films, no year: don't guess
        XCTAssertEqual(TMDB.pickBackdrop(item("The Batman Returns"), from: found), "c")
        XCTAssertNil(TMDB.pickBackdrop(item("The Batman", year: 1989), from: found))
    }

    func testRequestsAndTitleAnswer() {
        XCTAssertEqual(TMDB.searchRequest(.movies, title: "the batman", key: "k")?.url?.absoluteString,
                       "https://api.themoviedb.org/3/search/movie?query=the%20batman&api_key=k")
        XCTAssertEqual(TMDB.titleRequest(.series, id: 7, key: "eyJx")?.url?.path, "/3/tv/7")
        XCTAssertEqual(TMDB.titleRequest(.series, id: 7, key: "eyJx")?.value(forHTTPHeaderField: "Authorization"), "Bearer eyJx")
        XCTAssertEqual(TMDB.parseTitleBackdrop(Data(#"{"backdrop_path":"/z.jpg"}"#.utf8)), "https://image.tmdb.org/t/p/w1280/z.jpg")
        XCTAssertNil(TMDB.parseTitleBackdrop(Data(#"{"backdrop_path":null}"#.utf8)))
    }
}
