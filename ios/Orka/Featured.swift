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
        case .series: return "Shows"
        case .movies: return "Movies"
        }
    }

    var note: String {
        switch self {
        case .sports: return "Live and upcoming games"
        case .live: return "What's on now in your groups"
        case .series: return "Top this week, once Shows has been opened"
        case .movies: return "Top this week, once Movies has been opened"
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

    /// Movies and Shows come from the saved catalog (downloaded when Movies/Shows is first opened).
    var isAvailable: Bool { true }

    var contentKind: ContentKind? {
        switch self {
        case .movies: return .movies
        case .series: return .series
        default: return nil
        }
    }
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
    /// What the slides show; several kinds are mixed (taking turns). Saved by older builds as one `kind`.
    var kinds: [FeaturedKind] = [.sports]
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
        if let list = try? c.decodeIfPresent([FeaturedKind].self, forKey: .kinds), !list.isEmpty {
            kinds = list
        } else if let old = try? LegacyKind(from: decoder).kind {
            kinds = [old]
        }
        style = (try? c.decodeIfPresent(FeaturedStyle.self, forKey: .style)) ?? .spotlight
        slides = try c.decodeIfPresent(Int.self, forKey: .slides) ?? 6
        autoAdvance = try c.decodeIfPresent(Bool.self, forKey: .autoAdvance) ?? true
        leagues = try c.decodeIfPresent([String].self, forKey: .leagues)
        includeUpcoming = try c.decodeIfPresent(Bool.self, forKey: .includeUpcoming) ?? true
        onlyWithChannel = try c.decodeIfPresent(Bool.self, forKey: .onlyWithChannel) ?? true
        favoritesFirst = try c.decodeIfPresent(Bool.self, forKey: .favoritesFirst) ?? true
        onlyWithGuide = try c.decodeIfPresent(Bool.self, forKey: .onlyWithGuide) ?? true
    }

    /// Settings saved before several kinds could be picked.
    private struct LegacyKind: Decodable { var kind: FeaturedKind? }

    var leagueSet: Set<League>? {
        guard let leagues else { return nil }
        return Set(leagues.compactMap { League(rawValue: $0) })
    }
}

enum FeaturedItem: Identifiable, Hashable {
    case game(Game)
    case channel(Channel)
    case vod(VodItem)

    var id: String {
        switch self {
        case .game(let g): return "g-" + g.id
        case .channel(let c): return "c-" + c.id
        case .vod(let v): return "v-" + v.id
        }
    }
}

extension AppModel {
    /// The picked kinds that work today, in menu order. Series and Movies fall back to Sports until they can be synced.
    var featuredKindsInUse: [FeaturedKind] {
        let on = FeaturedKind.allCases.filter { featured.kinds.contains($0) && $0.isAvailable }
        return on.isEmpty ? [.sports] : on
    }

    /// "Sports", or "Sports & Live TV" when several are mixed.
    var featuredKindsTitle: String { featuredKindsInUse.map(\.title).joined(separator: " & ") }

    /// True while the first scores are still loading, so Home can hold the space instead of jumping.
    var featuredLoading: Bool {
        featured.enabled && featuredKindsInUse.contains(.sports) && sportsUpdated == nil
    }

    func featuredItems(now: Date = Date()) -> [FeaturedItem] {
        guard featured.enabled else { return [] }
        let lists: [[FeaturedItem]] = featuredKindsInUse.map { kind in
            switch kind {
            case .live: return featuredChannels(now: now).map { .channel($0) }
            case .movies, .series: return featuredVod(kind.contentKind ?? .movies).map { .vod($0) }
            default: return featuredGames(now: now).map { .game($0) }
            }
        }
        // Several kinds take turns: game, channel, game, channel… then whatever is left.
        var out: [FeaturedItem] = []
        var i = 0
        while out.count < featured.slides && lists.contains(where: { i < $0.count }) {
            for list in lists where i < list.count && out.count < featured.slides { out.append(list[i]) }
            i += 1
        }
        return out
    }

    /// Your teams first, then live games from your leagues, then the next day's games, then later ones
    /// (so the slider isn't empty on a quiet morning).
    func featuredGames(now: Date = Date()) -> [Game] {
        let leagues = featured.leagueSet
        let mine = favoriteTeams
        let all = games.values.flatMap { $0 }.filter { g in
            guard g.state != .post else { return false }
            guard g.involves(mine) || leagues == nil || leagues!.contains(g.league) else { return false }
            return g.state == .live || (featured.includeUpcoming && g.start.timeIntervalSince1970 > 0)
        }
        var list = all
        if featured.onlyWithChannel, matcher != nil {
            let withChannel = all.filter { !channels(for: $0).isEmpty }
            // Nothing in your playlist carries any of them: show the games anyway rather than nothing.
            if !withChannel.isEmpty { list = withChannel }
        }
        let ordered = sorted(list)
        func soon(_ g: Game) -> Bool { g.start.timeIntervalSince(now) < 24 * 3600 }
        let live = ordered.filter { $0.state == .live }
        let pre = ordered.filter { $0.state == .pre }
        let groups: [[Game]] = [
            live.filter { $0.involves(mine) },
            live.filter { !$0.involves(mine) },
            pre.filter { soon($0) && $0.involves(mine) },
            pre.filter { soon($0) && !$0.involves(mine) },
            pre.filter { !soon($0) && $0.involves(mine) },
            pre.filter { !soon($0) && !$0.involves(mine) },
        ]
        return Array(groups.flatMap { $0 }.prefix(featured.slides))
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
        featured.enabled ? "\(featuredKindsTitle) · \(featured.style.title)" : "Off"
    }
}

extension AppModel {
    /// Movies or Shows slides: this week's trending titles the playlist has, best rated first
    /// (TMDB), topped up with its best-rated titles reshuffled weekly; movies the iPhone can play first.
    /// From the saved catalog only. Empty until that catalog exists; Home loads it a moment after launch.
    func featuredVod(_ kind: ContentKind) -> [VodItem] {
        let list = visibleVodItems(vod.top[kind] ?? []).filter { $0.poster != nil }
        let playable = list.filter { kind == .series || $0.playsOnApple }
        return Array((playable.isEmpty ? list : playable).prefix(featured.slides))
    }
}
