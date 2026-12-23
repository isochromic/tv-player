import Foundation

// Movies and Series ("VOD"). Nothing here runs at launch: the app reaches it only when the user
// opens Movies or Series, or taps Update now in Settings > Library.

/// One movie or one show, as listed in the provider's catalog. Only what lists and search need.
public struct VodItem: Codable, Hashable, Identifiable, Sendable {
    /// `.movies` or `.series`.
    public var kind: ContentKind
    /// stream_id for a movie, series_id for a show.
    public var itemId: String
    public var name: String
    public var categoryId: String
    public var poster: String?
    /// 0...10 as the provider sends it.
    public var rating: Double?
    public var year: Int?
    /// When the provider added it (movies) or last changed it (shows).
    public var added: Date?
    /// File type of a movie ("mp4", "mkv"...). Nil for shows (each episode has its own).
    public var ext: String?
    /// Title art and wide picture, when the list already carries them (Jellyfin), so the title's page can show them
    /// at once instead of after its details arrive.
    public var logo: String?
    public var backdrop: String?

    public var id: String { "\(kind.rawValue):\(itemId)" }

    /// False when iPhone/Mac can't play the file (MKV, AVI...). Those are shown but marked.
    public var playsOnApple: Bool { VodFormat.playsOnApple(ext) }

    public init(kind: ContentKind, itemId: String, name: String, categoryId: String, poster: String?,
                rating: Double?, year: Int?, added: Date?, ext: String?, logo: String? = nil, backdrop: String? = nil) {
        self.logo = logo
        self.backdrop = backdrop
        self.kind = kind
        self.itemId = itemId
        self.name = name
        self.categoryId = categoryId
        self.poster = poster
        self.rating = rating
        self.year = year
        self.added = added
        self.ext = ext
    }
}

public enum VodFormat {
    /// File types AVPlayer plays. Unknown (nil) counts as playable: we can't tell before trying.
    public static let appleTypes: Set<String> = ["mp4", "m4v", "mov", "m3u8", "mp3", "m4a"]

    /// Set at launch when the app carries the FFmpeg engine: then every file plays.
    nonisolated(unsafe) public static var ffmpegAvailable = false

    public static func playsOnApple(_ ext: String?) -> Bool {
        if ffmpegAvailable { return true }
        guard let e = ext?.trimmingCharacters(in: .whitespaces).lowercased(), !e.isEmpty else { return true }
        // Jellyfin converts anything AVPlayer can't open (see JellyfinClient.streamMode).
        if e.hasPrefix(JellyfinClient.containerTag) { return true }
        return appleTypes.contains(e)
    }
}

/// A movie's page: fetched when the user opens it, never in bulk.
public struct MovieInfo: Codable, Hashable, Sendable {
    public var streamId: String
    public var name: String
    public var plot: String?
    public var cast: String?
    public var director: String?
    public var genre: String?
    /// Seconds.
    public var duration: Int?
    public var rating: Double?
    public var releaseDate: String?
    public var trailer: String?
    public var poster: String?
    public var backdrop: String?
    public var ext: String?
    /// Jellyfin: the file's audio tracks (ids = server stream index), for picking the language before it plays.
    public var audioTracks: [AudioTrack]? = nil
    /// Jellyfin: the file's subtitle tracks (ids = server stream index).
    public var subtitleTracks: [SubtitleTrack]? = nil
    /// The movie's title art (Jellyfin "Logo"), drawn in place of the name.
    public var logo: String? = nil
    /// "PG-13".
    public var officialRating: String? = nil
    /// Cast, then directors and writers.
    public var people: [Person]? = nil
    /// The movie's number on TMDB, when the IPTV provider sends it.
    public var tmdbId: Int? = nil
}

public struct Episode: Codable, Hashable, Identifiable, Sendable {
    /// The episode's own stream id (used in its address).
    public var id: String
    public var season: Int
    public var number: Int
    public var title: String
    public var ext: String?
    public var plot: String?
    /// Seconds.
    public var duration: Int?
    public var image: String?
    /// "Dec 7, 2021".
    public var airDate: String? = nil
    /// The file's picture: "1080p", "AV1", "HDR".
    public var videoTags: [String]? = nil
    /// "English DD+ 5.1 (+1)".
    public var audio: String? = nil
    /// "English SRT (+21)".
    public var subtitle: String? = nil
    /// Jellyfin: the file's audio tracks (ids = server stream index), for picking the language before it plays.
    public var audioTracks: [AudioTrack]? = nil
    /// Jellyfin: the file's subtitle tracks (ids = server stream index).
    public var subtitleTracks: [SubtitleTrack]? = nil

