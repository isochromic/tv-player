import Foundation
import Observation
import OrkaCore

/// Movies and Series state. Creating it does nothing: no disk, no network. The saved catalog is
/// opened only when Movies/Series or Settings > Library asks for it, and the full catalog sync
/// runs only when started from there, in a low-priority background task.
@MainActor
@Observable
final class VodModel {
    @ObservationIgnored private let client = XtreamClient()
    /// Jellyfin servers: Movies and Shows come straight from the server (no catalog download).
    @ObservationIgnored let jellyfin = JellyfinClient(device: JellyfinDevice.current)
    /// Offline copies of Jellyfin titles (nothing is read until something asks).
    let downloads = DownloadManager()
    @ObservationIgnored private var store: VodStore?
    @ObservationIgnored private var storeFor: String?
    @ObservationIgnored private var tasks: [ContentKind: Task<Void, Never>] = [:]
    /// Holds the sync back while a stream starts.
    @ObservationIgnored let gate = VodPauseGate()

    private(set) var states: [ContentKind: SyncState] = [:]
    private(set) var progress: [ContentKind: VodSyncProgress] = [:]
    private(set) var summaries: [ContentKind: VodStore.Summary] = [:]

    static let kinds: [ContentKind] = [.movies, .series]

    /// Shown to the user as "Shows".
    static func title(_ kind: ContentKind) -> String { kind == .series ? "Shows" : "Movies" }

    func isSyncing(_ kind: ContentKind) -> Bool { states[kind] == .syncing }

    func hasFailed(_ kind: ContentKind) -> Bool {
        if case .failed = states[kind] { return true }
        return false
    }

    /// Opens the playlist's saved catalog (cheap) the first time something needs it.
    private func openStore(_ p: Playlist) -> VodStore? {
        if storeFor == p.id, let store { return store }
        store = try? VodStore(playlistId: p.id)
        storeFor = p.id
        return store
    }

    /// Reads how many titles are saved and when, for Settings > Library.
    func loadSummaries(for p: Playlist?) {
        guard let p, p.isXtream, let store = openStore(p) else { summaries = [:]; return }
        let id = p.id
        Task.detached(priority: .utility) { [weak self] in
            var out: [ContentKind: VodStore.Summary] = [:]
            for k in [ContentKind.movies, .series] { out[k] = store.summary(k) }
            await self?.setSummaries(out, playlistId: id)
        }
    }

    private func setSummaries(_ s: [ContentKind: VodStore.Summary], playlistId: String) {
        guard storeFor == playlistId else { return }
        summaries = s
    }

    /// Downloads the full catalog in the background. Live TV and playback always come first.
    func sync(_ kind: ContentKind, playlist p: Playlist?) {
        guard let p, p.isXtream, !isSyncing(kind), let store = openStore(p) else { return }
        states[kind] = .syncing
        progress[kind] = VodSyncProgress(kind: kind, step: .categories)
        let client = self.client
        let gate = self.gate
        let id = p.id
        tasks[kind] = Task.detached(priority: .utility) { [weak self] in
            do {
                let count = try await VodSync.run(client: client, playlist: p, kind: kind, store: store, gate: gate) { prog in
                    Task { @MainActor [weak self] in self?.update(prog, playlistId: id) }
                }
                await self?.finish(kind, playlistId: id, error: nil, count: count)
            } catch is CancellationError {
                await self?.finish(kind, playlistId: id, error: nil, count: nil)
            } catch {
                await self?.finish(kind, playlistId: id, error: error, count: nil)
            }
        }
    }

    func cancel(_ kind: ContentKind) {
        tasks[kind]?.cancel()
    }

    private func update(_ p: VodSyncProgress, playlistId: String) {
        guard storeFor == playlistId, states[p.kind] == .syncing else { return }
        progress[p.kind] = p
    }

    private func finish(_ kind: ContentKind, playlistId: String, error: Error?, count: Int?) {
        tasks[kind] = nil
        guard storeFor == playlistId else { return }
        progress[kind] = nil
        if let error {
            states[kind] = .failed(Self.friendly(error))
        } else {
            states[kind] = .idle
        }
        if let store {
            summaries[kind] = store.summary(kind)
            if error == nil {
                recent[kind] = store.recentlyAdded(kind)
                // Home's slides pick again from the new catalog (TMDB's list stays cached).
                if top[kind] != nil, let id = storeFor, let p = activePlaylist?(), p.id == id {
                    top[kind] = nil
                    loadTopForHome(kind, playlist: p)
                }
                // Shelves reload from the full catalog next time they show.
                shelves = shelves.filter { !$0.key.hasPrefix(kind.rawValue + ":") }
            }
        }
    }

    /// Call when playback starts: the sync waits a few seconds so the stream gets the bandwidth.
    func pauseForPlayback() {
        guard !tasks.isEmpty else { return }
        let gate = self.gate
        Task { await gate.pause(for: 12) }
    }

    /// The active playlist changed: stop any sync and forget the open catalog.
    func reset() {
        for t in tasks.values { t.cancel() }
        tasks.removeAll()
        states.removeAll()
        progress.removeAll()
        summaries.removeAll()
        categories.removeAll()
        shelves.removeAll()
        recent.removeAll()
        top.removeAll()
        trendRank.removeAll()
        backdrops.removeAll()
        topLoading.removeAll()
        categoriesError.removeAll()
        shelfLoading.removeAll()
        openedAt.removeAll()
        movieInfos.removeAll()
        seriesInfos.removeAll()
        resumes.removeAll()
        resumesFor = nil
        serverFavorites.removeAll()
        jellyfinFor = nil
        homeResumesAt = nil
        store = nil
        storeFor = nil
    }

    func removePlaylist(_ id: String) {
        if storeFor == id { reset() }
        VodStore.remove(playlistId: id)
        UserDefaults.standard.removeObject(forKey: "vod_resume_\(id)")
        UserDefaults.standard.removeObject(forKey: Self.shuffleKey(id))
        downloads.deleteAll(playlistId: id)
        UserDefaults.standard.removeObject(forKey: Self.otherLibrariesKey(id))
        if otherLibrariesFor == id { otherLibraries = []; otherLibrariesFor = nil }
    }

    // MARK: Browsing (only once Movies or Shows is opened)

    private(set) var categories: [ContentKind: [ChannelCategory]] = [:]
    private(set) var shelves: [String: [VodItem]] = [:]
    private(set) var recent: [ContentKind: [VodItem]] = [:]
    private(set) var categoriesError: [ContentKind: String] = [:]
    @ObservationIgnored private var shelfLoading = Set<String>()
    @ObservationIgnored private var openedAt: [ContentKind: Date] = [:]
    @ObservationIgnored private var movieInfos: [String: MovieInfo] = [:]
    @ObservationIgnored private var seriesInfos: [String: SeriesInfo] = [:]

    static func shelfKey(_ kind: ContentKind, _ category: String) -> String { "\(kind.rawValue):\(category)" }

    /// Home's Movies/Shows slides: read Recently added from the saved catalog (disk only, never the
    /// network, never a sync). Called by Home a few seconds after it appears.
    func loadRecentForHome(_ kind: ContentKind, playlist p: Playlist?) {
        guard let p, !p.isM3U, recent[kind] == nil else { return }
        if p.isJellyfin {
            jellyfinFor = p.id
            let client = jellyfin
            Task { [weak self] in
                let items = (try? await client.recentlyAdded(p, kind: kind)) ?? []
                self?.setRecent(kind, items, categories: [], playlistId: p.id)
            }
            return
        }
        guard let store = openStore(p) else { return }
        let id = p.id
        Task.detached(priority: .utility) { [weak self] in
            let items = store.recentlyAdded(kind)
            let cats = store.categories(kind)
            await self?.setRecent(kind, items, categories: cats, playlistId: id)
        }
    }

