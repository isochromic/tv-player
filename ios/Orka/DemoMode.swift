#if DEBUG
import Foundation
import OrkaCore

/// Debug builds only (compiled out of release builds). Launch arguments that let
/// .github/workflows/screenshots.yml set the app up with a free playlist and arrange a screen:
///
///   -orkaDemoM3U <link>         playlist to add on a fresh install
///   -orkaKeepGroups A,B         groups to keep shown (the rest are hidden)
///   -orkaFavorites N            mark N channels as favorites
///   -orkaRecents N              fill "Recently watched" with N channels
///   -orkaTeams "NFL:Name|NBA:Name"
///   -orkaTab home|guide|sports|favorites|search
///   -orkaGuideGroup <name>      group shown in the Guide
///   -orkaSearch <text>          Search tab query
///   -orkaSettings 1             open Settings
///   -orkaFeaturedStyle spotlight|compact   look of the featured slider on Home
///   -orkaFeaturedKinds sports,live           what the slider mixes
///   -orkaJellyfin <address|user|password>    add this Jellyfin server (Jellyfin's public demo server)
///   -orkaTitle movies|shows     open the page of a movie/show that has title art and cast photos
///   -orkaTitleRank <n>          the nth fullest page instead of the first (0 = first; horror is left out)
///
/// When everything is loaded it writes tmp/orka_demo_ready, which the script waits for.
@MainActor
enum DemoMode {
    private static func value(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// Before the app loads anything: add the demo playlist on a fresh install.
    static func prepare(_ model: AppModel) async {
        if let spec = value("-orkaJellyfin")?.split(separator: "|", omittingEmptySubsequences: false).map(String.init),
           spec.count == 3, !model.playlists.contains(where: \.isJellyfin) {
            let error = await model.addJellyfinServer(name: "Demo", server: spec[0], username: spec[1], password: spec[2])
            print("OrkaDemo: Jellyfin added: \(error ?? "ok")")
        }
        guard model.playlists.isEmpty, let link = value("-orkaDemoM3U") else { return }
        let error = await model.addM3UPlaylist(name: "Free-TV", link: link, guideLink: "")
        print("OrkaDemo: playlist added: \(error ?? "ok")")
    }

    /// After the app has started: arrange what's on screen.
    static func arrange(_ model: AppModel) async {
        let marker = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("orka_demo_ready")
        try? FileManager.default.removeItem(at: marker)
        defer { try? "ready".write(to: marker, atomically: true, encoding: .utf8) }
        guard !model.playlists.isEmpty else { return } // the welcome screen
        if let kind = value("-orkaTitle") {
            await openTitle(model, kind: kind == "shows" ? .series : .movies)
            return
        }

        var waited = 0.0
        while model.allChannelCount == 0 && waited < 90 {
            try? await Task.sleep(for: .milliseconds(250))
            waited += 0.25
        }

        // Only the groups to keep (this also decides which guide files get downloaded).
        var changedGroups = false
        if let keep = value("-orkaKeepGroups")?.split(separator: ",").map({ String($0).trimmingCharacters(in: .whitespaces) }),
           model.hiddenGroups.isEmpty {
            let hide = model.groupsWithChannels.filter { !keep.contains($0.name) }.map(\.id)
            if !hide.isEmpty {
                model.setGroups(hide, visible: false)
                changedGroups = true
            }
        }
        let visibleGroups = model.groupsWithChannels.filter { model.isGroupVisible($0.id) }
        if model.favorites.isEmpty, let n = Int(value("-orkaFavorites") ?? ""), n > 0 {
            let picks = visibleGroups.flatMap { g in model.channels(inGroup: g.id).filter { $0.logo != nil }.prefix(2) }.prefix(n)
            for ch in picks { model.toggleFavorite(ch) }
        }
        if model.recents.isEmpty, let n = Int(value("-orkaRecents") ?? ""), n > 0 {
            let picks = visibleGroups.flatMap { g in model.channels(inGroup: g.id).filter { $0.logo != nil }.dropFirst(2).prefix(2) }.prefix(n)
            model.demoSetRecents(Array(picks))
        }
        if let spec = value("-orkaTeams") {
            for part in spec.split(separator: "|") {
                let pieces = part.split(separator: ":", maxSplits: 1).map(String.init)
                guard pieces.count == 2, let league = League(rawValue: pieces[0]) else { continue }
                await model.loadTeams(league)
                if let team = model.teams[league]?.first(where: { $0.displayName == pieces[1] }), !model.isFavoriteTeam(team) {
                    model.toggleTeam(team)
                }
            }
        }

        switch value("-orkaTab") {
        case "guide": model.tab = .guide
        case "sports": model.tab = .sports
        case "favorites": model.tab = .favorites
        case "movies": model.tab = .movies
        case "shows": model.tab = .shows
        case "search": model.tab = .search
        case "home": model.tab = .home
        default: break
        }
        if let g = value("-orkaGuideGroup"), let c = model.groupsWithChannels.first(where: { $0.name == g }) { model.guideGroup = c.id }
        if let q = value("-orkaSearch") { model.searchQuery = q }
        if value("-orkaSettings") != nil { model.showSettings = true }
        if let style = value("-orkaFeaturedStyle").flatMap(FeaturedStyle.init(rawValue:)) {
            var f = model.featured
            f.style = style
            model.setFeatured(f)
        }
        if let kinds = value("-orkaFeaturedKinds") {
            var f = model.featured
            let list = kinds.split(separator: ",").compactMap { FeaturedKind(rawValue: String($0)) }
            if !list.isEmpty { f.kinds = list }
            model.setFeatured(f)
        }

        if model.active?.isM3U == true {
            if changedGroups { model.reloadGuide() }
            var g = 0.0
            while model.guideUpdated == nil && g < 150 {
                try? await Task.sleep(for: .milliseconds(500))
                g += 0.5
            }
            print("OrkaDemo: guide has \(model.guideChannelCount) channels")
        }
        try? await Task.sleep(for: .seconds(2))
    }

    /// The title with the fullest page: title art, wide picture, most people with a photo.
    private static func openTitle(_ model: AppModel, kind: ContentKind) async {
        guard let p = model.vodSource, p.isJellyfin else { return }
        model.tab = kind == .series ? .shows : .movies
        let client = model.vod.jellyfin
        let items = (try? await client.topRated(p, kind: kind)) ?? []
        var scored: [(VodItem, Int)] = []
        for item in items.prefix(30) {
            let logo: String?, backdrop: String?, people: [Person], genre: String?
            if kind == .series {
                guard let (info, _) = try? await client.seriesInfo(p, item: item) else { continue }
                (logo, backdrop, people, genre) = (info.logo, info.backdrop, info.people ?? [], info.genre)
            } else {
                guard let (info, _) = try? await client.movieInfo(p, item: item) else { continue }
                (logo, backdrop, people, genre) = (info.logo, info.backdrop, info.people ?? [], info.genre)
            }
            if genre?.contains("Horror") == true { continue }
            let score = (logo == nil ? 0 : 1000) + (backdrop == nil ? 0 : 500) + people.filter { $0.image != nil }.count
            print("OrkaDemo: \(item.name): \(score)")
            scored.append((item, score))
        }
        scored.sort { $0.1 > $1.1 }
        let rank = Int(value("-orkaTitleRank") ?? "") ?? 0
        model.demoTitle = scored.indices.contains(rank) ? scored[rank].0 : scored.first?.0
        try? await Task.sleep(for: .seconds(8))
    }
}
#endif
