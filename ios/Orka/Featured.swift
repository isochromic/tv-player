import Foundation
import OrkaCore

/// What the slider at the top of Home shows (Settings > Home > Featured).
enum FeaturedKind: String, Codable, CaseIterable, Identifiable {
    case sports, live, series, movies
    var id: String { rawValue }

    var title: String {
        switch self {
        case .sports: return "Sports"
        case .live: return "Live TV"
        case .series: return "Series"
        case .movies: return "Movies"
        }
    }

    var note: String {
        switch self {
        case .sports: return "Live and upcoming games"
        case .live: return "What's on now in your groups"
        case .series: return "Coming when Series sync arrives"
        case .movies: return "Coming when Movies sync arrives"
        }
    }

    var symbol: String {
        switch self {
        case .sports: return "sportscourt.fill"
        case .live: return "tv.fill"
        case .series: return "square.stack.fill"
        case .movies: return "film.fill"
        }
    }

    /// Series and Movies need their own (manual) sync first, which doesn't exist yet.
    var isAvailable: Bool { self == .sports || self == .live }
}

enum FeaturedStyle: String, Codable, CaseIterable, Identifiable {
    /// Big, full width, behind the "Home" title.
    case spotlight
    /// Smaller cards with the next one peeking in.
    case compact
    var id: String { rawValue }

    var title: String { self == .spotlight ? "Spotlight" : "Compact" }
    var note: String { self == .spotlight ? "Big, behind the title" : "Smaller cards, more Home" }
}

struct FeaturedSettings: Codable, Equatable {
    var enabled = true
    var kind: FeaturedKind = .sports
    var style: FeaturedStyle = .spotlight
    var slides = 6
    var autoAdvance = true
    // Sports
    /// League raw values; nil = every league.
    var leagues: [String]? = nil
    var includeUpcoming = true
    var onlyWithChannel = true
    // Live TV
    var favoritesFirst = true
    var onlyWithGuide = true

    static let slideRange = 3...10
    static let advanceSeconds: Double = 8

    init() {}

    // Missing keys keep their defaults, so settings saved by an older build still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        kind = (try? c.decodeIfPresent(FeaturedKind.self, forKey: .kind)) ?? .sports
        style = (try? c.decodeIfPresent(FeaturedStyle.self, forKey: .style)) ?? .spotlight
        slides = try c.decodeIfPresent(Int.self, forKey: .slides) ?? 6
        autoAdvance = try c.decodeIfPresent(Bool.self, forKey: .autoAdvance) ?? true
        leagues = try c.decodeIfPresent([String].self, forKey: .leagues)
        includeUpcoming = try c.decodeIfPresent(Bool.self, forKey: .includeUpcoming) ?? true
        onlyWithChannel = try c.decodeIfPresent(Bool.self, forKey: .onlyWithChannel) ?? true
        favoritesFirst = try c.decodeIfPresent(Bool.self, forKey: .favoritesFirst) ?? true
        onlyWithGuide = try c.decodeIfPresent(Bool.self, forKey: .onlyWithGuide) ?? true
    }

    var leagueSet: Set<League>? {
        guard let leagues else { return nil }
        return Set(leagues.compactMap { League(rawValue: $0) })
    }
}

enum FeaturedItem: Identifiable, Hashable {
    case game(Game)
    case channel(Channel)

    var id: String {
        switch self {
        case .game(let g): return "g-" + g.id
        case .channel(let c): return "c-" + c.id
        }
    }
}

extension AppModel {
    /// Series and Movies fall back to Sports until they can be synced.
    var featuredKindInUse: FeaturedKind { featured.kind.isAvailable ? featured.kind : .sports }

    /// True while the first scores are still loading, so Home can hold the space instead of jumping.
    var featuredLoading: Bool {
        featured.enabled && featuredKindInUse == .sports && sportsUpdated == nil
    }

    func featuredItems(now: Date = Date()) -> [FeaturedItem] {
        guard featured.enabled else { return [] }
        switch featuredKindInUse {
        case .live: return featuredChannels(now: now).map { .channel($0) }
        default: return featuredGames(now: now).map { .game($0) }
        }
    }

    /// Your teams first, then live games from your leagues, then what starts in the next 24 hours.
    func featuredGames(now: Date = Date()) -> [Game] {
        let leagues = featured.leagueSet
        let mine = favoriteTeams
        var list = games.values.flatMap { $0 }.filter { g in
            g.involves(mine) || leagues == nil || leagues!.contains(g.league)
        }
        list = list.filter { g in
            switch g.state {
            case .live: return true
            case .post: return false
            case .pre:
                guard featured.includeUpcoming, g.start.timeIntervalSince1970 > 0 else { return false }
                return g.start.timeIntervalSince(now) < 24 * 3600
            }
        }
        if featured.onlyWithChannel, matcher != nil {
            list = list.filter { !channels(for: $0).isEmpty }
        }
        let ordered = sorted(list)
        let my = ordered.filter { $0.involves(mine) }
        let others = ordered.filter { !$0.involves(mine) }
        let othersLive = others.filter { $0.state == .live }
        let othersLater = others.filter { $0.state != .live }
        return Array((my + othersLive + othersLater).prefix(featured.slides))
    }

    /// Channels the Live TV slides can use, before checking the guide.
    func featuredChannelPool() -> [Channel] {
        let groups = featuredGroupIDs.filter { isGroupVisible($0) }
        var pool: [Channel]
        if groups.isEmpty {
            pool = favorites
        } else {
            let set = Set(groups)
            pool = visibleChannels.filter { set.contains($0.categoryId) }
        }
        if featured.favoritesFirst && !groups.isEmpty {
            pool = pool.filter { isFavorite($0) } + pool.filter { !isFavorite($0) }
        }
        // Only the first few get a guide lookup, so a big group never floods the provider.
        return Array(pool.prefix(max(featured.slides * 3, 12)))
    }

    func featuredChannels(now: Date = Date()) -> [Channel] {
        let pool = featuredChannelPool()
        if featured.onlyWithGuide {
            let on = pool.filter { nowNext($0, at: now).now != nil }
            if !on.isEmpty { return Array(on.prefix(featured.slides)) }
        }
        return Array(pool.prefix(featured.slides))
    }

    /// One line for Settings: "Sports · Spotlight" or "Off".
    var featuredSummary: String {
        featured.enabled ? "\(featuredKindInUse.title) · \(featured.style.title)" : "Off"
    }
}