    public var playsOnApple: Bool { VodFormat.playsOnApple(ext) }
}

/// Someone in a show's cast (photo from the server when there is one).
public struct Person: Codable, Hashable, Sendable {
    public var name: String
    public var role: String?
    public var image: String?
}

/// A season's own poster and name, when the source has them.
public struct SeasonInfo: Codable, Hashable, Sendable {
    public var number: Int
    public var name: String?
    public var poster: String?
}

/// A show's page with its seasons and episodes: fetched when the user opens it.
public struct SeriesInfo: Codable, Hashable, Sendable {
    public var seriesId: String
    public var name: String
    public var plot: String?
    public var cast: String?
    public var genre: String?
    public var rating: Double?
    public var releaseDate: String?
    public var poster: String?
    public var backdrop: String?
    /// Season numbers in order, each with its episodes in order.
    public var seasons: [Int]
    public var episodes: [Int: [Episode]]
    /// The show's title art (Jellyfin "Logo"), drawn in place of the name.
    public var logo: String? = nil
    /// "2021 - Present".
    public var years: String? = nil
    /// "TV-PG".
    public var officialRating: String? = nil
    /// Network: "ABC (US)".
    public var studio: String? = nil
    public var runtimeMinutes: Int? = nil
    public var people: [Person]? = nil
    public var seasonInfo: [Int: SeasonInfo]? = nil
    /// The show's number on TMDB, when the IPTV provider sends it.
    public var tmdbId: Int? = nil

    /// "Season 2", or the season's own name; season 0 is "Specials".
    public func seasonName(_ n: Int) -> String {
        if let name = seasonInfo?[n]?.name, !name.isEmpty { return name }
        return n == 0 ? "Specials" : "Season \(n)"
    }
}

/// Short labels for a file's picture, sound and subtitles (show pages). Same words as the Android app's MediaLabels.
public enum MediaLabels {
    /// "2021-12-07..." -> "Dec 7, 2021".
    public static func date(_ s: String?) -> String? {
        guard let s, s.count >= 10 else { return nil }
        let inF = DateFormatter()
        inF.locale = Locale(identifier: "en_US_POSIX")
        inF.timeZone = TimeZone(identifier: "UTC")
        inF.dateFormat = "yyyy-MM-dd"
        guard let d = inF.date(from: String(s.prefix(10))) else { return nil }
        let out = DateFormatter()
        out.locale = Locale(identifier: "en_US")
        out.timeZone = TimeZone(identifier: "UTC")
        out.dateFormat = "MMM d, yyyy"
        return out.string(from: d)
    }

    public static func resolution(width: Int?, height: Int?) -> String? {
        let w = width ?? 0, h = height ?? 0
        if w >= 3200 || h >= 2000 { return "4K" }
        if w >= 1800 || h >= 1000 { return "1080p" }
        if w >= 1200 || h >= 700 { return "720p" }
        if h > 0 { return "\(h)p" }
        if w > 0 { return "SD" }
        return nil
    }

    public static func videoCodec(_ c: String?) -> String? {
        guard let k = c?.lowercased(), !k.isEmpty else { return nil }
        switch k {
        case "hevc", "h265": return "HEVC"
        case "h264", "avc": return "H.264"
        case "mpeg2video": return "MPEG-2"
        case "mpeg4": return "MPEG-4"
        default: return k.uppercased()
        }
    }

    public static func language(_ code: String?) -> String? {
        guard let c = code?.trimmingCharacters(in: .whitespaces).lowercased(), !c.isEmpty, c != "und", c != "unknown" else { return nil }
        if let name = Locale(identifier: "en_US").localizedString(forLanguageCode: c), name.lowercased() != c { return name }
        return c.uppercased()
    }

    static func audioCodec(_ c: String?, profile: String?) -> String? {
        guard let k = c?.lowercased(), !k.isEmpty else { return nil }
        let atmos = profile?.localizedCaseInsensitiveContains("Atmos") ?? false
        switch k {
        case "eac3": return atmos ? "DD+ Atmos" : "DD+"
        case "ac3": return "DD"
        case "truehd": return atmos ? "TrueHD Atmos" : "TrueHD"
        case "dts": return (profile?.contains("MA") ?? false) || (profile?.contains("HD") ?? false) ? "DTS-HD" : "DTS"
        case "aac": return "AAC"
        case "opus": return "Opus"
        case "flac": return "FLAC"
        case "mp3": return "MP3"
        case "vorbis": return "Vorbis"
        default: return k.uppercased()
        }
    }

