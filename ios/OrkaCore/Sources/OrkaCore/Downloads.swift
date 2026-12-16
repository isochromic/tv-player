import Foundation

// Offline downloads from a Jellyfin server (iPhone and Mac first; Android tablets later).
// Everything here is plain rules with no app state, so the Kotlin port can copy it line by line:
// the quality presets, the server address for each, file names, the saved record, and the queue of
// watch updates made while offline.

/// What the user picks in the Download sheet.
public enum DownloadQuality: String, Codable, CaseIterable, Sendable {
    /// The file exactly as it is on the server (MKV plays with AetherEngine).
    case original
    /// The server converts it: H.264 + AAC stereo in MP4, at most this size and bitrate.
    case high, medium, small

    public var title: String {
        switch self {
        case .original: return "Original"
        case .high: return "High · 1080p"
        case .medium: return "Medium · 720p"
        case .small: return "Small · 480p"
        }
    }

    public var shortTitle: String {
        switch self {
        case .original: return "Original"
        case .high: return "1080p"
        case .medium: return "720p"
        case .small: return "480p"
        }
    }

    public var maxWidth: Int? {
        switch self {
        case .original: return nil
        case .high: return 1920
        case .medium: return 1280
        case .small: return 854
        }
    }

    public var maxHeight: Int? {
        switch self {
        case .original: return nil
        case .high: return 1080
        case .medium: return 720
        case .small: return 480
        }
    }

    /// Video bits per second (nil = original).
    public var videoBitrate: Int? {
        switch self {
        case .original: return nil
        case .high: return 8_000_000
        case .medium: return 4_000_000
        case .small: return 1_500_000
        }
    }

    public var audioBitrate: Int { self == .high ? 192_000 : 128_000 }

    /// About how big the file will be. The original's real size comes from the server instead.
    public func estimatedBytes(duration: Double) -> Int64? {
        guard let v = videoBitrate, duration > 0 else { return nil }
        return Int64(Double(v + audioBitrate) * duration / 8)
    }
}

public enum DownloadState: String, Codable, Sendable {
    case queued, downloading, paused, failed, done
}

/// One downloaded (or downloading) movie or episode. Saved as JSON in the downloads folder.
public struct DownloadRecord: Codable, Hashable, Identifiable, Sendable {
    /// "<playlistId>:<itemId>".
    public var id: String { DownloadRules.recordId(playlistId: playlistId, itemId: itemId) }
    public var playlistId: String
    /// The Jellyfin id of the movie or episode (what the file is).
    public var itemId: String
    /// The movie, or the show an episode belongs to.
    public var item: VodItem
    public var episode: Episode?
    public var quality: DownloadQuality
    /// Inside the downloads folder: "<playlistId>/<file>".
    public var path: String
    public var state: DownloadState
    public var bytesWritten: Int64
    /// The server's size (original) or an estimate (converted; the server can't know it ahead).
    public var bytesExpected: Int64?
    /// Seconds.
    public var duration: Double?
    public var wifiOnly: Bool
    public var added: Date
    public var finished: Date?
    public var error: String?

    public init(playlistId: String, item: VodItem, episode: Episode?, quality: DownloadQuality, container: String?,
                bytesExpected: Int64?, duration: Double?, wifiOnly: Bool, added: Date = Date()) {
        self.playlistId = playlistId
        self.itemId = episode?.id ?? item.itemId
        self.item = item
        self.episode = episode
        self.quality = quality
        self.path = playlistId + "/" + DownloadRules.fileName(itemId: episode?.id ?? item.itemId, quality: quality,
                                                              container: container)
        self.state = .queued
        self.bytesWritten = 0
        self.bytesExpected = bytesExpected
        self.duration = duration
        self.wifiOnly = wifiOnly
        self.added = added
    }

    /// 0...1 when the size is known.
    public var fraction: Double? {
        guard let e = bytesExpected, e > 0 else { return nil }
        return min(1, Double(bytesWritten) / Double(e))
    }

    /// The player's stream id for this file (same as when streaming, so resume points are shared).
    public var streamId: String {
        if let episode { return "vod.e.\(episode.id)" }
        return "vod.m.\(item.itemId)"
    }

    /// "Puffin Rock · S2 E6" or the movie's name.
    public var displayName: String {
        guard let e = episode else { return item.name }
        return "\(item.name) · S\(e.season) E\(e.number)"
    }
}

public enum DownloadRules {
    public static func recordId(playlistId: String, itemId: String) -> String { "\(playlistId):\(itemId)" }

    /// The file's extension: the original keeps its own (mkv, mp4…), converted copies are MP4.
    public static func fileExtension(quality: DownloadQuality, container: String?) -> String {
        guard quality == .original else { return "mp4" }
        let raw = JellyfinClient.untag(container)?.lowercased() ?? ""
        let first = raw.split(separator: ",").first.map(String.init) ?? ""
        // Jellyfin names MP4 files "mov,mp4,m4a,3gp,3g2,mj2".
        if first == "mov" && raw.contains("mp4") { return "mp4" }
        let clean = first.filter { $0.isLetter || $0.isNumber }
        return clean.isEmpty ? "mp4" : clean
    }

    /// "<itemId>-<quality>.<ext>": the id keeps it unique; the quality and type show what it is.
    public static func fileName(itemId: String, quality: DownloadQuality, container: String?) -> String {
        let safeId = itemId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return "\(safeId.isEmpty ? "item" : safeId)-\(quality.rawValue).\(fileExtension(quality: quality, container: container))"
    }

