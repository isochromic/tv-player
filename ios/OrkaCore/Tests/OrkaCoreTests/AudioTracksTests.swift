import XCTest
@testable import OrkaCore

final class AudioTracksTests: XCTestCase {
    func testLanguageCodes() {
        XCTAssertEqual(AudioLanguage.code("eng"), "en")
        XCTAssertEqual(AudioLanguage.code("ENG"), "en")
        XCTAssertEqual(AudioLanguage.code("en-US"), "en")
        XCTAssertEqual(AudioLanguage.code("English"), "en")
        XCTAssertEqual(AudioLanguage.code("ger"), "de")
        XCTAssertEqual(AudioLanguage.code("deu"), "de")
        XCTAssertEqual(AudioLanguage.code("pt-BR"), "pt")
        XCTAssertNil(AudioLanguage.code("und"))
        XCTAssertNil(AudioLanguage.code(""))
        XCTAssertNil(AudioLanguage.code(nil))
        XCTAssertEqual(AudioLanguage.name("spa"), "Spanish")
    }

    func testBestPrefersLanguageThenDefaultAndSkipsCommentary() {
        let tracks = [
            AudioTrack(id: 1, language: "jpn", isDefault: true),
            AudioTrack(id: 2, language: "eng", title: "Commentary", isCommentary: true),
            AudioTrack(id: 3, language: "eng"),
            AudioTrack(id: 4, language: "spa"),
        ]
        XCTAssertEqual(AudioLanguage.best(tracks, preferred: "en")?.id, 3)
        XCTAssertEqual(AudioLanguage.best(tracks, preferred: "es")?.id, 4)
        XCTAssertNil(AudioLanguage.best(tracks, preferred: "fr"))
        XCTAssertNil(AudioLanguage.best(tracks, preferred: ""))
        // Only commentary in that language: still better than nothing.
        XCTAssertEqual(AudioLanguage.best([tracks[0], tracks[1]], preferred: "en")?.id, 2)
    }

    func testLabels() {
        XCTAssertEqual(AudioTrack(id: 0, language: "fre", codec: "ac3", channels: 6).label, "French")
        XCTAssertEqual(AudioTrack(id: 0, language: "fre", codec: "ac3", channels: 6).detail, "AC3 5.1")
        XCTAssertEqual(AudioTrack(id: 2, language: nil).label, "Track 3")
        XCTAssertEqual(AudioTrack(id: 0, language: "eng", isCommentary: true).label, "English · Commentary")
    }

    func testJellyfinTracksAndStreamAddress() {
        let streams: [[String: Any]] = [
            ["Type": "Video", "Index": 0, "Codec": "h264"],
            ["Type": "Audio", "Index": 1, "Language": "jpn", "Codec": "aac", "Channels": 2, "IsDefault": true],
            ["Type": "Audio", "Index": 2, "Language": "eng", "Codec": "eac3", "Channels": 6, "IsDefault": false],
            ["Type": "Subtitle", "Index": 3, "Language": "eng"],
        ]
        let tracks = JellyfinClient.audioTracks(streams)
        XCTAssertEqual(tracks.map(\.id), [1, 2])
        XCTAssertEqual(AudioLanguage.best(tracks, preferred: "en")?.id, 2)

        let p = Playlist(id: "j", name: "Den", server: "http://10.0.0.2:8096", username: "alex", password: "",
                         jellyfin: JellyfinLogin(userId: "u", token: "t", serverId: "s"))
        let hls = JellyfinClient.streamURL(p, itemId: "abc", container: "mkv", mode: .hls, playSessionId: "x",
                                           deviceId: "d", audioStreamIndex: 2)?.absoluteString ?? ""
        XCTAssertTrue(hls.contains("AudioStreamIndex=2"))
        let direct = JellyfinClient.streamURL(p, itemId: "abc", container: "mp4", mode: .direct, playSessionId: "x",
                                              deviceId: "d", audioStreamIndex: 2)?.absoluteString ?? ""
        XCTAssertFalse(direct.contains("AudioStreamIndex"))
    }
}