    private func setRecent(_ kind: ContentKind, _ items: [VodItem], categories cats: [ChannelCategory], playlistId: String) {
        guard current == playlistId, recent[kind] == nil else { return }
        recent[kind] = items
        // Category names let hidden countries apply to the slides too.
        if categories[kind] == nil, !cats.isEmpty { categories[kind] = cats }
    }

    // MARK: Featured "Top this week"

    /// Home's Movies/Shows slides: the playlist's titles that are trending on TMDB this week, best
    /// rated first, topped up with its own best-rated titles (reshuffled weekly). Without a TMDB key
    /// or offline, only the latter. Reads the saved catalog; the only network call is TMDB's list,
    /// at most once a day per kind.
    private(set) var top: [ContentKind: [VodItem]] = [:]
    /// Set by AppModel, so a finished sync can refresh Home's slides.
    @ObservationIgnored var activePlaylist: (() -> Playlist?)?
    @ObservationIgnored private var topLoading = Set<ContentKind>()

    static var tmdbKey: String? {
        let k = (Bundle.main.object(forInfoDictionaryKey: "TMDBKey") as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        return k.isEmpty || k.hasPrefix("$(") ? nil : k
    }

    private struct TrendingCache: Codable {
        var fetched: Date
        var titles: [TrendingTitle]
    }

    func loadTopForHome(_ kind: ContentKind, playlist p: Playlist?) {
        guard let p, !p.isM3U, top[kind] == nil, !topLoading.contains(kind) else { return }
        if p.isJellyfin {
            // The server's own best-rated titles, reshuffled weekly (no TMDB matching needed).
            topLoading.insert(kind)
            jellyfinFor = p.id
            let client = jellyfin
            Task { [weak self] in
                let rated = (try? await client.topRated(p, kind: kind, limit: 60)) ?? []
                self?.setTop(kind, Array(FeaturedPicker.weeklyShuffle(rated).prefix(40)), ranks: [:], backdrops: [:],
                             categories: [], playlistId: p.id)
            }
            return
        }
        guard let store = openStore(p) else { return }
        topLoading.insert(kind)
        let id = p.id
        let cacheKey = "tmdb_trending_\(kind.rawValue)"
        let cached = UserDefaults.standard.data(forKey: cacheKey).flatMap { try? JSONDecoder().decode(TrendingCache.self, from: $0) }
        let key = Self.tmdbKey
        Task.detached(priority: .utility) { [weak self] in
            var titles = cached?.titles ?? []
            let stale = cached.map { Date().timeIntervalSince($0.fetched) > 24 * 3600 } ?? true
            if stale, let key, let fresh = try? await TMDB.fetchTrending(kind, key: key), !fresh.isEmpty {
                titles = fresh
                if let data = try? JSONEncoder().encode(TrendingCache(fetched: Date(), titles: fresh)) {
                    UserDefaults.standard.set(data, forKey: cacheKey)
                }
            }
            let matches = FeaturedPicker.trendingMatches(titles) { store.search(kind, $0, limit: 30) }
            let trending = matches.map(\.0)
            let seen = Set(trending.map(\.id))
            // "#1 this week" = place among the playlist's own trending titles, in TMDB's order.
            var ranks: [String: Int] = [:]
            for (i, m) in matches.sorted(by: { $0.1.rank < $1.1.rank }).enumerated() { ranks[m.0.id] = i + 1 }
            var backdrops: [String: String] = [:]
            for m in matches { if let b = m.1.backdrop { backdrops[m.0.id] = b } }
            let fallback = FeaturedPicker.weeklyShuffle(store.topRated(kind)).filter { !seen.contains($0.id) }
            let cats = store.categories(kind)
            await self?.setTop(kind, Array((trending + fallback).prefix(40)), ranks: ranks, backdrops: backdrops,
                               categories: cats, playlistId: id)
        }
    }

    private func setTop(_ kind: ContentKind, _ items: [VodItem], ranks: [String: Int], backdrops new: [String: String],
                        categories cats: [ChannelCategory], playlistId: String) {
        topLoading.remove(kind)
        guard current == playlistId else { return }
        top[kind] = items
        trendRank.merge(ranks) { $1 }
        backdrops.merge(new) { old, _ in old }
        if categories[kind] == nil, !cats.isEmpty { categories[kind] = cats }
    }

    /// Place in this week's trending list (1 = most trending of the playlist's titles), for the slide chip.
    private(set) var trendRank: [String: Int] = [:]
    /// Wide pictures that fill the Spotlight, by item id ("" = the title has none; use its poster).
    /// From TMDB's list when it matched, else the provider's title info, asked for only when the slide shows.
    private(set) var backdrops: [String: String] = [:]
    @ObservationIgnored private var backdropLoading = Set<String>()
    /// Looked up on TMDB while the app is open, by playlist and item id ("" = not found).
    @ObservationIgnored private var tmdbBackdrops: [String: String] = [:]

    func loadBackdrop(_ item: VodItem, playlist p: Playlist?) {
        guard let p, backdrops[item.id] == nil, !backdropLoading.contains(item.id) else { return }
        backdropLoading.insert(item.id)
        Task { [weak self] in
            guard let self else { return }
            var url: String?
            if item.kind == .series {
                let info = try? await self.seriesInfo(item, playlist: p)
                url = await self.tmdbBackdrop(item, current: info?.backdrop, tmdbId: info?.tmdbId, date: info?.releaseDate,
                                              playlist: p) ?? info?.backdrop
            } else {
                let info = try? await self.movieInfo(item, playlist: p)
                url = await self.tmdbBackdrop(item, current: info?.backdrop, tmdbId: info?.tmdbId, date: info?.releaseDate,
                                              playlist: p) ?? info?.backdrop
            }
            self.backdropLoading.remove(item.id)
            self.backdrops[item.id] = url ?? ""
        }
    }

    /// IPTV titles: TMDB's full-size picture in place of the provider's (Alex, Dec 2026). Nil = keep what there is: a
    /// Jellyfin title, a picture that is TMDB's already (`BackdropURL` asks for its full size), no key, or no sure match.
    func tmdbBackdrop(_ item: VodItem, current: String?, tmdbId: Int?, date: String?, playlist p: Playlist) async -> String? {
        guard p.isXtream, !BackdropURL.isTMDB(current), let key = Self.tmdbKey else { return nil }
        let id = "\(p.id):\(item.id)"
        if let known = tmdbBackdrops[id] { return known.isEmpty ? nil : known }
        let found = await TMDB.fetchBackdrop(item, tmdbId: tmdbId, year: date.flatMap { Int($0.prefix(4)) }, key: key)
        if found == nil, Task.isCancelled { return nil } // gave up waiting (`pageBackdrop`): not an answer to keep
        tmdbBackdrops[id] = found ?? ""
        return found
    }

    /// The wide picture for a title's page, decided once so it doesn't change in front of you: TMDB's for an IPTV title
    /// when it answers within 2 seconds, else the provider's.
    func pageBackdrop(_ item: VodItem, current: String?, tmdbId: Int?, date: String?, playlist p: Playlist) async -> String? {
        let lookup = Task { await tmdbBackdrop(item, current: current, tmdbId: tmdbId, date: date, playlist: p) }
        let limit = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { lookup.cancel() }
        }
        let sharp = await lookup.value
        limit.cancel()
        return sharp ?? current
    }

    /// Details from an earlier visit: shown at once while the server is asked again.
    func savedMovie(_ item: VodItem) -> MovieInfo? { movieInfos[item.id] }
    func savedSeries(_ item: VodItem) -> SeriesInfo? { seriesInfos[item.id] }