    static func channels(_ n: Int?) -> String? {
        switch n ?? 0 {
        case 0: return nil
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(n ?? 0)ch"
        }
    }

    /// "English DD+ 5.1 (+1)": the default track, plus how many others there are.
    public static func audio(language lang: String?, codec: String?, profile: String?, channels ch: Int?, others: Int) -> String? {
        let parts = [language(lang), audioCodec(codec, profile: profile), channels(ch)].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " ") + (others > 0 ? " (+\(others))" : "")
    }

    public static func subtitle(language lang: String?, codec: String?, others: Int) -> String? {
        let kind: String?
        switch codec?.lowercased() ?? "" {
        case "": kind = nil
        case "subrip", "srt": kind = "SRT"
        case "ass", "ssa": kind = "ASS"
        case "pgssub", "hdmv_pgs_subtitle": kind = "PGS"
        case "dvdsub", "dvd_subtitle": kind = "VobSub"
        case "webvtt", "vtt": kind = "VTT"
        case "mov_text": kind = "Text"
        default: kind = codec?.uppercased()
        }
        let parts = [language(lang) ?? "Unknown", kind].compactMap { $0 }
        return parts.joined(separator: " ") + (others > 0 ? " (+\(others))" : "")
    }
}

// MARK: - Parsing

public enum VodParser {

    struct RawItem: Decodable {
        let stream_id: FlexString?
        let series_id: FlexString?
        let name: FlexString?
        let title: FlexString?
        let category_id: FlexString?
        let stream_icon: FlexString?
        let cover: FlexString?
        let rating: FlexString?
        let year: FlexString?
        let releaseDate: FlexString?
        let release_date: FlexString?
        let added: FlexString?
        let last_modified: FlexString?
        let container_extension: FlexString?
    }

    /// Parses a JSON array of catalog entries. Bad entries are skipped, never fatal.
    public static func parseItems(_ data: Data, kind: ContentKind) -> [VodItem] {
        guard let raw = try? JSONDecoder().decode([Lossy<RawItem>].self, from: data) else { return [] }
        var out: [VodItem] = []
        out.reserveCapacity(raw.count)
        for r in raw {
            guard let o = r.value, let item = item(from: o, kind: kind) else { continue }
            out.append(item)
        }
        return out
    }

