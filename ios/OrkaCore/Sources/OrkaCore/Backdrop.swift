import Foundation

// Sharper background pictures (Alex, Dec 2026). The addresses kept in the title details ask for 1280 pixels;
// the full-width pictures are asked for at the size the screen needs.

public enum BackdropURL {
    /// The same picture at about `width` pixels: Jellyfin resizes to `maxWidth` (never enlarging), TMDB has fixed
    /// sizes with "original" (up to 3840) above 1280. Any other address (an IPTV provider's own) stays as it is.
    public static func sized(_ address: String, width: Int) -> String {
        if isTMDB(address) {
            let size = width > 1280 ? "original" : "w1280"
            return address.replacingOccurrences(of: #"/t/p/[^/]+/"#, with: "/t/p/\(size)/", options: .regularExpression)
        }
        if address.contains("/Images/Backdrop") {
            return resized(address, width: width)
        }
        return address
    }

    /// A Jellyfin poster at about `width` pixels, for large tiles. Any other address stays as it is.
    public static func poster(_ address: String, width: Int) -> String {
        address.contains("/Images/Primary") ? resized(address, width: width) : address
    }

    private static func resized(_ address: String, width: Int) -> String {
        address.replacingOccurrences(of: #"([?&])maxWidth=\d+"#, with: "$1maxWidth=\(width)", options: .regularExpression)
    }

    public static func isTMDB(_ address: String?) -> Bool {
        guard let address, let host = URL(string: address)?.host?.lowercased() else { return false }
        return host == "image.tmdb.org" || host == "www.themoviedb.org"
    }
}

/// The wide picture of an IPTV title, looked up on TMDB (the provider's own is often small or missing).
extension TMDB {
    /// By TMDB's own number when the provider sends it, else by title and year.
    public static func fetchBackdrop(_ item: VodItem, tmdbId: Int?, year: Int?, key: String,
                                     session: URLSession = .shared) async -> String? {
        if let tmdbId, let req = titleRequest(item.kind, id: tmdbId, key: key),
           let data = await body(req, session), let found = parseTitleBackdrop(data) { return found }
        var dated = item
        dated.year = item.year ?? TitleMatch.year(inName: item.name) ?? year
        let title = TitleMatch.key(item.name)
        guard !title.isEmpty, let req = searchRequest(item.kind, title: title, key: key),
              let data = await body(req, session) else { return nil }
        return pickBackdrop(dated, from: parseTrending(data, kind: item.kind))
    }

    /// Only a title that surely is this one: the same name and year; without a year, only when just one has that name.
    static func pickBackdrop(_ item: VodItem, from found: [TrendingTitle]) -> String? {
        let hits = found.filter { TitleMatch.matches(item, $0) }
        if item.year == nil, hits.count != 1 { return nil }
        // The exact year first (matching allows one year off).
        return (hits.first { $0.year == item.year && $0.backdrop != nil } ?? hits.first { $0.backdrop != nil })?.backdrop
    }

    static func searchRequest(_ kind: ContentKind, title: String, key: String) -> URLRequest? {
        apiRequest("search/\(kind == .series ? "tv" : "movie")", query: [URLQueryItem(name: "query", value: title)], key: key)
    }

    static func titleRequest(_ kind: ContentKind, id: Int, key: String) -> URLRequest? {
        apiRequest("\(kind == .series ? "tv" : "movie")/\(id)", query: [], key: key)
    }

    static func parseTitleBackdrop(_ data: Data) -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = o["backdrop_path"] as? String, path.hasPrefix("/") else { return nil }
        return imageBase + path
    }

    private static func body(_ request: URLRequest, _ session: URLSession) async -> Data? {
        guard let (data, resp) = try? await session.data(for: request),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
