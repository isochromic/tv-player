import XCTest
@testable import OrkaCore

final class CloudMergeTests: XCTestCase {

    private func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
    private func obj(_ v: Any) -> Any { try! JSONSerialization.jsonObject(with: v as! Data) }

    func testWhichKeysSync() {
        XCTAssertTrue(CloudMerge.isSynced("favorites"))
        XCTAssertTrue(CloudMerge.isSynced("hidden_groups_ab12cd34"))
        XCTAssertTrue(CloudMerge.isSynced("vod_resume_ab12cd34"))
        XCTAssertTrue(CloudMerge.isSynced("hidden_vod_series_ab12cd34"))
        XCTAssertTrue(CloudMerge.isSynced("vod_shuffle_ab12cd34"))
        XCTAssertFalse(CloudMerge.isSynced("hidden_groups_"))
        XCTAssertFalse(CloudMerge.isSynced("active_playlist"))
        XCTAssertFalse(CloudMerge.isSynced("tmdb_trending_movies"))
        XCTAssertFalse(CloudMerge.isSynced("mac_guide_list"))
    }

    func testListsAreJoinedWithoutDuplicates() {
        let out = CloudMerge.merge(key: "favorite_teams", local: json(["NFL:6", "NBA:13"]), remote: json(["NBA:13", "MLB:1"]))
        XCTAssertEqual(obj(out) as? [String], ["NFL:6", "NBA:13", "MLB:1"])
    }

    func testChannelsMatchByPlaylistAndStream() {
        let a = ["playlistId": "p1", "streamId": "10", "name": "ESPN"]
        let b = ["playlistId": "p1", "streamId": "10", "name": "ESPN HD"]
        let c = ["playlistId": "p1", "streamId": "11", "name": "FS1"]
        let out = obj(CloudMerge.merge(key: "favorites", local: json([a]), remote: json([b, c]))) as! [[String: String]]
        XCTAssertEqual(out.map { $0["streamId"] }, ["10", "11"])
        XCTAssertEqual(out[0]["name"], "ESPN")
    }

    func testRecentsKeepTwenty() {
        let l = (0..<15).map { ["playlistId": "p", "streamId": "l\($0)"] }
        let r = (0..<15).map { ["playlistId": "p", "streamId": "r\($0)"] }
        let out = obj(CloudMerge.merge(key: "recents", local: json(l), remote: json(r))) as! [Any]
        XCTAssertEqual(out.count, 20)
    }

    func testResumeKeepsTheNewerPoint() {
        let l = ["vod.m.1": ["position": 100, "duration": 1000, "updated": 50], "vod.m.2": ["position": 5, "duration": 10, "updated": 1]]
        let r = ["vod.m.1": ["position": 300, "duration": 1000, "updated": 40], "vod.m.3": ["position": 7, "duration": 10, "updated": 1]]
        let out = obj(CloudMerge.merge(key: "vod_resume_p", local: json(l), remote: json(r))) as! [String: [String: Double]]
        XCTAssertEqual(out["vod.m.1"]?["position"], 100)
        XCTAssertEqual(Set(out.keys), ["vod.m.1", "vod.m.2", "vod.m.3"])
    }

    func testShuffleKeepsTheNewerMark() throws {
        let old = ShuffleMark(seed: "old", on: true, updated: Date(timeIntervalSince1970: 100))
        let new = ShuffleMark(seed: "new", on: true, updated: Date(timeIntervalSince1970: 200))
        let l = try JSONEncoder().encode(["show": old, "mine": old])
        let r = try JSONEncoder().encode(["show": new])
        let out = CloudMerge.merge(key: "vod_shuffle_p", local: l, remote: r) as! Data
        let marks = try JSONDecoder().decode([String: ShuffleMark].self, from: out)
        XCTAssertEqual(marks["show"], new)
        XCTAssertEqual(marks["mine"], old)
    }

    func testOtherValuesTakeICloud() {
        XCTAssertEqual(CloudMerge.merge(key: "show_scores", local: true, remote: false) as? Bool, false)
        let out = CloudMerge.merge(key: "featured_settings", local: json(["style": "compact"]), remote: json(["style": "spotlight"]))
        XCTAssertEqual((obj(out) as? [String: String])?["style"], "spotlight")
    }

    func testPlaylistsJoinAndTwinsKeepICloudsID() {
        let phone = Playlist(id: "aaaa", name: "Provider", server: "http://x.tv:80", username: "me", password: "pw")
        let free = Playlist(id: "bbbb", name: "Free-TV", server: "https://f/m.m3u", username: "", password: "", m3uURL: "https://f/m.m3u")
        let macTwin = Playlist(id: "cccc", name: "My provider", server: "http://x.tv:80/", username: "me", password: "pw")
        let macOnly = Playlist(id: "dddd", name: "Other", server: "http://y.tv", username: "u", password: "p")
        let (list, renamed) = CloudMerge.mergePlaylists(local: [macTwin, macOnly], remote: [phone, free])
        XCTAssertEqual(list.map(\.id), ["aaaa", "bbbb", "dddd"])
        XCTAssertEqual(renamed, ["cccc": "aaaa"])
    }

    func testRenamePlaylistInSavedChannels() {
        let data = json([["playlistId": "cccc", "streamId": "1"], ["playlistId": "aaaa", "streamId": "1"], ["playlistId": "zz", "streamId": "2"]])
        let out = obj(CloudMerge.renamePlaylist(inChannels: data, from: "cccc", to: "aaaa")) as! [[String: String]]
        XCTAssertEqual(out.map { $0["playlistId"]! + ":" + $0["streamId"]! }, ["aaaa:1", "zz:2"])
    }
}
