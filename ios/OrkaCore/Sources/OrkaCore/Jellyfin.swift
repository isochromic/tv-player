import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Jellyfin servers. A server is added like a playlist (Playlist.jellyfin is set) and fills Movies and
// Shows from the server itself: there is no catalog download and no combined view across sources.

/// What Kroma keeps after signing in. No password: the access token stands in for it.
public struct JellyfinLogin: Codable, Hashable, Sendable {
    public var userId: String
    public var token: String
    public var serverName: String?
    public var serverId: String?

    public init(userId: String, token: String, serverName: String? = nil, serverId: String? = nil) {
        self.userId = userId
        self.token = token
        self.serverName = serverName
        self.serverId = serverId
    }
}

/// How this app introduces itself to the server (shown in Jellyfin's Dashboard > Devices).
public struct JellyfinDevice: Sendable {
    public var client: String
    public var name: String
    /// Stable per device; the server ties sessions to it.
    public var id: String
    public var version: String

    public init(client: String = "Kroma", name: String, id: String, version: String) {
        self.client = client
        self.name = name
        self.id = id
        self.version = version
    }
}

public enum JellyfinError: LocalizedError, Equatable {
    case notJellyfin
    case wrongLogin
    case signedOut
    case notFound

    public var errorDescription: String? {
        switch self {
        case .notJellyfin: return "That address didn't answer like a Jellyfin server."
        case .wrongLogin: return "The username or password is wrong."
        case .signedOut: return "The server signed Kroma out. Edit the server in Settings and sign in again."
        case .notFound: return "The server doesn't have that anymore."
        }
    }
}

/// Watch state the server keeps per title for the signed-in user.
public struct JellyfinUserData: Hashable, Sendable {
    public var position: Double
    public var played: Bool
    public var favorite: Bool
    public var lastPlayed: Date?
    /// Shows: episodes not watched yet.
    public var unplayedCount: Int? = nil
    /// 0...100 (movies: how far in; shows: share of episodes watched).
    public var playedPercentage: Double? = nil
}

/// One entry from the server, mapped onto Kroma's VOD types.
public struct JellyfinEntry: Sendable {
    /// The movie or the show (for an episode: its show).
    public var item: VodItem
    /// Set when the entry is an episode.
    public var episode: Episode?
    public var userData: JellyfinUserData?
    /// Seconds.
    public var duration: Double?
}

/// A server's name and version, from /System/Info/Public (no sign-in needed).
/// A part of a movie or episode that can be skipped (seconds).
public struct MediaSegment: Sendable, Equatable, Hashable {
    public enum Kind: String, Sendable {
        case intro, recap, outro, preview, commercial

        init?(server: String?) {
            switch server?.lowercased() {
            case "intro": self = .intro
            case "recap": self = .recap
            case "outro": self = .outro
            case "preview": self = .preview
            case "commercial": self = .commercial
            default: return nil
            }
        }

        /// The button's words.
        public var skipTitle: String {
            switch self {
            case .intro: return "Skip intro"
            case .recap: return "Skip recap"
            case .outro: return "Skip credits"
            case .preview: return "Skip preview"
            case .commercial: return "Skip ad"
            }
        }
    }

    public var kind: Kind
    public var start: Double
    public var end: Double

    public init(kind: Kind, start: Double, end: Double) {
        self.kind = kind
        self.start = start
        self.end = end
    }

    /// The segment the player is in, if it's worth a Skip button (not in its last 2 seconds).
    public static func current(_ list: [MediaSegment], at position: Double) -> MediaSegment? {
        list.first { position >= $0.start - 0.5 && position < $0.end - 2 }
    }
}

/// The file behind a movie or episode.
public struct JellyfinMediaInfo: Sendable, Equatable {
    public var size: Int64?
    /// Bits per second (video + audio).
    public var bitrate: Int?
    public var height: Int?
    public var container: String?
    /// Seconds.
    public var duration: Double?
    /// Where the file sits on the server ("/media/TV/Show/Season 1/Show S01E01.mkv"), for the player's info panel.
    public var path: String? = nil
    public var width: Int? = nil
    public var videoCodec: String? = nil
    /// The default (or first) audio track: codec, channels and language, e.g. "AAC 2.0 · eng".
    public var audio: String? = nil
    /// Every audio track in the file (ids = the server's stream index, for `AudioStreamIndex`).
    public var audioTracks: [AudioTrack] = []
    /// Every subtitle track, inside the file or next to it (ids = the server's stream index, `SubtitleStreamIndex`).
    public var subtitleTracks: [SubtitleTrack] = []

    /// The last part of `path`.
    public var fileName: String? {
        guard let path, !path.isEmpty else { return nil }
        return path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
    }
}

public struct JellyfinServerInfo: Sendable {
    public var address: String
    public var name: String
    public var id: String?
    public var version: String?
}

public struct JellyfinClient: Sendable {
    public let session: URLSession
    public let device: JellyfinDevice

    public init(session: URLSession = XtreamClient.makeSession(), device: JellyfinDevice) {
        self.session = session
        self.device = device
    }

    /// Jellyfin's run time unit: 10,000,000 ticks a second.
    public static let ticksPerSecond = 10_000_000.0

    // MARK: Addresses

