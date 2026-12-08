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
        XCTAssertEqual(payload.v, 1)
        XCTAssertEqual(payload.playlists[0], .init(name: "My provider", kind: "xtream", server: "http://example.com:8080",
                                                   username: "u", password: "p", epgUrl: nil))
        XCTAssertEqual(payload.playlists[1].kind, "m3u")
        XCTAssertEqual(payload.playlists[1].server, "https://x/p.m3u8")
        XCTAssertEqual(payload.playlists[1].epgUrl, "https://x/g.xml")
        let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        XCTAssertTrue(json.contains(#""playlists""#) && json.contains(#""from":"iPhone""#))
    }
}
