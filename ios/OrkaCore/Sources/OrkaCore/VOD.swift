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

    public var id: String { "\(kind.rawValue):\(itemId)" }

    /// False when iPhone/Mac can't play the file (MKV, AVI...). Those are shown but marked.
    public var playsOnApple: Bool { VodFormat.playsOnApple(ext) }

    public init(kind: ContentKind, itemId: String, name: String, categoryId: String, poster: String?,
                rating: Double?, year: Int?, added: Date?, ext: String?) {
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

    public var playsOnApple: Bool { VodFormat.playsOnApple(ext) }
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
            ext: d?.container_extension?.value?.lowercased() ?? fallback?.ext
        )
    }

    struct RawEpisodeInfo: Decodable {
        let plot: FlexString?
        let duration_secs: FlexString?
        let movie_image: FlexString?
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
                    image: info?.movie_image?.value.flatMap { $0.hasPrefix("http") ? $0 : nil }
                ))
            }
        }
        for k in bySeason.keys { bySeason[k]?.sort { $0.number < $1.number } }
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
            episodes: bySeason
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