    /// Addresses to try for what the user typed, best first. "192.168.0.5" → http on 8096 and plain;
    /// "media.example.com" → https first. Strips "/web/..." pasted from the browser.
    public static func candidateAddresses(_ raw: String) -> [String] {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: "#") { s = String(s[..<r.lowerBound]) }
        if let r = s.range(of: "/web/", options: .caseInsensitive) { s = String(s[..<r.lowerBound]) }
        if s.lowercased().hasSuffix("/web") { s.removeLast(4) }
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty else { return [] }
        let lower = s.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return [s] }
        let host = s.split(separator: "/").first.map(String.init) ?? s
        let hasPort = host.contains(":")
        let local = isLocalHost(host.split(separator: ":").first.map(String.init) ?? host)
        var out: [String] = []
        if local {
            if !hasPort { out.append("http://\(s):8096") }
            out.append("http://\(s)")
            out.append("https://\(s)")
        } else {
            out.append("https://\(s)")
            out.append("http://\(s)")
            if !hasPort { out.append("http://\(s):8096") }
        }
        return out
    }

    static func isLocalHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h.hasSuffix(".local") || h.hasSuffix(".lan") || h.hasSuffix(".home") { return true }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return !h.contains(".") }
        return parts[0] == 10 || parts[0] == 127 || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 100 && (64...127).contains(parts[1]))
    }

    public func authorization(token: String?) -> String {
        func clean(_ s: String) -> String { s.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: ",", with: " ") }
        var h = "MediaBrowser Client=\"\(clean(device.client))\", Device=\"\(clean(device.name))\", DeviceId=\"\(clean(device.id))\", Version=\"\(clean(device.version))\""
        if let token { h += ", Token=\"\(clean(token))\"" }
        return h
    }

    // MARK: Requests

    private func url(_ server: String, _ path: String, _ query: [String: String] = [:]) throws -> URL {
        guard var comps = URLComponents(string: server + path) else { throw OrkaError.badAddress }
        if !query.isEmpty {
            comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = comps.url else { throw OrkaError.badAddress }
        return url
    }

    private func send(_ server: String, _ path: String, query: [String: String] = [:], method: String = "GET",
                      body: Data? = nil, token: String?, timeout: TimeInterval = 30) async throws -> Data {
        var req = URLRequest(url: try url(server, path, query), timeoutInterval: timeout)
        req.httpMethod = method
        let auth = authorization(token: token)
        req.setValue(auth, forHTTPHeaderField: "Authorization")
        // Servers older than 10.8 only read this one.
        req.setValue(auth, forHTTPHeaderField: "X-Emby-Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            switch http.statusCode {
            case 401: throw token == nil ? JellyfinError.wrongLogin : JellyfinError.signedOut
            case 404: throw JellyfinError.notFound
            default: throw OrkaError.http(http.statusCode)
            }
        }
        return data
    }

    /// Signed-in request. `paths` = the current route first, then the older one (servers before 10.9).
    func get(_ p: Playlist, _ paths: [String], query: [String: String] = [:]) async throws -> Data {
        guard let login = p.jellyfin else { throw JellyfinError.signedOut }
        var lastError: Error = JellyfinError.notFound
        for path in paths {
            do {
                return try await send(p.server, path, query: query, token: login.token)
            } catch JellyfinError.notFound {
                lastError = JellyfinError.notFound
                continue
            }
        }
        throw lastError
    }

    private func post(_ p: Playlist, _ paths: [String], query: [String: String] = [:], method: String = "POST",
                      json: [String: Any]? = nil) async throws {
        guard let login = p.jellyfin else { throw JellyfinError.signedOut }
        let body = try json.map { try JSONSerialization.data(withJSONObject: $0) }
        for (i, path) in paths.enumerated() {
            do {
                _ = try await send(p.server, path, query: query, method: method, body: body, token: login.token, timeout: 15)
                return
            } catch JellyfinError.notFound where i < paths.count - 1 {
                continue
            }
        }
    }

    // MARK: Signing in

    /// Finds the server behind what the user typed. Throws `notJellyfin` when nothing answers like one.
    public func findServer(_ typed: String) async throws -> JellyfinServerInfo {
        let candidates = Self.candidateAddresses(typed)
        guard !candidates.isEmpty else { throw OrkaError.badAddress }
        var firstError: Error?
        for address in candidates {
            do {
                let data = try await send(address, "/System/Info/Public", token: nil, timeout: 8)
                if let info = Self.parseServerInfo(data, address: address) { return info }
                firstError = firstError ?? JellyfinError.notJellyfin
            } catch {
                firstError = firstError ?? error
            }
        }
        if let e = firstError as? URLError { throw e }
        throw JellyfinError.notJellyfin
    }

    static func parseServerInfo(_ data: Data, address: String) -> JellyfinServerInfo? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              o["Id"] != nil || o["ServerName"] != nil || o["Version"] != nil else { return nil }
        return JellyfinServerInfo(address: address, name: o.str("ServerName") ?? "Jellyfin",
                                  id: o.str("Id"), version: o.str("Version"))
    }

    /// Username and password sign-in. Returns the login to keep (token, user id).
    public func signIn(server: JellyfinServerInfo, username: String, password: String) async throws -> JellyfinLogin {
        let body = try JSONSerialization.data(withJSONObject: ["Username": username, "Pw": password])
        let data = try await send(server.address, "/Users/AuthenticateByName", method: "POST", body: body, token: nil)
        guard let login = Self.parseAuth(data, server: server) else { throw JellyfinError.notJellyfin }
        return login
    }

    static func parseAuth(_ data: Data, server: JellyfinServerInfo?) -> JellyfinLogin? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = o.str("AccessToken"),
              let user = o["User"] as? [String: Any], let userId = user.str("Id") else { return nil }
        return JellyfinLogin(userId: userId, token: token, serverName: server?.name,
                             serverId: o.str("ServerId") ?? server?.id)
    }

    /// Tells the server this device signed out (the token stops working). Best effort.
    public func signOut(_ p: Playlist) async {
        try? await post(p, ["/Sessions/Logout"])
    }

    // MARK: Browsing

    static func itemType(_ kind: ContentKind) -> String { kind == .series ? "Series" : "Movie" }

    static let listFields = "DateCreated,PremiereDate,ProductionYear,Genres"

    func itemsQuery(_ p: Playlist, _ extra: [String: String]) -> [String: String] {
        var q = ["userId": p.jellyfin?.userId ?? "", "Recursive": "true", "Fields": Self.listFields,
                 "EnableImageTypes": "Primary,Backdrop,Thumb,Logo", "ImageTypeLimit": "1"]
        q.merge(extra) { $1 }
        return q
    }

    func items(_ p: Playlist, _ extra: [String: String]) async throws -> [JellyfinEntry] {
        let uid = p.jellyfin?.userId ?? ""
        let data = try await get(p, ["/Items", "/Users/\(uid)/Items"], query: itemsQuery(p, extra))
        return Self.parseEntries(data, server: p.server)
    }

    /// The genres that have movies (or shows): Kroma's categories for a Jellyfin server.
    public func genres(_ p: Playlist, kind: ContentKind) async throws -> [ChannelCategory] {
        let data = try await get(p, ["/Genres"], query: [
            "userId": p.jellyfin?.userId ?? "", "IncludeItemTypes": Self.itemType(kind),
            "Recursive": "true", "SortBy": "SortName",
        ])
        return Self.parseList(data).compactMap { o in
            guard let id = o.str("Id"), let name = o.str("Name") else { return nil }
            return ChannelCategory(id: id, name: name)
        }
    }

    /// One genre's titles, A to Z. `genreId` nil = everything.
    public func titles(_ p: Playlist, kind: ContentKind, genreId: String?, limit: Int = 300) async throws -> [VodItem] {
        var q = ["IncludeItemTypes": Self.itemType(kind), "SortBy": "SortName", "SortOrder": "Ascending", "Limit": String(limit)]
        if let genreId { q["GenreIds"] = genreId }
        return try await items(p, q).map(\.item)
    }

    public func recentlyAdded(_ p: Playlist, kind: ContentKind, limit: Int = 30) async throws -> [VodItem] {
        try await items(p, [
            "IncludeItemTypes": Self.itemType(kind),
            "SortBy": kind == .series ? "DateLastContentAdded,DateCreated" : "DateCreated",
            "SortOrder": "Descending", "Limit": String(limit),
        ]).map(\.item)
    }

    public func favorites(_ p: Playlist, kind: ContentKind, limit: Int = 60) async throws -> [VodItem] {
        try await items(p, [
            "IncludeItemTypes": Self.itemType(kind), "Filters": "IsFavorite",
            "SortBy": "SortName", "Limit": String(limit),
        ]).map(\.item)
    }

    /// Episodes marked as favorites (each with its show), newest favorites' shows grouped by name.
    public func favoriteEpisodes(_ p: Playlist, limit: Int = 100) async throws -> [JellyfinEntry] {
        try await items(p, [
            "IncludeItemTypes": "Episode", "Filters": "IsFavorite",
            "SortBy": "SeriesSortName,ParentIndexNumber,IndexNumber", "Limit": String(limit),
            "Fields": Self.listFields,
        ])
    }

    /// Top rated titles (the Featured slider's fallback).
    public func topRated(_ p: Playlist, kind: ContentKind, limit: Int = 40) async throws -> [VodItem] {
        try await items(p, [
            "IncludeItemTypes": Self.itemType(kind), "SortBy": "CommunityRating,SortName",
            "SortOrder": "Descending", "Limit": String(limit),
        ]).map(\.item)
    }

    public func search(_ p: Playlist, kind: ContentKind, query: String, limit: Int = 60) async throws -> [VodItem] {
        try await items(p, [
            "IncludeItemTypes": Self.itemType(kind), "searchTerm": query, "Limit": String(limit),
        ]).map(\.item)
    }

    /// One page of the grid view: every movie (or show) that passes the filters, in the chosen order.
    /// `downloadedIds` limits it to those titles when "Downloaded" is on (empty = nothing to show).
    public func libraryPage(_ p: Playlist, kind: ContentKind, query: JellyfinLibraryQuery, downloadedIds: [String],
                            start: Int, limit: Int) async throws -> (entries: [JellyfinEntry], total: Int) {
        if query.downloaded && downloadedIds.isEmpty { return ([], 0) }
        var q = query.parameters(kind: kind, downloadedIds: downloadedIds)
        q["StartIndex"] = String(start)
        q["Limit"] = String(limit)
        q["EnableTotalRecordCount"] = "true"
        q["EnableUserData"] = "true"
        let uid = p.jellyfin?.userId ?? ""
        let data = try await get(p, ["/Items", "/Users/\(uid)/Items"], query: itemsQuery(p, q))
        let entries = Self.parseEntries(data, server: p.server)
        return (entries, Self.parseTotal(data) ?? (start + entries.count))
    }

    /// The genres, years and tags that movies (or shows) on this server have, for the grid's filters.
    public func filterOptions(_ p: Playlist, kind: ContentKind) async throws -> JellyfinFilterOptions {
        let data = try await get(p, ["/Items/Filters"], query: [
            "userId": p.jellyfin?.userId ?? "", "IncludeItemTypes": Self.itemType(kind), "Recursive": "true",
        ])
        return Self.parseFilters(data)
    }

    /// Movies and episodes started but not finished, latest first (the server's Continue watching).
    public func resumeEntries(_ p: Playlist, limit: Int = 40) async throws -> [JellyfinEntry] {
        try await items(p, [
            "IncludeItemTypes": "Movie,Episode", "Filters": "IsResumable", "MediaTypes": "Video",
            "SortBy": "DatePlayed", "SortOrder": "Descending", "Limit": String(limit),
            "Fields": Self.listFields + ",Overview",
        ])
    }

    /// The next episode to watch of each show in progress.
    public func nextUp(_ p: Playlist, limit: Int = 20) async throws -> [JellyfinEntry] {
        let data = try await get(p, ["/Shows/NextUp"], query: [
            "userId": p.jellyfin?.userId ?? "", "Limit": String(limit), "Fields": Self.listFields + ",Overview",
            "EnableImageTypes": "Primary,Backdrop,Thumb,Logo", "ImageTypeLimit": "1",
        ])
        return Self.parseEntries(data, server: p.server)
    }

    private func fetchItem(_ p: Playlist, id: String) async throws -> [String: Any] {
        let uid = p.jellyfin?.userId ?? ""
        let data = try await get(p, ["/Items/\(id)", "/Users/\(uid)/Items/\(id)"], query: ["userId": uid])
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw JellyfinError.notFound }
        return o
    }

    public func movieInfo(_ p: Playlist, item: VodItem) async throws -> (MovieInfo, JellyfinUserData?) {
        let o = try await fetchItem(p, id: item.itemId)
        return Self.movieInfo(o, server: p.server, fallback: item)
    }

    /// A show's page: details plus every episode (one request), and the watch state of each episode. `onDetails` gets
    /// the show's own details as soon as they arrive: the episode list of a long show takes much longer.
    public func seriesInfo(_ p: Playlist, item: VodItem,
                           onDetails: (@MainActor @Sendable (SeriesInfo) -> Void)? = nil) async throws -> (SeriesInfo, [String: JellyfinUserData]) {
        async let episodes = get(p, ["/Shows/\(item.itemId)/Episodes"], query: [
            "userId": p.jellyfin?.userId ?? "", "Fields": "Overview,MediaSources", // the sources carry their streams
            "EnableImageTypes": "Primary,Thumb", "ImageTypeLimit": "1",
        ])
        // Season posters are optional: an older server or a failure just shows the show's poster.
        async let seasons = try? get(p, ["/Shows/\(item.itemId)/Seasons"], query: [
            "userId": p.jellyfin?.userId ?? "", "EnableImageTypes": "Primary", "ImageTypeLimit": "1",
        ])
        let o = try await fetchItem(p, id: item.itemId)
        if let onDetails { await onDetails(Self.seriesInfo(o, episodes: [], server: p.server, fallback: item).0) }
        let eps = Self.parseEntries(try await episodes, server: p.server)
        let seasonList = (await seasons).map { Self.parseList($0) } ?? []
        return Self.seriesInfo(o, episodes: eps, server: p.server, fallback: item, seasons: seasonList)
    }

    /// "More like this" under a show or movie.
    public func similar(_ p: Playlist, item: VodItem, limit: Int = 16) async throws -> [VodItem] {
        let data = try await get(p, ["/Items/\(item.itemId)/Similar"], query: [
            "userId": p.jellyfin?.userId ?? "", "Limit": String(limit), "Fields": Self.listFields,
            "EnableImageTypes": "Primary,Backdrop,Logo", "ImageTypeLimit": "1",
        ])
        return Self.parseEntries(data, server: p.server).filter { $0.episode == nil && $0.item.kind == item.kind }.map(\.item)
    }

    // MARK: Watch state

    public func setPlayed(_ p: Playlist, itemId: String, played: Bool) async throws {
        let uid = p.jellyfin?.userId ?? ""
        try await post(p, ["/UserPlayedItems/\(itemId)", "/Users/\(uid)/PlayedItems/\(itemId)"],
                       query: ["userId": uid], method: played ? "POST" : "DELETE")
    }

    public func setFavorite(_ p: Playlist, itemId: String, favorite: Bool) async throws {
        let uid = p.jellyfin?.userId ?? ""
        try await post(p, ["/UserFavoriteItems/\(itemId)", "/Users/\(uid)/FavoriteItems/\(itemId)"],
                       query: ["userId": uid], method: favorite ? "POST" : "DELETE")
    }

    /// Takes a title out of the server's Continue watching (its spot goes back to the start).
    public func clearPosition(_ p: Playlist, itemId: String) async throws {
        let uid = p.jellyfin?.userId ?? ""
        try await post(p, ["/UserItems/\(itemId)/UserData", "/Users/\(uid)/Items/\(itemId)/UserData"],
                       query: ["userId": uid], json: ["PlaybackPositionTicks": 0])
    }

    // MARK: Shuffle

    /// Where a show's shuffle is kept: this user's own display preferences on the server (what other Jellyfin apps
    /// use for their view settings), one entry per show under Kroma's name, so every Kroma signed in as the same
    /// user can pick it up.
    private static let prefsClient = "Kroma"
    static let shuffleKey = "kromaShuffle"
    private static func shufflePath(_ showId: String) -> String { "/DisplayPreferences/kroma-shuffle-\(showId)" }

    private func shufflePrefs(_ p: Playlist, showId: String) async throws -> [String: Any] {
        let data = try await get(p, [Self.shufflePath(showId)],
                                 query: ["userId": p.jellyfin?.userId ?? "", "client": Self.prefsClient])
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    static func shuffleMark(_ prefs: [String: Any]) -> ShuffleMark? {
        ((prefs["CustomPrefs"] as? [String: Any])?[shuffleKey] as? String).flatMap(ShuffleMark.init(encoded:))
    }

    public func shuffleMark(_ p: Playlist, showId: String) async throws -> ShuffleMark? {
        Self.shuffleMark(try await shufflePrefs(p, showId: showId))
    }

    /// Keeps the show's shuffle on the server, unless the server has a newer one (another device).
    public func saveShuffleMark(_ p: Playlist, showId: String, mark: ShuffleMark) async throws {
        var prefs = try await shufflePrefs(p, showId: showId)
        let there = Self.shuffleMark(prefs)
        if let there, !mark.isNewer(than: there) { return }
        if there?.on != true && !mark.on { return } // nothing to turn off
        // The server replaces the whole entry, so everything it sent goes back with it.
        var custom = (prefs["CustomPrefs"] as? [String: Any]) ?? [:]
        custom[Self.shuffleKey] = mark.encoded
        prefs["CustomPrefs"] = custom
        try await post(p, [Self.shufflePath(showId)],
                       query: ["userId": p.jellyfin?.userId ?? "", "client": Self.prefsClient], json: prefs)
    }

    public enum PlaybackEvent: String, Sendable { case start, progress, stopped }

    /// Tells the server what's playing, so its Continue watching and watched marks stay right
    /// (and its dashboard shows the stream). The server marks a title watched when it stops near the end.
    public func report(_ p: Playlist, event: PlaybackEvent, itemId: String, playSessionId: String,
                       position: Double, paused: Bool = false, transcoding: Bool = false) async {
        try? await sendReport(p, event: event, itemId: itemId, playSessionId: playSessionId, position: position,
                              paused: paused, transcoding: transcoding)
    }

    /// Same as `report`, but says when the server couldn't be reached (offline downloads queue it).
    public func sendReport(_ p: Playlist, event: PlaybackEvent, itemId: String, playSessionId: String,
                           position: Double, paused: Bool = false, transcoding: Bool = false) async throws {
        let path: String
        switch event {
        case .start: path = "/Sessions/Playing"
        case .progress: path = "/Sessions/Playing/Progress"
        case .stopped: path = "/Sessions/Playing/Stopped"
        }
        var body: [String: Any] = [
            "ItemId": itemId, "MediaSourceId": itemId, "PlaySessionId": playSessionId,
            "PositionTicks": Int64(max(0, position) * Self.ticksPerSecond),
            "CanSeek": true, "IsPaused": paused,
            "PlayMethod": transcoding ? "Transcode" : "DirectPlay",
        ]
        if event == .progress { body["EventName"] = paused ? "Pause" : "TimeUpdate" }
        try await post(p, [path], json: body)
    }

    /// Sends a watch update saved while offline: where the title was left, or that it was finished.
    /// Skipped when the server saw the title played more recently (on another device).
    public func sendWatchUpdate(_ p: Playlist, _ u: PendingWatchUpdate) async throws {
        let o = try await fetchItem(p, id: u.itemId)
        if u.isOlder(thanServer: Self.userData(o)?.lastPlayed) { return }
        let uid = p.jellyfin?.userId ?? ""
        let iso = ISO8601DateFormatter().string(from: u.at)
        try await post(p, ["/UserItems/\(u.itemId)/UserData", "/Users/\(uid)/Items/\(u.itemId)/UserData"],
                       query: ["userId": uid],
                       json: ["PlaybackPositionTicks": u.played ? 0 : Int64(max(0, u.position) * Self.ticksPerSecond),
                              "Played": u.played, "LastPlayedDate": iso])
        if u.played { try await setPlayed(p, itemId: u.itemId, played: true) }
    }

    /// A movie's or show's watch state and favorite mark for this user.
    public func userState(_ p: Playlist, itemId: String) async throws -> JellyfinUserData? {
        Self.userData(try await fetchItem(p, id: itemId))
    }

    // MARK: Skipping intros

    /// Intro, recap and credits times for a movie or episode. Jellyfin 10.10+ serves them at /MediaSegments
    /// (the Intro Skipper plugin fills them in); older Intro Skipper versions have their own routes. Empty when
    /// the server has none.
    public func segments(_ p: Playlist, itemId: String) async -> [MediaSegment] {
        if let d = try? await get(p, ["/MediaSegments/\(itemId)"]) {
            let list = Self.parseMediaSegments(d)
            if !list.isEmpty { return list }
        }
        if let d = try? await get(p, ["/Episode/\(itemId)/IntroSkipperSegments"]) {
            let list = Self.parseIntroSkipper(d)
            if !list.isEmpty { return list }
        }
        if let d = try? await get(p, ["/Episode/\(itemId)/IntroTimestamps/v1", "/Episode/\(itemId)/IntroTimestamps"]) {
            return Self.parseIntroSkipper(d)
        }
        return []
    }

    static func parseMediaSegments(_ data: Data) -> [MediaSegment] {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = o["Items"] as? [[String: Any]] else { return [] }
        return items.compactMap { i in
            guard let kind = MediaSegment.Kind(server: i.str("Type")),
                  let start = (i["StartTicks"] as? NSNumber)?.doubleValue,
                  let end = (i["EndTicks"] as? NSNumber)?.doubleValue else { return nil }
            return MediaSegment(kind: kind, start: start / ticksPerSecond, end: end / ticksPerSecond)
        }
        .filter { $0.end > $0.start + 1 }
        .sorted { $0.start < $1.start }
    }

    /// Intro Skipper's own answers: {"Introduction": {...}, "Credits": {...}} or one {IntroStart, IntroEnd, Valid}.
    static func parseIntroSkipper(_ data: Data) -> [MediaSegment] {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        func one(_ d: [String: Any], _ kind: MediaSegment.Kind) -> MediaSegment? {
            if let valid = d["Valid"] as? Bool, !valid { return nil }
            guard let s = (d["IntroStart"] as? NSNumber)?.doubleValue ?? (d["Start"] as? NSNumber)?.doubleValue,
                  let e = (d["IntroEnd"] as? NSNumber)?.doubleValue ?? (d["End"] as? NSNumber)?.doubleValue,
                  e > s + 1 else { return nil }
            return MediaSegment(kind: kind, start: s, end: e)
        }
        if o["IntroStart"] != nil || o["Start"] != nil { return one(o, .intro).map { [$0] } ?? [] }
        var out: [MediaSegment] = []
        let names: [(String, MediaSegment.Kind)] = [("Introduction", .intro), ("Recap", .recap), ("Credits", .outro), ("Preview", .preview)]
        for (key, kind) in names {
            if let d = o[key] as? [String: Any], let seg = one(d, kind) { out.append(seg) }
        }
        return out.sorted { $0.start < $1.start }
    }

    /// The file behind a movie or episode: size, bitrate and picture height (for the Download sheet).
    public func mediaInfo(_ p: Playlist, itemId: String) async throws -> JellyfinMediaInfo {
        Self.mediaInfo(try await fetchItem(p, id: itemId))
    }

    static func mediaInfo(_ o: [String: Any]) -> JellyfinMediaInfo {
        let src = (o["MediaSources"] as? [[String: Any]])?.first ?? [:]
        let streams = (src["MediaStreams"] as? [[String: Any]]) ?? (o["MediaStreams"] as? [[String: Any]]) ?? []
        let video = streams.first { ($0["Type"] as? String) == "Video" }
        func int64(_ v: Any?) -> Int64? { (v as? NSNumber)?.int64Value }
        return JellyfinMediaInfo(
            size: int64(src["Size"]),
            bitrate: (src["Bitrate"] as? NSNumber)?.intValue ?? (video?["BitRate"] as? NSNumber)?.intValue,
            height: (video?["Height"] as? NSNumber)?.intValue,
            container: (src["Container"] as? String) ?? (o["Container"] as? String),
            duration: seconds(src["RunTimeTicks"] ?? o["RunTimeTicks"]),
            path: (src["Path"] as? String) ?? (o["Path"] as? String),
            width: (video?["Width"] as? NSNumber)?.intValue,
            videoCodec: (video?["Codec"] as? String)?.uppercased(),
            audio: audioLine(streams),
            audioTracks: audioTracks(streams),
            subtitleTracks: subtitleTracks(streams))
    }

    /// The file's subtitle tracks (embedded and external); `id` = the server's stream index.
    public static func subtitleTracks(_ streams: [[String: Any]]) -> [SubtitleTrack] {
        streams.filter { ($0["Type"] as? String) == "Subtitle" }.compactMap { t in
            guard let index = (t["Index"] as? NSNumber)?.intValue else { return nil }
            let title = (t["Title"] as? String) ?? (t["DisplayTitle"] as? String)
            let sdh = (t["IsHearingImpaired"] as? Bool) == true || (title ?? "").lowercased().contains("sdh")
            return SubtitleTrack(id: index, language: t["Language"] as? String, title: title, codec: t["Codec"] as? String,
                                 isDefault: (t["IsDefault"] as? Bool) == true, isForced: (t["IsForced"] as? Bool) == true,
                                 isHearingImpaired: sdh, isExternal: (t["IsExternal"] as? Bool) == true)
        }
    }

    /// The file's audio tracks; `id` = the server's stream index (`AudioStreamIndex` in a stream address).
    public static func audioTracks(_ streams: [[String: Any]]) -> [AudioTrack] {
        streams.filter { ($0["Type"] as? String) == "Audio" }.compactMap { a in
            guard let index = (a["Index"] as? NSNumber)?.intValue else { return nil }
            let title = (a["Title"] as? String) ?? (a["DisplayTitle"] as? String)
            let commentary = (title ?? "").lowercased().contains("commentary") || (a["IsCommentary"] as? Bool) == true
            return AudioTrack(id: index, language: a["Language"] as? String, title: title,
                              codec: a["Codec"] as? String, channels: (a["Channels"] as? NSNumber)?.intValue,
                              isDefault: (a["IsDefault"] as? Bool) == true, isCommentary: commentary)
        }
    }

    /// "AAC 2.0 · eng" for the default audio track (else the first one).
    static func audioLine(_ streams: [[String: Any]]) -> String? {
        let audio = streams.filter { ($0["Type"] as? String) == "Audio" }
        guard let a = audio.first(where: { ($0["IsDefault"] as? Bool) == true }) ?? audio.first else { return nil }
        var parts: [String] = []
        var codec = (a["Codec"] as? String)?.uppercased() ?? ""
        if let ch = (a["Channels"] as? NSNumber)?.intValue {
            let layout = ch == 1 ? "1.0" : ch == 2 ? "2.0" : ch == 6 ? "5.1" : ch == 8 ? "7.1" : "\(ch)ch"
            codec += codec.isEmpty ? layout : " " + layout
        }
        if !codec.isEmpty { parts.append(codec) }
        if let lang = a["Language"] as? String, !lang.isEmpty { parts.append(lang) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Playing

    public enum StreamMode: Sendable {
        /// The original file as it is (AVPlayer for MP4/MOV, AetherEngine for MKV and the rest).
        case direct
        /// The server repackages (or converts) it into HLS that AVPlayer plays.
        case hls
    }

    /// MP4/MOV play as they are (AVPlayer). Anything else (MKV, AVI…) comes as the server's HLS, which AVPlayer
    /// seeks, AirPlays and puts in picture in picture reliably (the server only repackages h264/hevc, so the
    /// picture is the same). Streaming the MKV file straight to AetherEngine couldn't scrub (Alex, Dec 2026),
    /// so that's only used when Settings > Player > Video engine is "AetherEngine first" (`preferEngine`).
    /// Downloaded originals still play from the file through AetherEngine.
    public static func streamMode(container: String?, preferEngine: Bool) -> StreamMode {
        if preferEngine { return .direct }
        guard let c = untag(container)?.lowercased(), !c.isEmpty else { return .direct }
        // Jellyfin names MP4 files "mov,mp4,m4a,3gp,3g2,mj2".
        let parts = Set(c.split(separator: ",").map(String.init))
        return parts.isDisjoint(with: ["mp4", "m4v", "mov"]) ? .hls : .direct
    }

    /// [audioStreamIndex]: which audio track the server's HLS carries (it carries one; nil = the file's default).
    /// [subtitle]: the subtitle track it carries (nil = none): text ones as a WebVTT rendition, picture ones (PGS)
    /// drawn into the video by the server. Both ignored for direct play, where the player uses the file's own tracks.
    public static func streamURL(_ p: Playlist, itemId: String, container: String?, mode: StreamMode,
                                 playSessionId: String, deviceId: String, audioStreamIndex: Int? = nil,
                                 subtitle: SubtitleTrack? = nil) -> URL? {
        guard let login = p.jellyfin else { return nil }
        var q: [String: String] = [
            "MediaSourceId": itemId, "api_key": login.token, "DeviceId": deviceId, "PlaySessionId": playSessionId,
        ]
        if mode == .hls, let audioStreamIndex { q["AudioStreamIndex"] = String(audioStreamIndex) }
        if mode == .hls, let subtitle {
            q["SubtitleStreamIndex"] = String(subtitle.id)
            q["SubtitleMethod"] = subtitle.isImage ? "Encode" : "Hls"
        }
        let path: String
        switch mode {
        case .direct:
            q["static"] = "true"
            // The extension tells the player which engine to use (mkv → AetherEngine).
            let raw = untag(container)
            let ext = raw?.split(separator: ",").first.map { String($0).lowercased() } ?? ""
            let clean = ext == "mov" && raw?.contains("mp4") == true ? "mp4" : ext
            path = clean.isEmpty ? "/Videos/\(itemId)/stream" : "/Videos/\(itemId)/stream.\(clean)"
        case .hls:
            q["VideoCodec"] = "h264,hevc"
            q["AudioCodec"] = "aac,ac3,eac3"
            q["TranscodingMaxAudioChannels"] = "6"
            q["SegmentContainer"] = "mp4"
            q["MaxStreamingBitrate"] = "120000000"
            q["AllowVideoStreamCopy"] = "true"
            q["AllowAudioStreamCopy"] = "true"
            q["BreakOnNonKeyFrames"] = "true"
            path = "/Videos/\(itemId)/master.m3u8"
        }
        guard var comps = URLComponents(string: p.server + path) else { return nil }
        comps.queryItems = q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return comps.url
    }

    /// For a Chromecast: server HLS in what every Chromecast plays (H.264 + AAC stereo, TS segments).
    public static func castURL(_ p: Playlist, itemId: String, deviceId: String) -> URL? {
        guard let login = p.jellyfin else { return nil }
        let q: [String: String] = [
            "MediaSourceId": itemId, "api_key": login.token, "DeviceId": deviceId,
            "PlaySessionId": UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            "VideoCodec": "h264", "AudioCodec": "aac", "TranscodingMaxAudioChannels": "2",
            "SegmentContainer": "ts", "MaxStreamingBitrate": "20000000",
            "AllowVideoStreamCopy": "true", "AllowAudioStreamCopy": "true",
        ]
        guard var comps = URLComponents(string: p.server + "/Videos/\(itemId)/master.m3u8") else { return nil }
        comps.queryItems = q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return comps.url
    }

    public enum ImageKind: String, Sendable { case primary = "Primary", backdrop = "Backdrop", thumb = "Thumb", logo = "Logo" }

    public static func imageURL(_ server: String, itemId: String, kind: ImageKind, tag: String?, maxWidth: Int) -> String {
        let index = kind == .backdrop ? "/0" : ""
        var s = "\(server)/Items/\(itemId)/Images/\(kind.rawValue)\(index)?maxWidth=\(maxWidth)&quality=90"
        if let tag, let enc = tag.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) { s += "&tag=\(enc)" }
        return s
    }

    // MARK: Parsing

    static func parseList(_ data: Data) -> [[String: Any]] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        if let o = root as? [String: Any], let items = o["Items"] as? [[String: Any]] { return items }
        return root as? [[String: Any]] ?? []
    }

    static func parseTotal(_ data: Data) -> Int? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return (o["TotalRecordCount"] as? NSNumber)?.intValue
    }

    static func parseFilters(_ data: Data) -> JellyfinFilterOptions {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return JellyfinFilterOptions() }
        func names(_ key: String) -> [String] {
            let raw = o[key] as? [Any] ?? []
            let list = raw.compactMap { v -> String? in
                if let s = v as? String { return s.trimmedOrNil }
                return (v as? [String: Any])?.str("Name")
            }
            return Array(Set(list)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }
        let years = (o["Years"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue ?? Int(($0 as? String) ?? "") }
        return JellyfinFilterOptions(genres: names("Genres"), years: Array(Set(years)).sorted(by: >), tags: names("Tags"))
    }

    public static func parseEntries(_ data: Data, server: String) -> [JellyfinEntry] {
        parseList(data).compactMap { entry($0, server: server) }
    }

    static func date(_ s: String?) -> Date? {
        guard let s, s.count >= 19 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: String(s.prefix(19)))
    }

    static func seconds(_ ticks: Any?) -> Double? {
        guard let n = ticks as? NSNumber else { return nil }
        let s = n.doubleValue / ticksPerSecond
        return s > 0 ? s : nil
    }

    static func userData(_ o: [String: Any]) -> JellyfinUserData? {
        guard let u = o["UserData"] as? [String: Any] else { return nil }
        return JellyfinUserData(
            position: seconds(u["PlaybackPositionTicks"]) ?? 0,
            played: (u["Played"] as? Bool) ?? false,
            favorite: (u["IsFavorite"] as? Bool) ?? false,
            lastPlayed: date(u.str("LastPlayedDate")),
            unplayedCount: (u["UnplayedItemCount"] as? NSNumber)?.intValue,
            playedPercentage: (u["PlayedPercentage"] as? NSNumber)?.doubleValue
        )
    }

    static func primaryTag(_ o: [String: Any]) -> String? {
        (o["ImageTags"] as? [String: Any])?.str("Primary")
    }

    /// Jellyfin titles always play here (the server converts what the player can't open), so their
    /// file type is kept as "jellyfin:<container>"; VodFormat reads that as playable.
    public static let containerTag = "jellyfin:"

    static func container(_ o: [String: Any]) -> String? {
        var c = o.str("Container")
        if c == nil, let sources = o["MediaSources"] as? [[String: Any]] { c = sources.first?.str("Container") }
        return containerTag + (c?.lowercased() ?? "")
    }

    /// "jellyfin:mkv" → "mkv"; nil when unknown.
    public static func untag(_ ext: String?) -> String? {
        guard var e = ext else { return nil }
        if e.hasPrefix(containerTag) { e.removeFirst(containerTag.count) }
        return e.isEmpty ? nil : e
    }

    /// Movie, show or episode. Episodes come back as their show plus the episode.
    static func entry(_ o: [String: Any], server: String) -> JellyfinEntry? {
        guard let id = o.str("Id") else { return nil }
        let type = o.str("Type") ?? ""
        let name = o.str("Name") ?? "Untitled"
        let rating = (o["CommunityRating"] as? NSNumber)?.doubleValue
        let year = (o["ProductionYear"] as? NSNumber)?.intValue
        let added = date(o.str("DateCreated"))
        let duration = seconds(o["RunTimeTicks"])
        let ud = userData(o)
        switch type {
        case "Episode":
            guard let seriesId = o.str("SeriesId") else { return nil }
            let seriesTag = o.str("SeriesPrimaryImageTag")
            let show = VodItem(kind: .series, itemId: seriesId, name: o.str("SeriesName") ?? name, categoryId: "",
                               poster: imageURL(server, itemId: seriesId, kind: .primary, tag: seriesTag, maxWidth: 400),
                               rating: nil, year: nil, added: nil, ext: nil,
                               logo: parentLogo(o, seriesId: seriesId, server: server),
                               backdrop: (o["ParentBackdropImageTags"] as? [String])?.first.flatMap { tag in
                                   o.str("ParentBackdropItemId").map {
                                       imageURL(server, itemId: $0, kind: .backdrop, tag: tag, maxWidth: 1280)
                                   }
                               })
            let still: String?
            if let tag = primaryTag(o) {
                still = imageURL(server, itemId: id, kind: .primary, tag: tag, maxWidth: 640)
            } else {
                still = nil
            }
            var ep = Episode(id: id, season: (o["ParentIndexNumber"] as? NSNumber)?.intValue ?? 1,
                             number: (o["IndexNumber"] as? NSNumber)?.intValue ?? 0, title: name,
                             ext: container(o), plot: o.str("Overview"), duration: duration.map { Int($0) }, image: still,
                             airDate: MediaLabels.date(o.str("PremiereDate")))
            addStreams(&ep, o)
            return JellyfinEntry(item: show, episode: ep, userData: ud, duration: duration)
        case "Movie", "Series", "Video", "MusicVideo", "":
            let kind: ContentKind = type == "Series" ? .series : .movies
            let tag = primaryTag(o)
            let item = VodItem(kind: kind, itemId: id, name: name, categoryId: "",
                               poster: tag == nil ? nil : imageURL(server, itemId: id, kind: .primary, tag: tag, maxWidth: 400),
                               rating: rating.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil }, year: year, added: added,
                               ext: kind == .movies ? container(o) : nil,
                               logo: logo(o, itemId: id, server: server), backdrop: backdrop(o, server: server))
            return JellyfinEntry(item: item, episode: nil, userData: ud, duration: duration)
        default:
            return nil
        }
    }

    static func backdrop(_ o: [String: Any], server: String) -> String? {
        if let tags = o["BackdropImageTags"] as? [String], let tag = tags.first, let id = o.str("Id") {
            return imageURL(server, itemId: id, kind: .backdrop, tag: tag, maxWidth: 1280)
        }
        if let tags = o["ParentBackdropImageTags"] as? [String], let tag = tags.first, let pid = o.str("ParentBackdropItemId") {
            return imageURL(server, itemId: pid, kind: .backdrop, tag: tag, maxWidth: 1280)
        }
        return nil
    }

    static func streams(_ o: [String: Any]) -> [[String: Any]] {
        if let sources = o["MediaSources"] as? [[String: Any]], let list = sources.first?["MediaStreams"] as? [[String: Any]] { return list }
        return o["MediaStreams"] as? [[String: Any]] ?? []
    }

    /// Picture, sound and subtitle labels from the file's streams (only when the list asked for them).
    static func addStreams(_ ep: inout Episode, _ o: [String: Any]) {
        let all = streams(o)
        guard !all.isEmpty else { return }
        func int(_ d: [String: Any], _ k: String) -> Int? { (d[k] as? NSNumber)?.intValue }
        if let v = all.first(where: { $0.str("Type") == "Video" }) {
            var tags = [MediaLabels.resolution(width: int(v, "Width"), height: int(v, "Height")), MediaLabels.videoCodec(v.str("Codec"))]
            switch v.str("VideoRangeType")?.uppercased() ?? "" {
            case "", "SDR", "UNKNOWN": tags.append(v.str("VideoRange") == "HDR" ? "HDR" : nil)
            case "DOVI", "DOVIWITHHDR10", "DOVIWITHHLG", "DOVIWITHSDR": tags.append("Dolby Vision")
            case "HDR10PLUS": tags.append("HDR10+")
            default: tags.append("HDR")
            }
            ep.videoTags = tags.compactMap { $0 }
        }
        let audios = all.filter { $0.str("Type") == "Audio" }
        let tracks = audioTracks(all)
        if !tracks.isEmpty { ep.audioTracks = tracks }
        let subTracks = subtitleTracks(all)
        if !subTracks.isEmpty { ep.subtitleTracks = subTracks }
        if let a = audios.first(where: { ($0["IsDefault"] as? Bool) == true }) ?? audios.first {
            ep.audio = MediaLabels.audio(language: a.str("Language"), codec: a.str("Codec"), profile: a.str("Profile"),
                                         channels: int(a, "Channels"), others: audios.count - 1)
        }
        let subs = all.filter { $0.str("Type") == "Subtitle" }
        if let t = subs.first(where: { ($0["IsDefault"] as? Bool) == true }) ?? subs.first {
            ep.subtitle = MediaLabels.subtitle(language: t.str("Language"), codec: t.str("Codec"), others: subs.count - 1)
        }
    }

    /// The title art ("Friends" as drawn on its posters), when the server has it.
    /// The show's title art, on an episode.
    static func parentLogo(_ o: [String: Any], seriesId: String, server: String) -> String? {
        guard let tag = o.str("ParentLogoImageTag") else { return nil }
        return imageURL(server, itemId: o.str("ParentLogoItemId") ?? seriesId, kind: .logo, tag: tag, maxWidth: 600)
    }

    static func logo(_ o: [String: Any], itemId: String, server: String) -> String? {
        (o["ImageTags"] as? [String: Any])?.str("Logo").map {
            imageURL(server, itemId: itemId, kind: .logo, tag: $0, maxWidth: 600)
        }
    }

    /// A movie's cast, then its directors and writers (named by their job), with photos.
    static func movieCastAndCrew(_ o: [String: Any], server: String) -> [Person] {
        guard let list = o["People"] as? [[String: Any]] else { return [] }
        let crew = ["Director", "Writer"].flatMap { job in
            list.filter { $0.str("Type") == job }.prefix(4).compactMap { person($0, server: server, job: job) }
        }
        var seen = Set<Person>()
        return (peopleList(o, server: server) + crew).filter { seen.insert($0).inserted }
    }

    static func person(_ p: [String: Any], server: String, job: String? = nil) -> Person? {
        guard let name = p.str("Name") else { return nil }
        var img: String?
        if let id = p.str("Id"), let tag = p.str("PrimaryImageTag") { img = imageURL(server, itemId: id, kind: .primary, tag: tag, maxWidth: 200) }
        return Person(name: name, role: job ?? p.str("Role"), image: img)
    }

    /// Cast with photos: actors first, then guest stars.
    static func peopleList(_ o: [String: Any], server: String) -> [Person] {
        guard let list = o["People"] as? [[String: Any]] else { return [] }
        let order = ["Actor", "GuestStar"]
        return list.filter { order.contains($0.str("Type") ?? "") }
            .sorted { (order.firstIndex(of: $0.str("Type") ?? "") ?? 9) < (order.firstIndex(of: $1.str("Type") ?? "") ?? 9) }
            .prefix(24)
            .compactMap { person($0, server: server) }
    }

    static func people(_ o: [String: Any], type: String) -> String? {
        guard let list = o["People"] as? [[String: Any]] else { return nil }
        let names = list.filter { $0.str("Type") == type }.compactMap { $0.str("Name") }.prefix(8)
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    static func genres(_ o: [String: Any]) -> String? {
        guard let g = o["Genres"] as? [String], !g.isEmpty else { return nil }
        return g.prefix(4).joined(separator: ", ")
    }

    static func movieInfo(_ o: [String: Any], server: String, fallback: VodItem) -> (MovieInfo, JellyfinUserData?) {
        let e = entry(o, server: server)
        let rating = (o["CommunityRating"] as? NSNumber)?.doubleValue
        let info = MovieInfo(
            streamId: fallback.itemId,
            name: o.str("Name") ?? fallback.name,
            plot: o.str("Overview"),
            cast: people(o, type: "Actor"),
            director: people(o, type: "Director"),
            genre: genres(o),
            duration: seconds(o["RunTimeTicks"]).map { Int($0) },
            rating: rating.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil } ?? fallback.rating,
            releaseDate: o.str("PremiereDate").map { String($0.prefix(10)) }
                ?? (o["ProductionYear"] as? NSNumber).map { "\($0.intValue)" },
            trailer: nil,
            poster: e?.item.poster ?? fallback.poster,
            backdrop: backdrop(o, server: server),
            ext: container(o) ?? fallback.ext,
            audioTracks: { let t = audioTracks(streams(o)); return t.isEmpty ? nil : t }(),
            subtitleTracks: { let t = subtitleTracks(streams(o)); return t.isEmpty ? nil : t }(),
            logo: logo(o, itemId: fallback.itemId, server: server),
            officialRating: o.str("OfficialRating"),
            people: movieCastAndCrew(o, server: server)
        )
        return (info, userData(o))
    }

    static func seriesInfo(_ o: [String: Any], episodes: [JellyfinEntry], server: String,
                           fallback: VodItem, seasons seasonList: [[String: Any]] = []) -> (SeriesInfo, [String: JellyfinUserData]) {
        var bySeason: [Int: [Episode]] = [:]
        var states: [String: JellyfinUserData] = [:]
        for e in episodes {
            guard let ep = e.episode else { continue }
            bySeason[ep.season, default: []].append(ep)
            if let ud = e.userData { states[ep.id] = ud }
        }
        // The show's own state (its heart), keyed by the show's id.
        if let ud = userData(o) { states[fallback.itemId] = ud }
        for k in bySeason.keys { bySeason[k]?.sort { $0.number < $1.number } }
        let rating = (o["CommunityRating"] as? NSNumber)?.doubleValue
        let tag = primaryTag(o)
        let info = SeriesInfo(
            seriesId: fallback.itemId,
            name: o.str("Name") ?? fallback.name,
            plot: o.str("Overview"),
            cast: people(o, type: "Actor"),
            genre: genres(o),
            rating: rating.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil } ?? fallback.rating,
            releaseDate: o.str("PremiereDate").map { String($0.prefix(10)) }
                ?? (o["ProductionYear"] as? NSNumber).map { "\($0.intValue)" },
            poster: tag.map { imageURL(server, itemId: fallback.itemId, kind: .primary, tag: $0, maxWidth: 400) } ?? fallback.poster,
            backdrop: backdrop(o, server: server),
            // Specials (season 0) go last.
            seasons: bySeason.keys.sorted { ($0 == 0 ? Int.max : $0) < ($1 == 0 ? Int.max : $1) },
            episodes: bySeason,
            logo: logo(o, itemId: fallback.itemId, server: server),
            years: (o["ProductionYear"] as? NSNumber).map { start -> String in
                let end = MediaLabels.date(o.str("EndDate")).flatMap { Int($0.suffix(4)) }
                if o.str("Status") == "Continuing" { return "\(start.intValue) - Present" }
                if let end, end != start.intValue { return "\(start.intValue) - \(end)" }
                return "\(start.intValue)"
            },
            officialRating: o.str("OfficialRating"),
            studio: (o["Studios"] as? [[String: Any]])?.first?.str("Name"),
            runtimeMinutes: seconds(o["RunTimeTicks"]).map { Int($0 / 60) }.flatMap { $0 > 0 ? $0 : nil },
            people: peopleList(o, server: server),
            seasonInfo: Dictionary(seasonList.compactMap { s -> (Int, SeasonInfo)? in
                guard let n = (s["IndexNumber"] as? NSNumber)?.intValue else { return nil }
                let poster = s.str("Id").flatMap { id in primaryTag(s).map { imageURL(server, itemId: id, kind: .primary, tag: $0, maxWidth: 400) } }
                return (n, SeasonInfo(number: n, name: s.str("Name"), poster: poster))
            }, uniquingKeysWith: { a, _ in a })
        )
        return (info, states)
    }
}
