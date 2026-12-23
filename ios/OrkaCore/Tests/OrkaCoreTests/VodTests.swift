import XCTest
@testable import OrkaCore

final class VodTests: XCTestCase {

    // MARK: Streaming splitter

    private func split(_ json: String, chunk: Int) -> (elements: [String], streamer: JSONArrayStreamer) {
        var s = JSONArrayStreamer()
        var out: [String] = []
        let bytes = Array(json.utf8)
        var i = 0
        while i < bytes.count {
            let end = min(bytes.count, i + chunk)
            s.feed(bytes[i..<end]) { out.append(String(decoding: $0, as: UTF8.self)) }
            i = end
        }
        return (out, s)
    }

    func testSplitterHandlesStringsNestingAndAnyChunkSize() {
        let json = #"""
         [ {"name":"A [b], {c}","x":[1,2,{"y":"]"}]} ,
          {"name":"quote \" and \\ slash"},5,"text" ,{}]
        """#
        for chunk in [1, 2, 3, 7, 64, 10_000] {
            let (els, s) = split(json, chunk: chunk)
            XCTAssertEqual(els, [
                #"{"name":"A [b], {c}","x":[1,2,{"y":"]"}]}"#,
                #"{"name":"quote \" and \\ slash"}"#,
                "5",
                #""text""#,
                "{}",
            ], "chunk \(chunk)")
            XCTAssertTrue(s.finished)
            XCTAssertFalse(s.notAnArray)
        }
    }

    func testSplitterRejectsObjectsAndAcceptsEmptyArray() {
        XCTAssertTrue(split(#"{"user_info":{"auth":0}}"#, chunk: 5).streamer.notAnArray)
        let empty = split("[]", chunk: 1)
        XCTAssertEqual(empty.elements, [])
        XCTAssertTrue(empty.streamer.finished)
    }

    func testBatchesDecodeBackIntoItems() {
        let json = #"[{"stream_id":1,"name":"One","container_extension":"mkv"},{"stream_id":"2","name":"Two"}]"#
        let (els, _) = split(json, chunk: 4)
        let items = VodParser.parseItems(JSONArrayStreamer.array(of: els.map { Data($0.utf8) }), kind: .movies)
        XCTAssertEqual(items.map(\.itemId), ["1", "2"])
        XCTAssertFalse(items[0].playsOnApple)
        XCTAssertTrue(items[1].playsOnApple)
    }

    // MARK: Parsing

    func testParseMoviesWithSloppyFields() {
        let json = """
        [
          {"num":1,"name":"The Long Night (2024)","stream_id":501,"stream_icon":"http://img/1.jpg","rating":"7.4",
           "added":"1733900000","category_id":"10","container_extension":"MP4"},
          {"name":"Second Wind","stream_id":"502","stream_icon":"","rating":0,"year":"2025","category_id":11},
          {"name":"No id"},
          "garbage"
        ]
        """
        let items = VodParser.parseItems(Data(json.utf8), kind: .movies)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].id, "movies:501")
        XCTAssertEqual(items[0].poster, "http://img/1.jpg")
        XCTAssertEqual(items[0].rating, 7.4)
        XCTAssertEqual(items[0].year, 2024)
        XCTAssertEqual(items[0].ext, "mp4")
        XCTAssertEqual(items[0].added, Date(timeIntervalSince1970: 1_733_900_000))
        XCTAssertNil(items[1].poster)
        XCTAssertNil(items[1].rating)
        XCTAssertEqual(items[1].year, 2025)
        XCTAssertEqual(items[1].categoryId, "11")
    }

    func testParseSeriesList() {
        let json = #"[{"series_id":77,"name":"Harbor Lights","cover":"http://img/h.jpg","releaseDate":"2021-05-01","last_modified":"1733000000","category_id":"3"}]"#
        let items = VodParser.parseItems(Data(json.utf8), kind: .series)
        XCTAssertEqual(items.first?.id, "series:77")
        XCTAssertEqual(items.first?.year, 2021)
        XCTAssertEqual(items.first?.poster, "http://img/h.jpg")
        XCTAssertNil(items.first?.ext)
    }

    func testParseMovieInfo() {
        let json = """
        {"info":{"plot":"A story.","cast":"A, B","duration_secs":"6720","tmdb_id":"550","rating":"7.1","youtube_trailer":"abc",
                 "movie_image":"http://img/m.jpg","backdrop_path":["http://img/b.jpg"]},
         "movie_data":{"stream_id":501,"name":"The Long Night","container_extension":"mkv"}}
        """
        let info = VodParser.parseMovieInfo(Data(json.utf8))
        XCTAssertEqual(info?.streamId, "501")
        XCTAssertEqual(info?.duration, 6720)
        XCTAssertEqual(info?.backdrop, "http://img/b.jpg")
        XCTAssertEqual(info?.ext, "mkv")
        XCTAssertEqual(info?.tmdbId, 550)
        XCTAssertEqual(info?.people?.map(\.name), ["A", "B"])
        // Some providers send info as [] when there's nothing.
        let empty = VodParser.parseMovieInfo(Data(#"{"info":[],"movie_data":{"stream_id":"9"}}"#.utf8))
        XCTAssertEqual(empty?.streamId, "9")
        XCTAssertNil(empty?.plot)
        XCTAssertNil(empty?.people)
    }

    func testParseSeriesInfoDictionaryAndArrayEpisodes() {
        let dict = """
        {"info":{"name":"Harbor Lights","plot":"Boats."},
         "episodes":{"2":[{"id":"9002","episode_num":2,"title":"B","container_extension":"mp4"},
                          {"id":"9001","episode_num":"1","title":"A","container_extension":"mkv","info":{"duration_secs":2700}}],
                     "1":[{"id":"8001","episode_num":1,"title":"Pilot","season":1}]}}
        """
        let a = VodParser.parseSeriesInfo(Data(dict.utf8), seriesId: "77")
        XCTAssertEqual(a?.seasons, [1, 2])
        XCTAssertEqual(a?.episodes[2]?.map(\.id), ["9001", "9002"])
        XCTAssertEqual(a?.episodes[2]?.first?.duration, 2700)
        XCTAssertEqual(a?.episodes[2]?.first?.playsOnApple, false)

        let arr = #"{"info":{"name":"X"},"episodes":[[{"id":"1","season":3,"episode_num":1,"title":"One"}]]}"#
        let b = VodParser.parseSeriesInfo(Data(arr.utf8), seriesId: "5")
        XCTAssertEqual(b?.seasons, [3])
    }

    func testEpisodeAfterCrossesSeasons() throws {
        let json = """
        {"info":{"name":"Harbor Lights"},
         "episodes":{"1":[{"id":"a1","episode_num":1,"title":"A"},{"id":"a2","episode_num":2,"title":"B"}],
                     "2":[{"id":"b1","episode_num":1,"title":"C"}]}}
        """
        let info = try XCTUnwrap(VodParser.parseSeriesInfo(Data(json.utf8), seriesId: "7"))
        let s1 = try XCTUnwrap(info.episodes[1])
        XCTAssertEqual(info.episode(after: s1[0])?.id, "a2")
        XCTAssertEqual(info.episode(after: s1[1])?.id, "b1")
        XCTAssertNil(info.episode(after: try XCTUnwrap(info.episodes[2]?.first)))
    }

    func testFormatsAndAddresses() {
        XCTAssertTrue(VodFormat.playsOnApple(nil))
        XCTAssertTrue(VodFormat.playsOnApple("M4V"))
        XCTAssertFalse(VodFormat.playsOnApple("avi"))
        let p = Playlist(id: "p", name: "P", server: "http://h:8080", username: "u s", password: "p/w")
        XCTAssertEqual(XtreamClient.movieURL(p, streamId: "5", ext: "mkv")?.absoluteString, "http://h:8080/movie/u%20s/p%2Fw/5.mkv")
    }

    func testSearchWords() {
        XCTAssertEqual(VodSearch.words("Amélie (2001) - 4K!"), " amelie 2001 4k ")
        XCTAssertEqual(VodSearch.queryWords("  Long  nig "), ["long", "nig"])
    }

    // MARK: Store

    private func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("vodtest_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func movie(_ id: String, _ name: String, cat: String = "1", added: Double? = nil) -> VodItem {
        VodItem(kind: .movies, itemId: id, name: name, categoryId: cat, poster: nil, rating: nil, year: nil,
                added: added.map { Date(timeIntervalSince1970: $0) }, ext: "mp4")
    }

    func testStoreSwapsInOnlyOnCommit() throws {
        let dir = tempDir()
        let store = try VodStore(playlistId: "p1", directory: dir)
        XCTAssertNil(store.summary(.movies))

        let r1 = try store.beginReplacement(.movies)
        try r1.add([movie("1", "The Long Night", added: 100), movie("2", "Harbor Lights", cat: "2", added: 300)])
        // Not committed yet: readers still see nothing.
        XCTAssertEqual(store.recentlyAdded(.movies).count, 0)
        try r1.commit()
        XCTAssertEqual(store.summary(.movies)?.count, 2)
        XCTAssertEqual(store.recentlyAdded(.movies).map(\.itemId), ["2", "1"])
        XCTAssertEqual(store.items(.movies, category: "2").map(\.name), ["Harbor Lights"])

        // A cancelled sync keeps the old catalog.
        let r2 = try store.beginReplacement(.movies)
        try r2.add([movie("3", "Other")])
        r2.cancel()
        XCTAssertEqual(store.summary(.movies)?.count, 2)
        XCTAssertNil(store.item(.movies, id: "3"))
        XCTAssertEqual(store.item(.movies, id: "1")?.ext, "mp4")

        // Series are kept apart from movies.
        XCTAssertNil(store.summary(.series))
        VodStore.remove(playlistId: "p1", directory: dir)
    }

    func testStoreWholeWordSearchAndCategories() throws {
        let store = try VodStore(playlistId: "p2", directory: tempDir())
        let r = try store.beginReplacement(.movies)
        try r.add([movie("1", "The Long Night"), movie("2", "Nightlong"), movie("3", "Long Island Nights")])
        try r.commit()
        XCTAssertEqual(Set(store.search(.movies, "night").map(\.itemId)), ["1", "2", "3"])
        XCTAssertEqual(Set(store.search(.movies, "long nig").map(\.itemId)), ["1", "3"])
        XCTAssertEqual(store.search(.movies, "ong").count, 0)
        XCTAssertEqual(store.search(.movies, "   ").count, 0)

        try store.saveCategories(.movies, [ChannelCategory(id: "b", name: "Action"), ChannelCategory(id: "a", name: "Comedy")])
        XCTAssertEqual(store.categories(.movies).map(\.name), ["Action", "Comedy"])
        try store.replaceCategory(.movies, category: "1", items: [movie("9", "Only one")])
        XCTAssertEqual(store.items(.movies, category: "1").map(\.itemId), ["9"])
    }

    func testProgressFraction() {
        var p = VodSyncProgress(kind: .movies, step: .reading)
        XCTAssertNil(p.fraction)
        p.expectedItems = 200
        p.items = 50
        XCTAssertEqual(p.fraction, 0.25)
        p.step = .downloading
        p.totalBytes = nil
        XCTAssertNil(p.fraction)
    }
}