    /// Settings > Library > Movie / Show categories: the saved list, else just the categories from the
    /// provider (one small request, saved; never the full catalog).
    func loadCategoriesForSettings(_ kind: ContentKind, playlist p: Playlist?) async {
        guard let p, p.isXtream, let store = openStore(p) else { return }
        let id = p.id
        var cats = await Task.detached(priority: .userInitiated) { store.categories(kind) }.value
        if cats.isEmpty {
            do {
                cats = try await client.vodCategories(p, kind: kind)
                try? store.saveCategories(kind, cats)
            } catch {
                if storeFor == id { categoriesError[kind] = Self.friendly(error) }
                return
            }
        }
        guard storeFor == id, !cats.isEmpty else { return }
        categories[kind] = cats
        categoriesError[kind] = nil
    }

    /// Catalog saved and less than a day old.
    func hasCatalog(_ kind: ContentKind) -> Bool { summaries[kind]?.syncedAt != nil }

    /// Movies or Shows was opened: show what's saved at once, fetch categories if there are none,
    /// and (re)build the full catalog in the background when it's missing or over a day old.
    func open(_ kind: ContentKind, playlist p: Playlist?) {
        guard let p, !p.isM3U else { return }
        if p.isJellyfin {
            openJellyfin(kind, playlist: p)
            return
        }
        guard let store = openStore(p) else { return }
        if let last = openedAt[kind], Date().timeIntervalSince(last) < 60 { return }
        openedAt[kind] = Date()
        loadResumes(p.id)
        let id = p.id
        let client = self.client
        Task.detached(priority: .userInitiated) { [weak self] in
            let summary = store.summary(kind)
            var cats = store.categories(kind)
            let recent = store.recentlyAdded(kind)
            await self?.applyOpened(kind, playlistId: id, summary: summary, categories: cats, recent: recent)
            if cats.isEmpty {
                do {
                    cats = try await client.vodCategories(p, kind: kind)
                    try? store.saveCategories(kind, cats)
                    await self?.applyOpened(kind, playlistId: id, summary: summary, categories: cats, recent: recent)
                } catch {
                    await self?.setCategoriesError(kind, playlistId: id, error)
                }
            }
            let stale = summary?.syncedAt.map { Date().timeIntervalSince($0) > 24 * 3600 } ?? true
            if stale { await self?.sync(kind, playlist: p) }
        }
    }

    private func applyOpened(_ kind: ContentKind, playlistId: String, summary: VodStore.Summary?,
                             categories cats: [ChannelCategory], recent items: [VodItem]) {
        guard storeFor == playlistId else { return }
        if let summary { summaries[kind] = summary }
        if !cats.isEmpty { categories[kind] = cats; categoriesError[kind] = nil }
        recent[kind] = items
    }

    private func setCategoriesError(_ kind: ContentKind, playlistId: String, _ error: Error) {
        guard current == playlistId, (categories[kind] ?? []).isEmpty else { return }
        categoriesError[kind] = Self.friendly(error)
        openedAt[kind] = nil
    }

    /// One category's titles, loaded when its row scrolls into view: from the saved catalog if
    /// there is one, else from the provider (and saved for next time).
    func loadShelf(_ kind: ContentKind, category: String, playlist p: Playlist?) {
        let key = Self.shelfKey(kind, category)
        guard let p, shelves[key] == nil, !shelfLoading.contains(key) else { return }
        if p.isJellyfin {
            shelfLoading.insert(key)
            let client = jellyfin
            Task { [weak self] in
                let items = (try? await client.titles(p, kind: kind, genreId: category.isEmpty ? nil : category,
                                                     limit: category.isEmpty ? 3000 : 300)) ?? []
                self?.setShelf(key, items, playlistId: p.id)
            }
            return
        }
        guard let store = openStore(p) else { return }
        shelfLoading.insert(key)
        let client = self.client
        let id = p.id
        let fromStore = hasCatalog(kind)
        Task.detached(priority: .userInitiated) { [weak self] in
            var items = store.items(kind, category: category)
            if items.isEmpty && !fromStore {
                if let fetched = try? await client.vodItems(p, kind: kind, categoryId: category) {
                    items = fetched
                    try? store.replaceCategory(kind, category: category, items: fetched)
                }
            }
            await self?.setShelf(key, items, playlistId: id)
        }
    }

    private func setShelf(_ key: String, _ items: [VodItem], playlistId: String) {
        shelfLoading.remove(key)
        guard current == playlistId else { return }
        shelves[key] = items
    }

    /// Search the saved catalog (whole words, like channel search).
    func search(_ kind: ContentKind, _ query: String, playlist p: Playlist?) async -> [VodItem] {
        guard let p, !p.isM3U else { return [] }
        if p.isJellyfin {
            return (try? await jellyfin.search(p, kind: kind, query: query)) ?? []
        }
        guard let store = openStore(p) else { return [] }
        return await Task.detached(priority: .userInitiated) { store.search(kind, query) }.value
    }

    func movieInfo(_ item: VodItem, playlist p: Playlist) async throws -> MovieInfo {
        // Jellyfin: always ask again, so favorites and watched marks set in other apps show up (the saved copy
        // is only a fallback).
        if !p.isJellyfin, let hit = movieInfos[item.id] { return hit }
        if p.isJellyfin {
            let fetched: (MovieInfo, JellyfinUserData?)
            do { fetched = try await jellyfin.movieInfo(p, item: item) } catch {
                if let hit = movieInfos[item.id] { return hit }
                throw error
            }
            let (info, state) = fetched
            movieInfos[item.id] = info
            if let state { applyServerState(p, item: item, episode: nil, state: state, duration: info.duration.map { Double($0) }) }
            return info
        }
        let info = try await client.movieInfo(p, item: item)
        movieInfos[item.id] = info
        return info
    }

    /// `onDetails`: the show's own details, ahead of its episodes (Jellyfin).
    func seriesInfo(_ item: VodItem, playlist p: Playlist,
                    onDetails: (@MainActor @Sendable (SeriesInfo) -> Void)? = nil) async throws -> SeriesInfo {
        if !p.isJellyfin, let hit = seriesInfos[item.id] { return hit }
        if p.isJellyfin {
            let fetched: (SeriesInfo, [String: JellyfinUserData])
            do { fetched = try await jellyfin.seriesInfo(p, item: item, onDetails: onDetails) } catch {
                if let hit = seriesInfos[item.id] { return hit }
                throw error
            }
            let (info, states) = fetched
            seriesInfos[item.id] = info
            if let show = states[item.itemId] { favoriteMarks["\(p.id):\(item.itemId)"] = show.favorite }
            for eps in info.episodes.values {
                for ep in eps {
                    if let st = states[ep.id] {
                        applyServerState(p, item: item, episode: ep, state: st, duration: ep.duration.map { Double($0) })
                    }
                }
            }
            saveResumes()
            return info
        }
        let info = try await client.seriesInfo(p, item: item)
        seriesInfos[item.id] = info
        return info
    }

    // MARK: Watching and resuming

    struct Resume: Codable, Hashable {
        var item: VodItem
        var episode: Episode?
        var position: Double
        var duration: Double
        var updated: Date

        var fraction: Double { duration > 0 ? min(1, position / duration) : 0 }
        var finished: Bool { fraction > 0.95 }
    }

    /// Keyed by the player's stream id ("vod.m.<id>" or "vod.e.<episode id>"), per playlist.
    private(set) var resumes: [String: Resume] = [:]
    @ObservationIgnored private var resumesFor: String?
    @ObservationIgnored private var nowPlaying: [String: (VodItem, Episode?)] = [:]
    /// Jellyfin: the server's play session for what's playing (so Continue watching and watched marks
    /// stay right on the server and in Jellyfin's other apps).
    private struct ServerSession {
        var playlist: Playlist
        var itemId: String
        var sessionId: String
        var transcoding: Bool
        var started = false
        var lastReport = Date.distantPast
    }
    @ObservationIgnored private var serverSessions: [String: ServerSession] = [:]

