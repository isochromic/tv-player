import Foundation

// "Top this week" for Home's Movies and Shows slides. The provider only knows one fixed rating per
// title and when it was added, so what's popular this week comes from TMDB's trending list, kept to
// the titles the playlist actually has. Without a TMDB key (or offline) the slides use the playlist's
// highest-rated titles, reshuffled once a week. Android has the same rules in data/Trending.kt.

/// One title from TMDB's weekly trending list.
public struct TrendingTitle: Codable, Hashable, Sendable {
    public var title: String
    public var originalTitle: String?
    public var year: Int?
    /// TMDB's 0...10 average.
    public var rating: Double?
    /// 0 = most trending.
    public var rank: Int
    /// Wide picture (image.tmdb.org, 1280 wide) for the Spotlight background.
    public var backdrop: String?

    public init(title: String, originalTitle: String?, year: Int?, rating: Double?, rank: Int, backdrop: String? = nil) {
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.rating = rating
        self.rank = rank
        self.backdrop = backdrop
    }
}

public enum TMDB {
    /// Pages of 20 to read (60 titles per kind).
    public static let pages = 3
    public static let imageBase = "https://image.tmdb.org/t/p/w1280"

    /// A v4 "API Read Access Token" goes in a header; a v3 key goes in the address.
    public static func request(_ kind: ContentKind, page: Int, key: String) -> URLRequest? {
        apiRequest("trending/\(kind == .series ? "tv" : "movie")/week", query: [URLQueryItem(name: "page", value: String(page))], key: key)
    }

    static func apiRequest(_ path: String, query: [URLQueryItem], key: String) -> URLRequest? {
        let bearer = key.hasPrefix("eyJ")
        var c = URLComponents(string: "https://api.themoviedb.org/3/\(path)")
        var q = query
        if !bearer { q.append(URLQueryItem(name: "api_key", value: key)) }
        if !q.isEmpty { c?.queryItems = q }
        guard let url = c?.url else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if bearer { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return r
    }

    public static func fetchTrending(_ kind: ContentKind, key: String, session: URLSession = .shared) async throws -> [TrendingTitle] {
        var out: [TrendingTitle] = []
        for page in 1...pages {
            guard let req = request(kind, page: page, key: key) else { break }
            let (data, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                if page == 1 { throw URLError(.userAuthenticationRequired) }
                break
            }
            out += parseTrending(data, kind: kind, startRank: out.count)
        }
        return out
    }

    public static func parseTrending(_ data: Data, kind: ContentKind, startRank: Int = 0) -> [TrendingTitle] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]] else { return [] }
        var out: [TrendingTitle] = []
        for r in results {
            let tv = kind == .series
            guard let title = (r[tv ? "name" : "title"] as? String), !title.isEmpty else { continue }
            let original = r[tv ? "original_name" : "original_title"] as? String
            let date = r[tv ? "first_air_date" : "release_date"] as? String
            let year = date.flatMap { Int($0.prefix(4)) }
            let rating = (r["vote_average"] as? NSNumber)?.doubleValue
            let backdrop = (r["backdrop_path"] as? String).flatMap { $0.hasPrefix("/") ? imageBase + $0 : nil }
            out.append(TrendingTitle(title: title, originalTitle: original == title ? nil : original,
                                     year: year, rating: rating, rank: startRank + out.count, backdrop: backdrop))
        }
        return out
    }
}

public enum TitleMatch {
    static let noise: Set<String> = [
        "4k", "uhd", "fhd", "hd", "sd", "hdr", "hevc", "h264", "h265", "x264", "x265", "1080p", "720p", "2160p",
        "multi", "sub", "subs", "dub", "dubbed", "vostfr", "vo", "vf", "nf", "amzn", "web", "webrip", "bluray",
    ]

    /// "EN - The Batman (2022) [4K]" -> "the batman". Drops a short country/language tag in front,
    /// anything in brackets, a trailing year and quality words.
    public static func key(_ raw: String) -> String {
        var s = raw
        // Bracketed bits: (2022), [4K], {EN}.
        s = s.replacingOccurrences(of: #"[\(\[\{][^\)\]\}]*[\)\]\}]"#, with: " ", options: .regularExpression)
        // "|EN| Title", "EN - Title", "EN: Title", "4K-EN - Title" (short tag only).
        s = s.replacingOccurrences(of: #"^\s*\|[^|]{1,8}\|\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^\s*[A-Z0-9]{1,4}([\-|][A-Z0-9]{1,4})?\s*[-:|]\s+"#, with: "", options: .regularExpression)
        var words = VodSearch.words(s).split(separator: " ").map(String.init)
        words.removeAll { noise.contains($0) }
        if let last = words.last, last.count == 4, let y = Int(last), (1900...2100).contains(y), words.count > 1 {
            words.removeLast()
        }
        return words.joined(separator: " ")
    }

    /// A year in the provider's name, like "(2022)", when its year field is empty.
    public static func year(inName name: String) -> Int? {
        guard let r = name.range(of: #"(19|20)\d{2}"#, options: [.regularExpression, .backwards]) else { return nil }
        return Int(name[r])
    }

    /// Same title, and the years (when both are known) at most one apart.
    public static func matches(_ item: VodItem, _ t: TrendingTitle) -> Bool {
        let k = key(item.name)
        guard !k.isEmpty else { return false }
        let titleHit = k == key(t.title) || (t.originalTitle.map { k == key($0) } ?? false)
        guard titleHit else { return false }
        if let a = item.year ?? year(inName: item.name), let b = t.year { return abs(a - b) <= 1 }
        return true
    }

    /// Words to look a trending title up in the catalog with (the store's whole-word search).
    public static func searchQuery(_ t: TrendingTitle) -> String {
        key(t.title).split(separator: " ").prefix(4).joined(separator: " ")
    }
}

public enum FeaturedPicker {
    /// The playlist's own titles that are trending this week, highest rated first (TMDB's rating,
    /// then the trending order). `lookup` searches the catalog; at most one title per trending entry.
    public static func trending(_ titles: [TrendingTitle], lookup: (String) -> [VodItem]) -> [VodItem] {
        trendingMatches(titles, lookup: lookup).map(\.0)
    }

    /// Same, with the TMDB entry each title matched (for its backdrop and trending position).
    public static func trendingMatches(_ titles: [TrendingTitle], lookup: (String) -> [VodItem]) -> [(VodItem, TrendingTitle)] {
        var picked: [(VodItem, TrendingTitle)] = []
        var seen = Set<String>()
        for t in titles {
            let q = TitleMatch.searchQuery(t)
            guard !q.isEmpty else { continue }
            let hits = lookup(q).filter { TitleMatch.matches($0, t) && !seen.contains($0.id) }
            guard let best = hits.first(where: { $0.poster != nil }) ?? hits.first else { continue }
            seen.insert(best.id)
            picked.append((best, t))
        }
        picked.sort { a, b in
            let ra = a.1.rating ?? a.0.rating ?? 0, rb = b.1.rating ?? b.0.rating ?? 0
            return ra != rb ? ra > rb : a.1.rank < b.1.rank
        }
        return picked
    }

    /// The fallback: the best-rated titles, in an order that changes once a week (same all week).
    public static func weeklyShuffle(_ items: [VodItem], now: Date = Date()) -> [VodItem] {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)
        var rng = SplitMix64(seed: UInt64((c.yearForWeekOfYear ?? 0) * 100 + (c.weekOfYear ?? 0)))
        return items.shuffled(using: &rng)
    }
}

/// Small seeded random numbers, so the weekly order is the same every time it's worked out.
public struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
