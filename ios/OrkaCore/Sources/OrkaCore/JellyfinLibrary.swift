import Foundation

/// The grid view's order (Jellyfin servers).
public enum JellyfinSort: String, CaseIterable, Codable, Sendable {
    case added, name, released, rating, runtime, lastWatched, random

    public var title: String {
        switch self {
        case .added: return "Recently added"
        case .name: return "Name"
        case .released: return "Release date"
        case .rating: return "Rating"
        case .runtime: return "Runtime"
        case .lastWatched: return "Last watched"
        case .random: return "Random"
        }
    }

    /// The server's SortBy value. Shows count as "added" when a new episode arrives.
    public func sortBy(_ kind: ContentKind) -> String {
        switch self {
        case .added: return kind == .series ? "DateLastContentAdded,SortName" : "DateCreated,SortName"
        case .name: return "SortName"
        case .released: return "PremiereDate,ProductionYear,SortName"
        case .rating: return "CommunityRating,SortName"
        case .runtime: return "Runtime,SortName"
        case .lastWatched: return "DatePlayed,SortName"
        case .random: return "Random"
        }
    }

    /// Labels of the order switch: (ascending, descending).
    public var orderTitles: (ascending: String, descending: String) {
        switch self {
        case .name: return ("A to Z", "Z to A")
        case .rating: return ("Lowest first", "Highest first")
        case .runtime: return ("Shortest first", "Longest first")
        default: return ("Oldest first", "Newest first")
        }
    }

    /// The order a sort starts in when picked.
    public var startsDescending: Bool { self != .name }
}

/// Filters and order of the grid view. Genres, years and tags: a title matches when it has any
/// of the picked ones; the kinds combine (genre AND year AND tag).
public struct JellyfinLibraryQuery: Codable, Hashable, Sendable {
    public var genres: [String] = []
    public var years: [Int] = []
    public var tags: [String] = []
    public var sort: JellyfinSort = .added
    public var descending = true
    public var unwatched = false
    public var favorites = false
    public var downloaded = false

    public init() {}

    /// Anything narrowing the list (the order doesn't count).
    public var hasFilters: Bool {
        !genres.isEmpty || !years.isEmpty || !tags.isEmpty || unwatched || favorites || downloaded
    }

    public var isDefault: Bool { self == JellyfinLibraryQuery() }

    public var sortChanged: Bool { sort != .added || !descending }

    /// Query parameters for /Items (paging and user fields are added by the client).
    public func parameters(kind: ContentKind, downloadedIds: [String]) -> [String: String] {
        var q = [
            "IncludeItemTypes": kind == .series ? "Series" : "Movie",
            "SortBy": sort.sortBy(kind),
            "SortOrder": descending && sort != .random ? "Descending" : "Ascending",
        ]
        if !genres.isEmpty { q["Genres"] = genres.joined(separator: "|") }
        if !years.isEmpty { q["Years"] = years.map { String($0) }.joined(separator: ",") }
        if !tags.isEmpty { q["Tags"] = tags.joined(separator: "|") }
        var filters: [String] = []
        if unwatched { filters.append("IsUnplayed") }
        if favorites { filters.append("IsFavorite") }
        if !filters.isEmpty { q["Filters"] = filters.joined(separator: ",") }
        if downloaded { q["Ids"] = downloadedIds.joined(separator: ",") }
        return q
    }
}

/// What the server offers to filter by.
public struct JellyfinFilterOptions: Hashable, Sendable {
    public var genres: [String]
    public var years: [Int]
    public var tags: [String]

    public init(genres: [String] = [], years: [Int] = [], tags: [String] = []) {
        self.genres = genres
        self.years = years
        self.tags = tags
    }
}

/// What a poster in the grid shows in its corner, and its progress bar.
public enum JellyfinPosterMark: Equatable, Sendable {
    case none
    /// Not watched yet (movies).
    case unwatched
    /// Episodes left (shows).
    case episodesLeft(Int)
    /// Every episode watched (shows).
    case allWatched

    public static func of(_ entry: JellyfinEntry) -> JellyfinPosterMark {
        guard let u = entry.userData else { return .none }
        if entry.item.kind == .series {
            if let n = u.unplayedCount, n > 0 { return .episodesLeft(n) }
            return u.played ? .allWatched : .none
        }
        return u.played ? .none : .unwatched
    }

    /// 0...1 when partly watched, else nil.
    public static func progress(_ entry: JellyfinEntry) -> Double? {
        guard let u = entry.userData, !u.played else { return nil }
        var share: Double?
        if let pct = u.playedPercentage { share = pct / 100 }
        if share == nil, u.position > 0, let d = entry.duration, d > 0 { share = u.position / d }
        guard let s = share, s > 0.01, s < 0.99 else { return nil }
        return s
    }
}