    func loadResumes(_ playlistId: String) {
        guard resumesFor != playlistId else { return }
        resumesFor = playlistId
        if let data = UserDefaults.standard.data(forKey: "vod_resume_\(playlistId)"),
           let saved = try? JSONDecoder().decode([String: Resume].self, from: data) {
            resumes = saved
        } else {
            resumes = [:]
        }
    }

    /// Continue watching changed on the other device (iCloud).
    func reloadResumes(_ playlistId: String) {
        guard resumesFor == playlistId else { return }
        resumesFor = nil
        loadResumes(playlistId)
    }

    private func saveResumes() {
        guard let id = resumesFor, let data = try? JSONEncoder().encode(resumes) else { return }
        UserDefaults.standard.set(data, forKey: "vod_resume_\(id)")
    }

    static func streamId(_ item: VodItem, _ episode: Episode?) -> String {
        if let episode { return "vod.e.\(episode.id)" }
        return "vod.m.\(item.itemId)"
    }

    // MARK: Shuffle that carries on (rules in OrkaCore/ShuffleOrder.swift)

    /// Per show being shuffled, by show id. Read from UserDefaults each time (small, and iCloud can change it).
    /// Jellyfin shows also keep theirs on the server, for Android and other people's devices with the same login.
    static func shuffleKey(_ playlistId: String) -> String { "vod_shuffle_\(playlistId)" }
    @ObservationIgnored private var shuffleSend: Task<Void, Never>?

    private func shuffleMarks(_ playlistId: String) -> [String: ShuffleMark] {
        UserDefaults.standard.data(forKey: Self.shuffleKey(playlistId))
            .flatMap { try? JSONDecoder().decode([String: ShuffleMark].self, from: $0) } ?? [:]
    }

    private func saveShuffleMark(_ mark: ShuffleMark, showId: String, playlistId: String) {
        var marks = shuffleMarks(playlistId)
        marks[showId] = mark
        if marks.count > 200, let oldest = marks.min(by: { $0.value.updated < $1.value.updated }) { marks[oldest.key] = nil }
        if let data = try? JSONEncoder().encode(marks) { UserDefaults.standard.set(data, forKey: Self.shuffleKey(playlistId)) }
    }

    /// The Shuffle button: a new order for the show, remembered so Continue watching can go on with it.
    func startShuffle(_ item: VodItem, episodes: [Episode], playlist p: Playlist) -> [Episode] {
        let mark = ShuffleMark.fresh()
        saveShuffleMark(mark, showId: item.itemId, playlistId: p.id)
        sendShuffleMark(item.itemId, playlist: p)
        return ShuffleOrder.sorted(episodes, seed: mark.seed)
    }

    /// An episode was picked by hand: its show plays in the normal order from now on.
    func endShuffle(_ channel: Channel) {
        guard let (item, episode) = nowPlaying[channel.streamId], episode != nil,
              let p = activePlaylist?(), p.id == channel.playlistId else { return }
        let mine = shuffleMarks(p.id)[item.itemId]
        // Another device can have started a shuffle this one hasn't heard of: only a server can tell.
        guard mine?.on == true || p.isJellyfin else { return }
        saveShuffleMark(ShuffleMark(seed: mine?.seed ?? "", on: false), showId: item.itemId, playlistId: p.id)
        sendShuffleMark(item.itemId, playlist: p)
    }

    /// Sends the show's newest mark to the Jellyfin server, one request at a time so they can't overtake each other.
    private func sendShuffleMark(_ showId: String, playlist p: Playlist) {
        guard p.isJellyfin else { return }
        let client = jellyfin
        let before = shuffleSend
        shuffleSend = Task { [weak self] in
            await before?.value
            guard let mark = self?.shuffleMarks(p.id)[showId] else { return }
            try? await client.saveShuffleMark(p, showId: showId, mark: mark)
        }
    }

    /// The show's shuffle, from this device or a newer one from the server.
    private func currentShuffle(_ item: VodItem, playlist p: Playlist) async -> ShuffleMark? {
        guard p.isJellyfin else { return shuffleMarks(p.id)[item.itemId] }
        await shuffleSend?.value
        let answer = try? await jellyfin.shuffleMark(p, showId: item.itemId)
        let mine = shuffleMarks(p.id)[item.itemId]
        let newest = ShuffleMark.newer(mine, answer)
        if let newest, newest != mine {
            saveShuffleMark(newest, showId: item.itemId, playlistId: p.id)
        } else if mine != nil, answer != mine {
            sendShuffleMark(item.itemId, playlist: p) // started while the server couldn't be reached
        }
        return newest
    }

    /// The episodes to line up around one being resumed: the whole show in its shuffled order if it was being
    /// shuffled, else its season. Without the server, the show's downloaded episodes. Nil when unknown.
    func episodesAround(_ episode: Episode, of item: VodItem, playlist p: Playlist) async -> [Episode]? {
        async let shuffle = currentShuffle(item, playlist: p)
        let info = try? await seriesInfo(item, playlist: p)
        let mark = await shuffle
        let all: [Episode]
        if let info {
            all = info.seasons.flatMap { info.episodes[$0] ?? [] }.filter(\.playsOnApple)
        } else {
            all = downloads.records
                .filter { $0.playlistId == p.id && $0.item.itemId == item.itemId && $0.state == .done }
                .compactMap(\.episode)
                .sorted { ($0.season, $0.number) < ($1.season, $1.number) }
        }
        let list: [Episode]
        if let mark, mark.on {
            list = ShuffleOrder.sorted(all, seed: mark.seed)
        } else {
            list = info == nil ? all : all.filter { $0.season == episode.season }
        }
        return list.contains { $0.id == episode.id } ? list : nil
    }

    /// The episode after [channel]'s when its season ends: the first of the next season, from the show's
    /// details loaded for its page. Nil for movies, at the end of the show, or when the details aren't loaded.
    func episodeAfter(_ channel: Channel, playlist p: Playlist) -> Channel? {
        guard let (item, episode) = nowPlaying[channel.streamId], let episode,
              let info = seriesInfos[item.id], let next = info.episode(after: episode) else { return nil }
        return self.channel(for: item, episode: next, playlist: p)
    }

    /// Something to play in the player, built from a movie or an episode.
    func channel(for item: VodItem, episode: Episode?, playlist p: Playlist) -> Channel? {
        let address: URL?
        if p.isJellyfin {
            let itemId = episode?.id ?? item.itemId
            let container = episode?.ext ?? (episode == nil ? item.ext : nil)
            let preferEngine = VodFormat.ffmpegAvailable && UserDefaults.standard.string(forKey: "engine_mode") == EngineMode.ffmpegFirst.rawValue
            let mode = JellyfinClient.streamMode(container: container, preferEngine: preferEngine)
            let session = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            // A downloaded copy plays from the device (works offline); progress still goes to the server.
            let local = downloads.localURL(playlistId: p.id, itemId: itemId)
            let sid = Self.streamId(item, episode)
            // The server's HLS carries one audio track and at most one subtitle track: ask for the preferred ones from
            // the start when the file's tracks are already known (show page episodes, movie page). Otherwise they're
            // fixed once known (`learnServerTracks`).
            var audioIndex: Int?
            var subtitle: SubtitleTrack?
            serverTracks[sid] = nil
            if local == nil, mode == .hls {
                let audio = episode?.audioTracks ?? (episode == nil ? movieInfos[item.id]?.audioTracks : nil)
                    ?? fileInfo[sid]?.audioTracks ?? []
                let subs = episode?.subtitleTracks ?? (episode == nil ? movieInfos[item.id]?.subtitleTracks : nil)
                    ?? fileInfo[sid]?.subtitleTracks ?? []
                if audio.count >= 2 || !subs.isEmpty {
                    audioIndex = audio.count >= 2 ? AudioLanguage.best(audio, preferred: preferredAudioLanguage())?.id : nil
                    subtitle = SubtitleChoice.best(subs, language: preferredSubtitleLanguage())
                    serverTracks[sid] = ServerTracks(audio: audio, selectedAudio: audioIndex ?? Self.defaultTrack(audio)?.id,
                                                     subtitles: subs, selectedSubtitle: subtitle?.id)
                }
            }
            address = local ?? JellyfinClient.streamURL(p, itemId: itemId, container: container, mode: mode,
                                                        playSessionId: session, deviceId: JellyfinDevice.current.id,
                                                        audioStreamIndex: audioIndex, subtitle: subtitle)
            serverSessions[sid] = ServerSession(playlist: p, itemId: itemId, sessionId: session,
                                                transcoding: local == nil && mode == .hls)
        } else if let episode {
            address = XtreamClient.episodeURL(p, episode)
        } else {
            address = XtreamClient.movieURL(p, streamId: item.itemId, ext: item.ext)
        }
        guard let url = address else { return nil }
        let sid = Self.streamId(item, episode)
        nowPlaying[sid] = (item, episode)
        let name = episode.map { "\(item.name) · S\($0.season) E\($0.number)" } ?? item.name
        return Channel(playlistId: p.id, streamId: sid, num: 0, name: name, logo: item.poster,
                       categoryId: "", epgId: nil, url: url.absoluteString)
    }