    static func item(from o: RawItem, kind: ContentKind) -> VodItem? {
        let id = kind == .series ? o.series_id?.value : o.stream_id?.value
        guard let id else { return nil }
        let name = o.name?.value ?? o.title?.value ?? "Untitled"
        let image = kind == .series ? (o.cover?.value ?? o.stream_icon?.value) : (o.stream_icon?.value ?? o.cover?.value)
        let stamp = kind == .series ? (o.last_modified?.value ?? o.added?.value) : (o.added?.value ?? o.last_modified?.value)
        return VodItem(
            kind: kind,
            itemId: id,
            name: name,
            categoryId: o.category_id?.value ?? "",
            poster: image.flatMap { $0.hasPrefix("http") ? $0 : nil },
            rating: rating(o.rating?.value),
            year: year(o.year?.value, o.releaseDate?.value ?? o.release_date?.value, name: name),
            added: stamp.flatMap { Double($0) }.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil },
            ext: kind == .movies ? o.container_extension?.value?.lowercased() : nil
        )
    }

    static func rating(_ s: String?) -> Double? {
        guard let s, let d = Double(s), d > 0, d <= 10 else { return nil }
        return d
    }

    /// From a year field, else a release date ("2024-03-01"), else "(2024)" in the name.
    static func year(_ field: String?, _ release: String?, name: String) -> Int? {
        func valid(_ y: Int?) -> Int? { y.flatMap { (1900...2100).contains($0) ? $0 : nil } }
        if let y = valid(field.flatMap { Int($0.prefix(4)) }) { return y }
        if let y = valid(release.flatMap { Int($0.prefix(4)) }) { return y }
        if let open = name.lastIndex(of: "(") {
            let digits = name[name.index(after: open)...].prefix(4)
            if digits.count == 4, let y = valid(Int(digits)) { return y }
        }
        return nil
    }

    struct RawMovieInfo: Decodable {
        let plot: FlexString?
        let description: FlexString?
        let cast: FlexString?
        let actors: FlexString?
        let director: FlexString?
        let genre: FlexString?
        let duration_secs: FlexString?
        let rating: FlexString?
        let releasedate: FlexString?
        let releaseDate: FlexString?
        let youtube_trailer: FlexString?
        let movie_image: FlexString?
        let cover_big: FlexString?
        let backdrop_path: Lossy<[FlexString]>?
        let tmdb_id: FlexString?
        let tmdb: FlexString?
    }

    struct RawMovieData: Decodable {
        let stream_id: FlexString?
        let name: FlexString?
        let container_extension: FlexString?
    }

    struct RawMovie: Decodable {
        let info: Lossy<RawMovieInfo>?
        let movie_data: Lossy<RawMovieData>?
    }

    public static func parseMovieInfo(_ data: Data, fallback: VodItem? = nil) -> MovieInfo? {
        guard let root = try? JSONDecoder().decode(RawMovie.self, from: data) else { return nil }
        let i = root.info?.value
        let d = root.movie_data?.value
        guard let id = d?.stream_id?.value ?? fallback?.itemId else { return nil }
        let people = personList(i?.cast?.value ?? i?.actors?.value, limit: 20)
            + personList(i?.director?.value, role: "Director", limit: 4)
        return MovieInfo(
            streamId: id,
            name: d?.name?.value ?? fallback?.name ?? "Untitled",
            plot: i?.plot?.value ?? i?.description?.value,
            cast: i?.cast?.value ?? i?.actors?.value,
            director: i?.director?.value,
            genre: i?.genre?.value,
            duration: i?.duration_secs?.value.flatMap { Int($0) },
            rating: rating(i?.rating?.value),
            releaseDate: i?.releasedate?.value ?? i?.releaseDate?.value,
            trailer: i?.youtube_trailer?.value,
            poster: (i?.movie_image?.value ?? i?.cover_big?.value ?? fallback?.poster).flatMap { $0.hasPrefix("http") ? $0 : nil },
            backdrop: i?.backdrop_path?.value?.compactMap(\.value).first { $0.hasPrefix("http") },
            ext: d?.container_extension?.value?.lowercased() ?? fallback?.ext,
            people: people.isEmpty ? nil : people,
            tmdbId: tmdbNumber(i?.tmdb_id?.value ?? i?.tmdb?.value)
        )
    }

    static func tmdbNumber(_ s: String?) -> Int? { s.flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil } }

    /// "A, B" -> people without photos (IPTV providers only send names).
    static func personList(_ names: String?, role: String? = nil, limit: Int) -> [Person] {
        (names ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.prefix(limit).map { Person(name: $0, role: role, image: nil) }
    }

    struct RawStream: Decodable {
        let codec_name: FlexString?
        let width: FlexString?
        let height: FlexString?
        let channels: FlexString?
        let profile: FlexString?
    }

    struct RawEpisodeInfo: Decodable {
        let plot: FlexString?
        let duration_secs: FlexString?
        let movie_image: FlexString?
        let releasedate: FlexString?
        let air_date: FlexString?
        let video: Lossy<RawStream>?
        let audio: Lossy<RawStream>?
    }

    struct RawSeason: Decodable {
        let season_number: FlexString?
        let name: FlexString?
        let cover: FlexString?
        let cover_big: FlexString?
    }

    struct RawEpisode: Decodable {
        let id: FlexString?
        let episode_num: FlexString?
        let title: FlexString?
        let container_extension: FlexString?
        let season: FlexString?
        let info: Lossy<RawEpisodeInfo>?
    }

    struct RawSeriesInfo: Decodable {
        let name: FlexString?
        let plot: FlexString?
        let cast: FlexString?
        let genre: FlexString?
        let rating: FlexString?
        let releaseDate: FlexString?
        let cover: FlexString?
        let backdrop_path: Lossy<[FlexString]>?
        let episode_run_time: FlexString?
        let tmdb_id: FlexString?
        let tmdb: FlexString?
    }

    /// Providers send episodes as {"1": [...], "2": [...]} or as [[...], [...]].
    struct RawEpisodes: Decodable {
        let lists: [(String?, [Lossy<RawEpisode>])]

        init(from decoder: Decoder) throws {
            if let dict = try? [String: [Lossy<RawEpisode>]](from: decoder) {
                lists = dict.map { ($0.key, $0.value) }
            } else if let arr = try? [[Lossy<RawEpisode>]](from: decoder) {
                lists = arr.map { (nil, $0) }
            } else {
                lists = []
            }
        }
    }

    struct RawSeries: Decodable {
        let info: Lossy<RawSeriesInfo>?
        let episodes: RawEpisodes?
        let seasons: Lossy<[Lossy<RawSeason>]>?
    }

    public static func parseSeriesInfo(_ data: Data, seriesId: String, fallback: VodItem? = nil) -> SeriesInfo? {
        guard let root = try? JSONDecoder().decode(RawSeries.self, from: data) else { return nil }
        let i = root.info?.value
        var bySeason: [Int: [Episode]] = [:]
        for (key, list) in root.episodes?.lists ?? [] {
            for (n, r) in list.enumerated() {
                guard let e = r.value, let id = e.id?.value else { continue }
                let season = e.season?.value.flatMap { Int($0) } ?? key.flatMap { Int($0) } ?? 1
                let info = e.info?.value
                bySeason[season, default: []].append(Episode(
                    id: id,
                    season: season,
                    number: e.episode_num?.value.flatMap { Int($0) } ?? (n + 1),
                    title: e.title?.value ?? "Episode \(n + 1)",
                    ext: e.container_extension?.value?.lowercased(),
                    plot: info?.plot?.value,
                    duration: info?.duration_secs?.value.flatMap { Int($0) },
                    image: info?.movie_image?.value.flatMap { $0.hasPrefix("http") ? $0 : nil },
                    airDate: MediaLabels.date(info?.releasedate?.value ?? info?.air_date?.value),
                    videoTags: info?.video?.value.map { v in
                        [MediaLabels.resolution(width: v.width?.value.flatMap { Int($0) }, height: v.height?.value.flatMap { Int($0) }),
                         MediaLabels.videoCodec(v.codec_name?.value)].compactMap { $0 }
                    },
                    audio: info?.audio?.value.flatMap { a in
                        MediaLabels.audio(language: nil, codec: a.codec_name?.value, profile: a.profile?.value,
                                          channels: a.channels?.value.flatMap { Int($0) }, others: 0)
                    }
                ))
            }
        }
        for k in bySeason.keys { bySeason[k]?.sort { $0.number < $1.number } }
        var seasonInfo: [Int: SeasonInfo] = [:]
        for raw in root.seasons?.value ?? [] {
            guard let r = raw.value, let n = r.season_number?.value.flatMap({ Int($0) }) else { continue }
            let cover = (r.cover_big?.value ?? r.cover?.value).flatMap { $0.hasPrefix("http") ? $0 : nil }
            seasonInfo[n] = SeasonInfo(number: n, name: r.name?.value, poster: cover)
        }
        let cast = personList(i?.cast?.value, limit: 20)
        let year = i?.releaseDate?.value.map { String($0.prefix(4)) }.flatMap { y in y.allSatisfy(\.isNumber) && y.count == 4 ? y : nil }
        return SeriesInfo(
            seriesId: seriesId,
            name: i?.name?.value ?? fallback?.name ?? "Untitled",
            plot: i?.plot?.value,
            cast: i?.cast?.value,
            genre: i?.genre?.value,
            rating: rating(i?.rating?.value),
            releaseDate: i?.releaseDate?.value,
            poster: (i?.cover?.value ?? fallback?.poster).flatMap { $0.hasPrefix("http") ? $0 : nil },
            backdrop: i?.backdrop_path?.value?.compactMap(\.value).first { $0.hasPrefix("http") },
            seasons: bySeason.keys.sorted(),
            episodes: bySeason,
            years: year,
            runtimeMinutes: i?.episode_run_time?.value.flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil },
            people: cast.isEmpty ? nil : cast,
            seasonInfo: seasonInfo.isEmpty ? nil : seasonInfo,
            tmdbId: tmdbNumber(i?.tmdb_id?.value ?? i?.tmdb?.value)
        )
    }
}