    /// Where to download from. Original = the file as is (`static=true`); the rest = the server converts
    /// it while sending (progressive MP4, H.264 + AAC stereo), so its size isn't known ahead.
    public static func url(_ p: Playlist, itemId: String, container: String?, quality: DownloadQuality,
                           deviceId: String) -> URL? {
        guard let login = p.jellyfin else { return nil }
        var q: [String: String] = [
            "MediaSourceId": itemId, "api_key": login.token, "DeviceId": deviceId,
        ]
        let path: String
        if quality == .original {
            q["static"] = "true"
            path = "/Videos/\(itemId)/stream.\(fileExtension(quality: .original, container: container))"
        } else {
            q["static"] = "false"
            q["Container"] = "mp4"
            q["VideoCodec"] = "h264"
            q["AudioCodec"] = "aac"
            q["MaxAudioChannels"] = "2"
            q["AudioBitRate"] = String(quality.audioBitrate)
            if let v = quality.videoBitrate { q["VideoBitRate"] = String(v) }
            if let w = quality.maxWidth { q["MaxWidth"] = String(w) }
            if let h = quality.maxHeight { q["MaxHeight"] = String(h) }
            path = "/Videos/\(itemId)/stream.mp4"
        }
        guard var comps = URLComponents(string: p.server + path) else { return nil }
        comps.queryItems = q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return comps.url
    }

    /// Converted copies are only offered when they're smaller than the original (a 720p file can't
    /// be made better by converting it to "1080p").
    public static func offered(originalHeight: Int?, originalBitrate: Int?) -> [DownloadQuality] {
        DownloadQuality.allCases.filter { q in
            guard let h = q.maxHeight else { return true }
            if let oh = originalHeight, oh > 0, oh < h, q != .small { return false }
            if let ob = originalBitrate, ob > 0, let v = q.videoBitrate, ob <= v, q != .small { return false }
            return true
        }
    }
}

/// "Download season": every episode of a season at one quality (Alex, Dec 2026). Same rules as Android's
/// `SeasonDownload` in data/Downloads.kt.
public enum SeasonDownload {
    /// The episodes still to download, in order: ones already downloaded or downloading are left out, and
    /// with `unwatchedOnly` so are watched ones.
    public static func pick(_ episodes: [Episode], already: Set<String>, watched: Set<String>, unwatchedOnly: Bool) -> [Episode] {
        var seen = Set<String>()
        return episodes
            .filter { seen.insert($0.id).inserted }
            .filter { !already.contains($0.id) && !(unwatchedOnly && watched.contains($0.id)) }
            .sorted { $0.number < $1.number }
    }

    /// The qualities to offer: judged by the season's best file, so a mixed season still gets 1080p.
    public static func offered(_ infos: [JellyfinMediaInfo?]) -> [DownloadQuality] {
        DownloadRules.offered(originalHeight: infos.compactMap { $0?.height }.max(),
                              originalBitrate: infos.compactMap { $0?.bitrate }.max())
    }

    /// One episode's size: the real size for the original; a converted copy is never bigger than the file.
    public static func bytes(_ quality: DownloadQuality, info: JellyfinMediaInfo?, duration: Int?) -> Int64? {
        if quality == .original { return info?.size }
        guard let d = info?.duration ?? duration.map(Double.init), let est = quality.estimatedBytes(duration: d) else { return nil }
        if let o = info?.size, o > 0 { return min(est, o) }
        return est
    }

    /// All of them together, and whether some sizes were unknown (then it's "at least").
    public static func total(_ quality: DownloadQuality, episodes: [Episode], infos: [String: JellyfinMediaInfo]) -> (bytes: Int64, unknown: Bool) {
        var sum: Int64 = 0
        var unknown = false
        for e in episodes {
            if let b = bytes(quality, info: infos[e.id], duration: e.duration) { sum += b } else { unknown = true }
        }
        return (sum, unknown)
    }
}

/// A watch update (where a downloaded title was left, or that it was finished) that couldn't reach the
/// server; sent the next time the server answers. One per title: the newest wins.
public struct PendingWatchUpdate: Codable, Hashable, Sendable {
    public var playlistId: String
    public var itemId: String
    /// Seconds.
    public var position: Double
    public var played: Bool
    public var at: Date

    public init(playlistId: String, itemId: String, position: Double, played: Bool, at: Date = Date()) {
        self.playlistId = playlistId
        self.itemId = itemId
        self.position = position
        self.played = played
        self.at = at
    }

    /// Adds one update to the queue, replacing an older one for the same title.
    public static func merge(_ list: [PendingWatchUpdate], _ new: PendingWatchUpdate) -> [PendingWatchUpdate] {
        var out = list.filter { !($0.playlistId == new.playlistId && $0.itemId == new.itemId) }
        if let old = list.first(where: { $0.playlistId == new.playlistId && $0.itemId == new.itemId }), old.at > new.at {
            out.append(old)
        } else {
            out.append(new)
        }
        return out.sorted { $0.at < $1.at }
    }

    /// Whether the server's state is newer than this update (watched later on another device): then
    /// the update is dropped instead of sent.
    public func isOlder(thanServer lastPlayed: Date?) -> Bool {
        guard let lastPlayed else { return false }
        return lastPlayed > at
    }
}

/// Sizes for the Downloads screen ("18.4 GB", "730 MB").
public enum ByteText {
    public static func string(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_000_000_000
        if gb >= 1 { return String(format: gb >= 10 ? "%.0f GB" : "%.1f GB", gb) }
        let mb = Double(bytes) / 1_000_000
        return mb >= 10 ? "\(Int(mb)) MB" : String(format: "%.1f MB", max(0, mb))
    }
}