    // MARK: Audio and subtitle tracks of the server's converted streams (Jellyfin HLS)

    /// Per stream id, only for Jellyfin titles streamed as the server's HLS (which carries one audio track and at
    /// most one subtitle track, so switching means asking for the stream again).
    private(set) var serverTracks: [String: ServerTracks] = [:]
    /// The languages to start in (the player's hand-picked ones, else the settings). Set by AppModel.
    @ObservationIgnored var preferredAudioLanguage: @MainActor () -> String = { AudioLanguage.saved() }
    /// Subtitles to turn on (two-letter code), nil = off.
    @ObservationIgnored var preferredSubtitleLanguage: @MainActor () -> String? = { nil }
    /// Swaps the playing stream for one carrying the preferred tracks (when they were found out after starting).
    @ObservationIgnored var onServerTracksFixed: (@MainActor (Channel) -> Void)?

    private static func defaultTrack(_ tracks: [AudioTrack]) -> AudioTrack? {
        tracks.first(where: \.isDefault) ?? tracks.first
    }

    /// The same movie or episode, with the server's stream carrying [wanted]'s audio and subtitle tracks. Nil if
    /// it isn't a server-converted Jellyfin stream.
    func switchServerTracks(_ channel: Channel, to wanted: ServerTracks) -> Channel? {
        let sid = channel.streamId
        guard serverTracks[sid] != nil, var session = serverSessions[sid], session.transcoding,
              let (item, episode) = nowPlaying[sid] else { return nil }
        let container = episode?.ext ?? (episode == nil ? item.ext : nil)
        let subtitle = wanted.subtitles.first { $0.id == wanted.selectedSubtitle }
        // A new play session: the server starts a fresh conversion instead of handing back the old tracks' parts.
        let newSession = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        guard let url = JellyfinClient.streamURL(session.playlist, itemId: session.itemId, container: container, mode: .hls,
                                                 playSessionId: newSession, deviceId: JellyfinDevice.current.id,
                                                 audioStreamIndex: wanted.audio.count >= 2 ? wanted.selectedAudio : nil,
                                                 subtitle: subtitle) else { return nil }
        session.sessionId = newSession
        serverSessions[sid] = session
        serverTracks[sid] = wanted
        var c = channel
        c.url = url.absoluteString
        return c
    }

    /// The file's tracks arrived after the stream started (Continue watching, Home): note them, and if the
    /// preferred language or subtitles aren't the ones playing, switch to them.
    private func learnServerTracks(_ channel: Channel, _ info: JellyfinMediaInfo) {
        let sid = channel.streamId
        guard serverTracks[sid] == nil, serverSessions[sid]?.transcoding == true,
              info.audioTracks.count >= 2 || !info.subtitleTracks.isEmpty else { return }
        let playing = ServerTracks(audio: info.audioTracks, selectedAudio: Self.defaultTrack(info.audioTracks)?.id,
                                   subtitles: info.subtitleTracks, selectedSubtitle: nil)
        serverTracks[sid] = playing
        var wanted = playing
        if info.audioTracks.count >= 2, let best = AudioLanguage.best(info.audioTracks, preferred: preferredAudioLanguage()) {
            wanted.selectedAudio = best.id
        }
        wanted.selectedSubtitle = SubtitleChoice.best(info.subtitleTracks, language: preferredSubtitleLanguage())?.id
        if wanted != playing, let next = switchServerTracks(channel, to: wanted) {
            onServerTracksFixed?(next)
        }
    }

    /// Lines for the player's info panel (swipe up) about the movie or episode's file: name, where it is, codecs.
    /// Never shows a login (Xtream addresses carry the password, so only the server's name is given).
    func fileDetails(_ channel: Channel) -> [(label: String, value: String)] {
        var out: [(label: String, value: String)] = []
        let url = channel.url.flatMap(URL.init(string:))
        let info = fileInfo[channel.streamId]
        if let url, url.isFileURL {
            out.append(("File", url.lastPathComponent))
            out.append(("Playing from", "Downloaded copy on this device"))
            if let path = info?.path { out.append(("On the server", path)) }
        } else if let info {
            if let name = info.fileName { out.append(("File", name)) }
            if let path = info.path { out.append(("Path", path)) }
        } else if let url, serverSessions[channel.streamId] == nil, !url.pathExtension.isEmpty {
            // Xtream: the provider only gives a numbered file ("12345.mkv").
            out.append(("File", url.lastPathComponent))
        }
        if let host = url?.host, !(url?.isFileURL ?? false) { out.append(("Server", host)) }
        if let info {
            var video: [String] = []
            if let c = JellyfinClient.untag(info.container), !c.isEmpty {
                video.append(c.split(separator: ",").first.map { String($0).uppercased() } ?? c.uppercased())
            }
            if let codec = info.videoCodec { video.append(codec) }
            if let w = info.width, let h = info.height { video.append("\(w)×\(h)") }
            if let b = info.bitrate, b > 0 { video.append(String(format: "%.1f Mbps", Double(b) / 1_000_000)) }
            if !video.isEmpty { out.append(("Video", video.joined(separator: " · "))) }
            if let a = info.audio { out.append(("Audio", a)) }
            if let size = info.size, size > 0 {
                out.append(("Size", ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))
            }
        }
        return out
    }

    /// The movie (or show and episode) behind a VOD channel that was built here.
    func playing(_ channel: Channel) -> (item: VodItem, episode: Episode?)? {
        nowPlaying[channel.streamId].map { (item: $0.0, episode: $0.1) }
    }

    // MARK: In the player (Jellyfin): favorite mark and skippable parts

    /// The server's favorite mark per movie or show, "<playlistId>:<itemId>".
    private(set) var favoriteMarks: [String: Bool] = [:]
    /// Jellyfin: the file behind what's playing (name, server path, codecs), per stream id, for the info panel.
    private(set) var fileInfo: [String: JellyfinMediaInfo] = [:]
    /// Intro / recap / credits per stream id.
    private(set) var segments: [String: [MediaSegment]] = [:]

    func isFavorite(_ item: VodItem, playlistId: String) -> Bool {
        favoriteMarks["\(playlistId):\(item.itemId)"] ?? false
    }