// MARK: - Search words

public enum VodSearch {
    /// "Amélie (2001) 4K" -> " amelie 2001 4k ": lower case, no accents, words between single spaces,
    /// with a space at each end so "% word%" finds a word that starts with "word".
    public static func words(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
        var out = " "
        var lastSpace = true
        for ch in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(ch) {
                out.unicodeScalars.append(ch)
                lastSpace = false
            } else if !lastSpace {
                out.append(" ")
                lastSpace = true
            }
        }
        if !lastSpace { out.append(" ") }
        return out
    }

    /// The query's words, each of which must start a word in the title (same rule as channel search).
    public static func queryWords(_ q: String) -> [String] {
        words(q).split(separator: " ").map(String.init)
    }
}

extension SeriesInfo {
    /// The episode that follows [e] when watching straight through: the next one in its season, else the
    /// first of the next season. Specials (season 0) only lead to other specials. Nil at the end of the show.
    public func episode(after e: Episode) -> Episode? {
        if let next = (episodes[e.season] ?? []).filter({ $0.number > e.number }).min(by: { $0.number < $1.number }) {
            return next
        }
        guard e.season != 0, let season = seasons.filter({ $0 > e.season }).sorted().first else { return nil }
        return (episodes[season] ?? []).min(by: { $0.number < $1.number })
    }
}
