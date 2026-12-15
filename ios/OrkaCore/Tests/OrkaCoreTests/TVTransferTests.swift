import XCTest
@testable import OrkaCore

final class TVTransferTests: XCTestCase {

    func testReadsTheTVsQRCode() {
        let t = TVTransfer.target(link: "kroma://import?host=192.168.0.216:47823&code=ABCDEFGHJK")
        XCTAssertEqual(t, TVTransfer.Target(host: "192.168.0.216:47823", code: "ABCDEFGHJK"))
        XCTAssertNil(TVTransfer.target(link: "https://example.com/?host=1.2.3.4:1&code=ABCDEFGHJK"))
        XCTAssertNil(TVTransfer.target(link: "kroma://import?host=1.2.3.4:1"))
    }

    func testTypedAddressAndCode() {
        let t = TVTransfer.target(address: " http://192.168.0.216:47823/ ", code: "abcde-fghjk")
        XCTAssertEqual(t, TVTransfer.Target(host: "192.168.0.216:47823", code: "ABCDEFGHJK"))
        XCTAssertNil(TVTransfer.target(address: "192.168.0.216", code: "ABCDEFGHJK"), "port needed")
        XCTAssertNil(TVTransfer.target(address: "1.2.3.4:80/../x", code: "ABCDEFGHJK"))
        XCTAssertNil(TVTransfer.target(address: "evil.com@1.2.3.4:80", code: "ABCDEFGHJK"))
        XCTAssertNil(TVTransfer.target(address: "1.2.3.4:80", code: "AB"))
    }

    func testSealAndOpen() throws {
        let plain = Data("hello TV".utf8)
        let sealed = try TVTransfer.seal(plain, code: "ABCDE-FGHJK")
        XCTAssertEqual(try TVTransfer.open(sealed, code: "abcdefghjk"), plain)
        XCTAssertThrowsError(try TVTransfer.open(sealed, code: "ABCDEFGHJM"))
    }

    /// Made with another AES-GCM library laid out the way Android reads it
    /// (12-byte nonce, then the encrypted text and tag), so both apps agree on the format.
    func testOpensTheSharedFormat() throws {
        let sealed = try XCTUnwrap(Data(base64Encoded: "AAECAwQFBgcICQoLrk3GksqVorFq8lKAPwyi5LJB6EyGbPs="))
        XCTAssertEqual(String(decoding: try TVTransfer.open(sealed, code: "ABCDEFGHJK"), as: UTF8.self), #"{"v":1}"#)
    }

    func testPayload() throws {
        let xtream = Playlist(id: "a", name: "My provider", server: "http://example.com:8080", username: "u", password: "p")
        let m3u = Playlist(id: "b", name: "Free-TV", server: "https://x/p.m3u8", username: "", password: "",
                           m3uURL: "https://x/p.m3u8", epgURL: "https://x/g.xml")
        let payload = TVTransfer.payload([xtream, m3u], from: "iPhone")
        XCTAssertEqual(payload.v, 2)
        XCTAssertEqual(payload.playlists[0], .init(name: "My provider", kind: "xtream", server: "http://example.com:8080",
                                                   username: "u", password: "p", epgUrl: nil))
        XCTAssertEqual(payload.playlists[1].kind, "m3u")
        XCTAssertEqual(payload.playlists[1].server, "https://x/p.m3u8")
        XCTAssertEqual(payload.playlists[1].epgUrl, "https://x/g.xml")
        let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        XCTAssertTrue(json.contains(#""playlists""#) && json.contains(#""from":"iPhone""#))
    }

    func testJellyfinGoesWithItsLogin() throws {
        var jf = Playlist(id: "j", name: "Den", server: "http://192.168.0.5:8096", username: "alex", password: "")
        jf.jellyfin = JellyfinLogin(userId: "u1", token: "t1", serverName: "Den", serverId: "s1")
        let item = TVTransfer.payload([jf], from: "iPhone").playlists[0]
        XCTAssertEqual(item.kind, "jellyfin")
        XCTAssertEqual(item.server, "http://192.168.0.5:8096")
        XCTAssertEqual(item.username, "alex")
        XCTAssertEqual(item.password, "")
        XCTAssertEqual(item.jellyfinUserId, "u1")
        XCTAssertEqual(item.jellyfinToken, "t1")
        XCTAssertEqual(item.jellyfinServerId, "s1")
        XCTAssertNil(item.favorites)
    }

    func testExtrasGoWithTheirPlaylist() throws {
        let a = Playlist(id: "a", name: "A", server: "http://a:80", username: "u", password: "p")
        let b = Playlist(id: "b", name: "B", server: "http://b:80", username: "u", password: "p")
        var extras = TVTransfer.Extras()
        extras.favorites = ["a": ["101", "7"]]
        extras.hiddenGroups = ["b": ["12"]]
        extras.featuredGroups = ["a": ["3"]]
        extras.teams = ["NFL:6"]
        extras.showScores = false
        extras.accent = "Sky"
        let payload = TVTransfer.payload([a, b], from: "iPhone", extras: extras)
        XCTAssertEqual(payload.playlists[0].favorites, ["101", "7"])
        XCTAssertNil(payload.playlists[0].hiddenGroups)
        XCTAssertEqual(payload.playlists[0].featuredGroups, ["3"])
        XCTAssertEqual(payload.playlists[1].hiddenGroups, ["12"])
        XCTAssertNil(payload.playlists[1].favorites)
        XCTAssertEqual(payload.teams, ["NFL:6"])
        let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        XCTAssertTrue(json.contains(#""showScores":false"#) && json.contains(#""accent":"Sky""#))

        // Nothing extra: the keys are left out, so the TV keeps its own.
        let plain = String(decoding: try JSONEncoder().encode(TVTransfer.payload([a], from: "iPhone")), as: UTF8.self)
        XCTAssertFalse(plain.contains("teams") || plain.contains("favorites") || plain.contains("showScores"))
    }

    func testResultSummary() {
        XCTAssertEqual(TVTransfer.Result().summary, "")
        XCTAssertEqual(TVTransfer.Result(added: 1).summary, "1 new playlist")
        XCTAssertEqual(TVTransfer.Result(added: 2, favorites: 12, teams: 1).summary,
                       "2 new playlists, 12 new favorites and 1 new team")
    }
}
