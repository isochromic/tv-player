import XCTest
@testable import OrkaCore

/// Asks TMDB itself, with the names an IPTV provider would send. Runs only when `TMDB_LIVE_KEY` is set
/// (the "iOS build and tests" workflow started by hand with "tmdb"), so a slow network never fails a normal build.
final class TMDBLiveTests: XCTestCase {
    private func liveKey() throws -> String {
        let key = ProcessInfo.processInfo.environment["TMDB_LIVE_KEY"] ?? ""
        try XCTSkipIf(key.isEmpty, "No TMDB key given")
        return key
    }

    private func item(_ kind: ContentKind, _ name: String) -> VodItem {
        VodItem(kind: kind, itemId: "1", name: name, categoryId: "1", poster: nil, rating: nil, year: nil, added: nil, ext: "mp4")
    }

    func testFindsLargePictures() async throws {
        let key = try liveKey()
        let titles: [(ContentKind, String, Int?, Int?)] = [ // kind, provider's name, TMDB number, year from the details
            (.movies, "EN - Finding Nemo (2003)", nil, nil),
            (.movies, "|US| Paddington 2 (2017) 4K", nil, nil),
            (.movies, "Toy Story", nil, 1995),
            (.movies, "Named differently", 862, nil),
            (.series, "Superstore (2015)", nil, nil),
            (.series, "EN - Friends", nil, 1994),
            (.series, "Named differently", 1668, nil),
        ]
        for (kind, name, id, year) in titles {
            let found = await TMDB.fetchBackdrop(item(kind, name), tmdbId: id, year: year, key: key)
            guard let found, let url = URL(string: BackdropURL.sized(found, width: 2048)) else {
                XCTFail("No picture for \(name)")
                continue
            }
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, name)
            print("TMDB live: \(name) → \(url.lastPathComponent), \(data.count / 1024) KB")
            XCTAssertGreaterThan(data.count, 100_000, name)
        }
    }

    func testTrendingList() async throws {
        let key = try liveKey()
        for kind in [ContentKind.movies, .series] {
            let list = try await TMDB.fetchTrending(kind, key: key)
            print("TMDB live: \(list.count) trending \(kind)")
            XCTAssertGreaterThan(list.count, 20)
        }
    }
}
