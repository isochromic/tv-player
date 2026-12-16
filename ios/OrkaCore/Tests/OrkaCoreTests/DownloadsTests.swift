import XCTest
@testable import OrkaCore

final class DownloadsTests: XCTestCase {

    private func playlist() -> Playlist {
        Playlist(id: "jf1", name: "Den", server: "http://10.0.0.5:8096", username: "alex", password: "",
                 jellyfin: JellyfinLogin(userId: "u1", token: "tok", serverName: "Den"))
    }

    private func query(_ url: URL?) -> [String: String] {
        let items = URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func testFileNames() {
        XCTAssertEqual(DownloadRules.fileName(itemId: "abc123", quality: .original, container: "jellyfin:mkv"), "abc123-original.mkv")
        XCTAssertEqual(DownloadRules.fileName(itemId: "abc123", quality: .original, container: "jellyfin:mov,mp4,m4a,3gp,3g2,mj2"),
                       "abc123-original.mp4")
        XCTAssertEqual(DownloadRules.fileName(itemId: "abc123", quality: .medium, container: "jellyfin:mkv"), "abc123-medium.mp4")
        XCTAssertEqual(DownloadRules.fileName(itemId: "../x", quality: .original, container: nil), "x-original.mp4")
    }

    func testOriginalAddress() {
        let url = DownloadRules.url(playlist(), itemId: "m1", container: "jellyfin:mkv", quality: .original, deviceId: "d1")
        XCTAssertEqual(url?.path, "/Videos/m1/stream.mkv")
        let q = query(url)
        XCTAssertEqual(q["static"], "true")
        XCTAssertEqual(q["api_key"], "tok")
        XCTAssertNil(q["VideoCodec"])
    }

    func testConvertedAddress() {
        let url = DownloadRules.url(playlist(), itemId: "m1", container: "jellyfin:mkv", quality: .high, deviceId: "d1")
        XCTAssertEqual(url?.path, "/Videos/m1/stream.mp4")
        let q = query(url)
        XCTAssertEqual(q["static"], "false")
        XCTAssertEqual(q["VideoCodec"], "h264")
        XCTAssertEqual(q["AudioCodec"], "aac")
        XCTAssertEqual(q["MaxHeight"], "1080")
        XCTAssertEqual(q["VideoBitRate"], "8000000")
        XCTAssertEqual(q["MaxAudioChannels"], "2")
    }

    func testEstimatesAndOffers() {
        // 2 hours at 4 Mbps + 128 kbps ≈ 3.7 GB.
        XCTAssertEqual(DownloadQuality.medium.estimatedBytes(duration: 7200), 3_715_200_000)
        XCTAssertNil(DownloadQuality.original.estimatedBytes(duration: 7200))
        XCTAssertEqual(DownloadRules.offered(originalHeight: 2160, originalBitrate: 40_000_000), DownloadQuality.allCases)
        // A 720p file at 3 Mbps: converting to "1080p" or "720p" wouldn't save anything.
        XCTAssertEqual(DownloadRules.offered(originalHeight: 720, originalBitrate: 3_000_000), [.original, .small])
    }

    func testRecord() {
        let show = VodItem(kind: .series, itemId: "s1", name: "Puffin Rock", categoryId: "", poster: nil,
                           rating: nil, year: nil, added: nil, ext: nil)
        let ep = Episode(id: "e6", season: 2, number: 6, title: "Baby Steps", ext: "jellyfin:mp4")
        let r = DownloadRecord(playlistId: "jf1", item: show, episode: ep, quality: .small, container: ep.ext,
                               bytesExpected: 200, duration: 600, wifiOnly: true)
        XCTAssertEqual(r.id, "jf1:e6")
        XCTAssertEqual(r.path, "jf1/e6-small.mp4")
        XCTAssertEqual(r.streamId, "vod.e.e6")
        XCTAssertEqual(r.displayName, "Puffin Rock · S2 E6")
        var half = r
        half.bytesWritten = 100
        XCTAssertEqual(half.fraction, 0.5)
        let data = try! JSONEncoder().encode(r)
        XCTAssertEqual(try! JSONDecoder().decode(DownloadRecord.self, from: data), r)
    }

    func testPendingUpdatesKeepNewest() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        var list: [PendingWatchUpdate] = []
        list = PendingWatchUpdate.merge(list, .init(playlistId: "jf1", itemId: "m1", position: 100, played: false, at: t))
        list = PendingWatchUpdate.merge(list, .init(playlistId: "jf1", itemId: "m2", position: 5, played: false, at: t))
        list = PendingWatchUpdate.merge(list, .init(playlistId: "jf1", itemId: "m1", position: 900, played: true, at: t + 60))
        // An older one arriving late doesn't replace the newer.
        list = PendingWatchUpdate.merge(list, .init(playlistId: "jf1", itemId: "m1", position: 50, played: false, at: t + 10))
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list.first { $0.itemId == "m1" }?.position, 900)
        XCTAssertTrue(list.first { $0.itemId == "m1" }!.played)
        let u = list[0]
        XCTAssertTrue(u.isOlder(thanServer: u.at + 1))
        XCTAssertFalse(u.isOlder(thanServer: nil))
    }

    func testMediaInfo() {
        let o: [String: Any] = [
            "RunTimeTicks": 72_000_000_000,
            "MediaSources": [[
                "Size": 18_400_000_000, "Bitrate": 20_000_000, "Container": "mkv",
                "MediaStreams": [["Type": "Audio"], ["Type": "Video", "Height": 2160]],
            ]],
        ]
        let info = JellyfinClient.mediaInfo(o)
        XCTAssertEqual(info.size, 18_400_000_000)
        XCTAssertEqual(info.bitrate, 20_000_000)
        XCTAssertEqual(info.height, 2160)
        XCTAssertEqual(info.container, "mkv")
        XCTAssertEqual(info.duration, 7200)
    }

    func testByteText() {
        XCTAssertEqual(ByteText.string(18_400_000_000), "18 GB")
        XCTAssertEqual(ByteText.string(1_200_000_000), "1.2 GB")
        XCTAssertEqual(ByteText.string(730_000_000), "730 MB")
    }

    func testSeasonPickSkipsDownloadedAndWatched() {
        let eps = [3, 1, 2, 4].map { Episode(id: "e\($0)", season: 1, number: $0, title: "E\($0)", ext: nil, duration: 1200) }
        let all = SeasonDownload.pick(eps, already: ["e2"], watched: ["e1"], unwatchedOnly: false)
        XCTAssertEqual(all.map(\.id), ["e1", "e3", "e4"])
        let fresh = SeasonDownload.pick(eps, already: ["e2"], watched: ["e1"], unwatchedOnly: true)
        XCTAssertEqual(fresh.map(\.id), ["e3", "e4"])
    }

    func testSeasonSizes() {
        let eps = [1, 2, 3].map { Episode(id: "e\($0)", season: 1, number: $0, title: "E\($0)", ext: nil, duration: $0 == 3 ? nil : 1200) }
        let small = JellyfinMediaInfo(size: 200_000_000, bitrate: 1_300_000, height: 720, container: "mkv", duration: 1200)
        let big = JellyfinMediaInfo(size: 3_000_000_000, bitrate: 20_000_000, height: 2160, container: "mkv", duration: 1200)
        let infos = ["e1": small, "e2": big]
        // Original: e3's size is unknown.
        let o = SeasonDownload.total(.original, episodes: eps, infos: infos)
        XCTAssertEqual(o.bytes, 3_200_000_000)
        XCTAssertTrue(o.unknown)
        // 720p: e1 is capped at its own file size; e2 is the estimate; e3 has no length.
        let m = SeasonDownload.total(.medium, episodes: eps, infos: infos)
        XCTAssertEqual(m.bytes, 200_000_000 + DownloadQuality.medium.estimatedBytes(duration: 1200)!)
        XCTAssertTrue(m.unknown)
        // The 4K episode decides what's offered.
        XCTAssertTrue(SeasonDownload.offered([small, big]).contains(.high))
    }
}