    /// Asks the server once whether the playing title is a favorite, and for its intro and credits times.
    func loadPlayerExtras(_ channel: Channel, playlist p: Playlist) {
        guard p.isJellyfin, let entry = nowPlaying[channel.streamId] else { return }
        let client = jellyfin
        // The heart in the player marks the movie, or the episode itself (not the whole show).
        let itemId = entry.1?.id ?? entry.0.itemId
        let key = "\(p.id):\(itemId)"
        let sid = channel.streamId
        Task { [weak self] in
            if self?.favoriteMarks[key] == nil, let state = try? await client.userState(p, itemId: itemId) {
                self?.favoriteMarks[key] = state.favorite
            }
            if self?.fileInfo[sid] == nil, let info = try? await client.mediaInfo(p, itemId: itemId) {
                self?.fileInfo[sid] = info
                self?.learnServerTracks(channel, info)
            }
            if self?.segments[sid] == nil {
                let list = await client.segments(p, itemId: itemId)
                self?.segments[sid] = list
            }
        }
    }

    /// Episodes have their own favorite mark on the server (keyed by the episode's id).
    func isFavorite(_ episode: Episode, playlistId: String) -> Bool {
        favoriteMarks["\(playlistId):\(episode.id)"] ?? false
    }

    func toggleFavorite(_ episode: Episode, playlist p: Playlist) {
        guard p.isJellyfin else { return }
        let key = "\(p.id):\(episode.id)"
        let on = !(favoriteMarks[key] ?? false)
        favoriteMarks[key] = on
        if !on { favoriteEpisodes.removeAll { $0.episode?.id == episode.id } }
        let client = jellyfin
        Task.detached(priority: .utility) { try? await client.setFavorite(p, itemId: episode.id, favorite: on) }
    }

    /// The show's (or movie's) own favorite mark, for its page. Asked each time the page opens (it can change
    /// in Jellyfin's other apps).
    func loadFavorite(_ item: VodItem, playlist p: Playlist) {
        guard p.isJellyfin else { return }
        let key = "\(p.id):\(item.itemId)"
        let client = jellyfin
        Task { [weak self] in
            if let state = try? await client.userState(p, itemId: item.itemId) { self?.favoriteMarks[key] = state.favorite }
        }
    }

    func toggleFavorite(_ item: VodItem, playlist p: Playlist) {
        guard p.isJellyfin else { return }
        let key = "\(p.id):\(item.itemId)"
        let on = !(favoriteMarks[key] ?? false)
        favoriteMarks[key] = on
        var list = serverFavorites[item.kind] ?? []
        if on { if !list.contains(where: { $0.id == item.id }) { list.insert(item, at: 0) } } else { list.removeAll { $0.id == item.id } }
        serverFavorites[item.kind] = list
        let client = jellyfin
        Task.detached(priority: .utility) { try? await client.setFavorite(p, itemId: item.itemId, favorite: on) }
    }

    /// "More like this" on a show's page (Jellyfin only; IPTV providers don't say).
    func similar(_ item: VodItem, playlist p: Playlist) async -> [VodItem] {
        guard p.isJellyfin else { return [] }
        return (try? await jellyfin.similar(p, item: item)) ?? []
    }

    /// Marks every episode of a show watched or not (one request for the show; the server marks each).
    func setShowWatched(_ item: VodItem, info: SeriesInfo, watched: Bool, playlist p: Playlist) {
        loadResumes(p.id)
        for eps in info.episodes.values {
            for ep in eps {
                let sid = Self.streamId(item, ep)
                if watched {
                    let d = Double(ep.duration ?? 0)
                    let full = d > 0 ? d : max(1, resumes[sid]?.duration ?? 1)
                    resumes[sid] = Resume(item: item, episode: ep, position: full, duration: full, updated: Date())
                } else {
                    resumes[sid] = nil
                }
            }
        }
        saveResumes()
        guard p.isJellyfin else { return }
        let client = jellyfin
        Task.detached(priority: .utility) { try? await client.setPlayed(p, itemId: item.itemId, played: watched) }
    }

    func isWatched(_ item: VodItem, _ episode: Episode) -> Bool {
        resumes[Self.streamId(item, episode)]?.finished ?? false
    }

    func resumePosition(for channel: Channel) -> Double? {
        guard let r = resumes[channel.streamId], !r.finished, r.position > 10 else { return nil }
        return r.position - 3
    }

    func progressChanged(_ channel: Channel, position: Double, duration: Double) {
        guard let entry = nowPlaying[channel.streamId], duration > 0 else { return }
        loadResumes(channel.playlistId)
        resumes[channel.streamId] = Resume(item: entry.0, episode: entry.1, position: position, duration: duration, updated: Date())
        saveResumes()
        reportToServer(channel.streamId, position: position, ended: false)
    }

    /// The player stopped or moved on from this movie or episode.
    func playbackEnded(_ channel: Channel, position: Double) {
        reportToServer(channel.streamId, position: position, ended: true)
        // Settings > Downloads: a watched episode's download deletes itself.
        if downloads.deleteWatched, let r = resumes[channel.streamId], r.finished, let ep = r.episode,
           let rec = downloads.record(playlistId: channel.playlistId, itemId: ep.id), rec.state == .done {
            downloads.delete(rec.id)
        }
    }

    private func reportToServer(_ streamId: String, position: Double, ended: Bool) {
        guard var s = serverSessions[streamId] else { return }
        let event: JellyfinClient.PlaybackEvent
        if ended {
            guard s.started else { serverSessions[streamId] = nil; return }
            event = .stopped
            serverSessions[streamId] = nil
        } else if !s.started {
            event = .start
            s.started = true
            s.lastReport = Date()
            serverSessions[streamId] = s
        } else {
            guard Date().timeIntervalSince(s.lastReport) >= 9 else { return }
            event = .progress
            s.lastReport = Date()
            serverSessions[streamId] = s
        }
        let client = jellyfin
        let snap = s
        // If the server can't be reached (watching a download offline), the update waits and is sent later.
        let played = resumes[streamId]?.finished ?? false
        let later = PendingWatchUpdate(playlistId: s.playlist.id, itemId: s.itemId, position: position, played: played)
        let dl = downloads
        Task.detached(priority: .utility) {
            do {
                try await client.sendReport(snap.playlist, event: event, itemId: snap.itemId, playSessionId: snap.sessionId,
                                            position: position, transcoding: snap.transcoding)
            } catch {
                if DownloadManager.isOffline(error) { await dl.queue(later) }
            }
        }
    }

    func startOver(_ channel: Channel) {
        resumes[channel.streamId] = nil
        saveResumes()
    }

    /// Settings > History: titles in Continue watching for the loaded playlist.
    var continueWatchingCount: Int {
        continueWatching(.movies).count + continueWatching(.series).count
    }

    /// Clears Continue watching and the resume points behind it, for one playlist.
    func clearContinueWatching(_ playlistId: String) {
        loadResumes(playlistId)
        let gone = continueWatching(.movies) + continueWatching(.series)
        resumes = [:]
        saveResumes()
        forgetOnServer(gone)
    }

    /// Takes one movie or show (every episode) out of Continue watching.
    func removeFromContinueWatching(_ item: VodItem) {
        let gone = resumes.values.filter { $0.item.id == item.id }
        resumes = resumes.filter { $0.value.item.id != item.id }
        saveResumes()
        forgetOnServer(gone)
    }

    /// Jellyfin keeps Continue watching on the server: clear the spots there too.
    private func forgetOnServer(_ list: [Resume]) {
        guard let id = resumesFor, let p = activePlaylist?(), p.id == id, p.isJellyfin, !list.isEmpty else { return }
        let client = jellyfin
        let ids = list.map { $0.episode?.id ?? $0.item.itemId }
        Task.detached(priority: .utility) {
            for itemId in ids { try? await client.clearPosition(p, itemId: itemId) }
        }
    }

    /// Unfinished movies and shows, newest first; one entry per show (its latest episode).
    func continueWatching(_ kind: ContentKind) -> [Resume] {
        var seen = Set<String>()
        return resumes.values
            .filter { $0.item.kind == kind && $0.position > 30 }
            .sorted { $0.updated > $1.updated }
            .filter { seen.insert($0.item.id).inserted }
            .filter { !$0.finished || $0.episode != nil }
    }

    /// The latest episode watched of a show, if any.
    func lastEpisode(of item: VodItem) -> Resume? {
        resumes.values.filter { $0.item.id == item.id && $0.episode != nil }.max { $0.updated < $1.updated }
    }

    // MARK: Jellyfin grid view

    enum Layout: String { case rows, grid }

    /// How big the posters are in the grid view (Alex, Dec 2026).
    enum PosterSize: String, CaseIterable, Identifiable {
        case small, medium, large
        var id: String { rawValue }
        var title: String { rawValue.capitalized }

        /// What the grid looked like before it could be changed: three across on iPhone and iPad.
        @MainActor static var standard: PosterSize { Device.isPad ? .large : .medium }
    }

    private static let posterSizeKey = "vod_poster_size"
    private var savedPosterSize: PosterSize? = PosterSize(rawValue: UserDefaults.standard.string(forKey: VodModel.posterSizeKey) ?? "")

    /// One size for Movies and Shows; saved on this device (a phone and a Mac want different ones, so no iCloud).
    var posterSize: PosterSize {
        get { savedPosterSize ?? .standard }
        set {
            savedPosterSize = newValue
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.posterSizeKey)
        }
    }

    // MARK: Other Jellyfin libraries (home videos, music videos, mixed folders)

    /// The Movies/Shows server's libraries that aren't Movies or Shows. Saved per server, so the Home ⌄ menu
    /// and the Mac sidebar list them at once; refreshed from the server when Home appears.
    private(set) var otherLibraries: [JellyfinMediaLibrary] = []
    @ObservationIgnored private var otherLibrariesFor: String?

    private static func otherLibrariesKey(_ playlistId: String) -> String { "jellyfin_libraries_\(playlistId)" }

    func loadOtherLibraries(playlist p: Playlist?) {
        guard let p, p.isJellyfin else {
            otherLibraries = []
            otherLibrariesFor = nil
            return
        }
        if otherLibrariesFor != p.id {
            otherLibrariesFor = p.id
            let saved = UserDefaults.standard.data(forKey: Self.otherLibrariesKey(p.id))
            otherLibraries = saved.flatMap { try? JSONDecoder().decode([JellyfinMediaLibrary].self, from: $0) } ?? []
        }
        Task {
            guard let libs = try? await jellyfin.otherLibraries(p), otherLibrariesFor == p.id else { return }
            if libs != otherLibraries { otherLibraries = libs }
            UserDefaults.standard.set(try? JSONEncoder().encode(libs), forKey: Self.otherLibrariesKey(p.id))
        }
    }

    private(set) var layouts: [ContentKind: Layout] = [:]

    /// Rows (shelves) or grid, per screen; saved on this device.
    func layout(_ kind: ContentKind) -> Layout {
        if let l = layouts[kind] { return l }
        return Layout(rawValue: UserDefaults.standard.string(forKey: "vod_layout_\(kind.rawValue)") ?? "") ?? .rows
    }

    func setLayout(_ layout: Layout, _ kind: ContentKind) {
        layouts[kind] = layout
        UserDefaults.standard.set(layout.rawValue, forKey: "vod_layout_\(kind.rawValue)")
    }

    struct GridState {
        var playlistId: String
        var entries: [JellyfinEntry] = []
        var total: Int?
        var loading = false
        var error: String?
        var loadedAt: Date?
        var done: Bool { total.map { entries.count >= $0 } ?? false }
    }

    private(set) var grids: [ContentKind: GridState] = [:]
    private(set) var gridQueries: [ContentKind: JellyfinLibraryQuery] = [:]
    private(set) var filterChoices: [String: JellyfinFilterOptions] = [:]
    @ObservationIgnored private var gridGeneration: [ContentKind: Int] = [:]
    private static let gridPage = 120

    func gridQuery(_ kind: ContentKind) -> JellyfinLibraryQuery { gridQueries[kind] ?? JellyfinLibraryQuery() }

    func filterOptions(_ kind: ContentKind, playlist p: Playlist?) -> JellyfinFilterOptions? {
        guard let p else { return nil }
        return filterChoices["\(p.id)|\(kind.rawValue)"]
    }

    /// The grid on screen: loads the first page (again after a minute, so watched marks catch up)
    /// and the filter choices.
    func openGrid(_ kind: ContentKind, playlist p: Playlist?) {
        guard let p, p.isJellyfin else { return }
        let key = "\(p.id)|\(kind.rawValue)"
        if filterChoices[key] == nil {
            let client = jellyfin
            Task { [weak self] in
                if let o = try? await client.filterOptions(p, kind: kind) { self?.filterChoices[key] = o }
            }
        }
        if let g = grids[kind], g.playlistId == p.id, let at = g.loadedAt, Date().timeIntervalSince(at) < 60 { return }
        if let g = grids[kind], g.playlistId == p.id, g.loading { return }
        loadGrid(kind, playlist: p, reset: true)
    }

    func setGridQuery(_ query: JellyfinLibraryQuery, _ kind: ContentKind, playlist p: Playlist?) {
        gridQueries[kind] = query
        guard let p, p.isJellyfin else { return }
        loadGrid(kind, playlist: p, reset: true)
    }

    /// The next page, when the last posters scroll into view.
    func loadMoreGrid(_ kind: ContentKind, playlist p: Playlist?) {
        guard let p, let g = grids[kind], g.playlistId == p.id, !g.loading, !g.done, g.error == nil,
              gridQuery(kind).sort != .random else { return }
        loadGrid(kind, playlist: p, reset: false)
    }

    private func loadGrid(_ kind: ContentKind, playlist p: Playlist, reset: Bool) {
        let gen = (gridGeneration[kind] ?? 0) + 1
        gridGeneration[kind] = gen
        var state = grids[kind].flatMap { $0.playlistId == p.id ? $0 : nil } ?? GridState(playlistId: p.id)
        state.loading = true
        state.error = nil
        let start = reset ? 0 : state.entries.count
        grids[kind] = state
        let query = gridQuery(kind)
        let ids = Array(Set(downloads.records.filter { $0.playlistId == p.id && $0.state == .done }.map(\.item.itemId)))
        let limit = query.sort == .random ? 300 : Self.gridPage
        let client = jellyfin
        Task { [weak self] in
            do {
                let page = try await client.libraryPage(p, kind: kind, query: query, downloadedIds: ids, start: start, limit: limit)
                guard let self, self.gridGeneration[kind] == gen else { return }
                var g = self.grids[kind] ?? GridState(playlistId: p.id)
                g.entries = reset ? page.entries : g.entries + page.entries
                g.total = query.sort == .random ? g.entries.count : page.total
                g.loading = false
                if reset { g.loadedAt = Date() }
                self.grids[kind] = g
            } catch {
                guard let self, self.gridGeneration[kind] == gen else { return }
                self.grids[kind]?.loading = false
                self.grids[kind]?.error = Self.friendly(error)
            }
        }
    }

    // MARK: Jellyfin

    /// The Jellyfin server whose Movies and Shows are showing (Xtream playlists use `storeFor`).
    @ObservationIgnored private var jellyfinFor: String?
    private var current: String? { storeFor ?? jellyfinFor }
    /// The server's Favorites, per kind (Jellyfin only).
    private(set) var serverFavorites: [ContentKind: [VodItem]] = [:]

    /// Favorite episodes on the server (the Favorites page); each entry carries its show.
    private(set) var favoriteEpisodes: [JellyfinEntry] = []

    /// The Favorites page (Home ⌄ > Favorites): the server's favorite movies, shows and episodes.
    func loadFavorites(playlist p: Playlist) {
        guard p.isJellyfin else { return }
        let client = jellyfin
        for kind in [ContentKind.movies, .series] {
            Task { [weak self] in
                guard let items = try? await client.favorites(p, kind: kind) else { return }
                self?.serverFavorites[kind] = items
            }
        }
        Task { [weak self] in
            guard let entries = try? await client.favoriteEpisodes(p) else { return }
            self?.favoriteEpisodes = entries
            for e in entries { if let ep = e.episode { self?.favoriteMarks["\(p.id):\(ep.id)"] = true } }
        }
    }

    /// Movies or Shows opened on a Jellyfin server: genres become the categories; Recently added,
    /// Favorites and Continue watching come from the server. Nothing is downloaded in bulk.
    private func openJellyfin(_ kind: ContentKind, playlist p: Playlist) {
        jellyfinFor = p.id
        loadResumes(p.id)
        if let last = openedAt[kind], Date().timeIntervalSince(last) < 60 { return }
        openedAt[kind] = Date()
        let client = jellyfin
        let id = p.id
        Task { [weak self] in
            do {
                let genres = try await client.genres(p, kind: kind)
                guard let self, self.current == id else { return }
                // "A–Z" lists every title (also ones without a genre).
                self.categories[kind] = [ChannelCategory(id: "", name: "A–Z")] + genres
                self.categoriesError[kind] = nil
            } catch {
                self?.setCategoriesError(kind, playlistId: id, error)
            }
        }
        Task { [weak self] in
            guard let items = try? await client.recentlyAdded(p, kind: kind) else { return }
            guard let self, self.current == id else { return }
            self.recent[kind] = items
        }
        Task { [weak self] in
            guard let items = try? await client.favorites(p, kind: kind) else { return }
            guard let self, self.current == id else { return }
            self.serverFavorites[kind] = items
        }
        Task { [weak self] in
            guard let entries = try? await client.resumeEntries(p) else { return }
            self?.applyServerResumes(p, entries)
        }
    }

    /// Home's Continue watching row: this device's saved spots at once, and for a Jellyfin server its own list
    /// (at most once a minute). Never a catalog sync.
    @ObservationIgnored private var homeResumesAt: Date?
    func loadForHome(playlist p: Playlist?) {
        guard let p, !p.isM3U else { return }
        loadResumes(p.id)
        guard p.isJellyfin else { return }
        jellyfinFor = p.id
        if let last = homeResumesAt, Date().timeIntervalSince(last) < 60 { return }
        homeResumesAt = Date()
        let client = jellyfin
        Task { [weak self] in
            // What was watched offline goes up first, so the server's list includes it.
            await self?.downloads.flush(p, client: client)
            guard let entries = try? await client.resumeEntries(p) else { return }
            self?.applyServerResumes(p, entries)
        }
    }

    /// The server's Continue watching wins over what this device saved, except for a spot saved in the
    /// last two minutes (the server may not have it yet). Watched marks (finished) are kept.
    private func applyServerResumes(_ p: Playlist, _ entries: [JellyfinEntry]) {
        guard resumesFor == p.id else { return }
        var next: [String: Resume] = [:]
        let now = Date()
        for (sid, r) in resumes where r.finished || now.timeIntervalSince(r.updated) < 120 { next[sid] = r }
        for e in entries {
            guard let ud = e.userData, ud.position > 0, let duration = e.duration else { continue }
            let sid = Self.streamId(e.item, e.episode)
            if let mine = next[sid], now.timeIntervalSince(mine.updated) < 120 { continue }
            next[sid] = Resume(item: e.item, episode: e.episode, position: ud.position, duration: duration,
                               updated: ud.lastPlayed ?? now)
        }
        resumes = next
        saveResumes()
    }

    /// Watch state from a title's page (watched, or where it was left).
    private func applyServerState(_ p: Playlist, item: VodItem, episode: Episode?, state: JellyfinUserData, duration: Double?) {
        favoriteMarks["\(p.id):\(episode?.id ?? item.itemId)"] = state.favorite
        loadResumes(p.id)
        let sid = Self.streamId(item, episode)
        let now = Date()
        if let mine = resumes[sid], now.timeIntervalSince(mine.updated) < 120 { return }
        let d = duration ?? 0
        if state.played {
            let full = d > 0 ? d : 1
            resumes[sid] = Resume(item: item, episode: episode, position: full, duration: full, updated: state.lastPlayed ?? now)
        } else if state.position > 0, d > 0 {
            resumes[sid] = Resume(item: item, episode: episode, position: state.position, duration: d, updated: state.lastPlayed ?? now)
        } else if resumes[sid] != nil {
            // Cleared or marked unwatched on the server (or in another Jellyfin app).
            resumes[sid] = nil
        }
        if episode == nil { saveResumes() }
    }

    /// Marks a movie or episode watched (or not) here and on the server.
    func setWatched(_ item: VodItem, episode: Episode?, watched: Bool, playlist p: Playlist) {
        loadResumes(p.id)
        let sid = Self.streamId(item, episode)
        if watched {
            let d = Double(episode?.duration ?? 0)
            let full = d > 0 ? d : max(1, resumes[sid]?.duration ?? 1)
            resumes[sid] = Resume(item: item, episode: episode, position: full, duration: full, updated: Date())
        } else {
            resumes[sid] = nil
        }
        saveResumes()
        guard p.isJellyfin else { return }
        let client = jellyfin
        let itemId = episode?.id ?? item.itemId
        Task.detached(priority: .utility) { try? await client.setPlayed(p, itemId: itemId, played: watched) }
    }

    // MARK: Text

    /// One line for Settings > Library and the progress strip.
    func statusLine(_ kind: ContentKind) -> String {
        let noun = kind == .series ? "shows" : "movies"
        if let p = progress[kind] {
            if p.paused { return "Paused while your stream starts" }
            switch p.step {
            case .categories: return "Getting categories…"
            case .downloading:
                let mb = Double(p.bytes) / 1_048_576
                let size = mb < 10 ? String(format: "%.1f MB", mb) : "\(Int(mb)) MB"
                if let f = p.fraction { return "Downloading \(noun) list · \(size) (\(Int(f * 100))%)" }
                return "Downloading \(noun) list · \(size)"
            case .reading:
                let n = p.items.formatted()
                if let e = p.expectedItems { return "Reading titles · \(n) of about \(e.formatted())" }
                return "Reading titles · \(n) so far"
            case .saving: return "Saving for search…"
            case .done: return "Done"
            }
        }
        if case .failed(let message) = states[kind] { return message }
        if let s = summaries[kind], let at = s.syncedAt {
            return "\(s.count.formatted()) \(noun) · \(at.formatted(.relative(presentation: .named)))"
        }
        return "Not synced yet"
    }

    static func friendly(_ error: Error) -> String {
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet: return "You're offline."
            case .timedOut: return "The server took too long to respond."
            default: return "Couldn't reach the server."
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? "Something went wrong."
    }
}

extension JellyfinDevice {
    /// This device, as Jellyfin's Dashboard > Devices lists it. The id is made once and kept.
    static let current: JellyfinDevice = {
        let key = "jellyfin_device_id"
        let id: String
        if let saved = UserDefaults.standard.string(forKey: key) {
            id = saved
        } else {
            id = UUID().uuidString
            UserDefaults.standard.set(id, forKey: key)
        }
        #if os(macOS)
        let name = "Kroma on Mac"
        #else
        let name = "Kroma on iPhone"
        #endif
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return JellyfinDevice(name: name, id: id, version: version)
    }()
}

extension Channel {
    /// A movie or episode played through the live player (see VodModel.channel(for:)).
    var isVod: Bool { streamId.hasPrefix("vod.") }
}

/// What a Jellyfin server-converted stream can carry, and what it carries now (server stream indexes).
struct ServerTracks: Equatable {
    var audio: [AudioTrack]
    var selectedAudio: Int?
    var subtitles: [SubtitleTrack]
    /// nil = no subtitles.
    var selectedSubtitle: Int?
}
