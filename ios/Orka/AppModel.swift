import Foundation
import Observation
import SwiftUI
import OrkaCore

enum AppTab: Hashable {
    case home, guide, sports, movies, shows, library, favorites, search, downloads, settings
    /// Mac: one of the Movies/Shows server's other libraries (`AppModel.openLibrary`).
    case otherLibrary
    /// iPad: a sidebar tab for one of the Movies/Shows server's other libraries (its id).
    case padLibrary(String)
}

/// iPhone tab bar (Settings > Home > Tabs). iOS fits five items, and a search tab counts as one.
enum TabLayout: String, CaseIterable {
    /// Home, Live TV, Sports, Movies, Shows; Search opens from a button at the top of each tab (default).
    case separate
    /// Home, Live TV, Sports, Library (Movies | Shows switch) and the round Search button.
    case library

    static let key = "tab_layout"
    var label: String { self == .separate ? "Movies and Shows tabs" : "One Library tab" }
}

/// Where each kind of content stands. Only Live TV syncs on its own; Movies and Series are
/// synced by hand (Settings > Library) so the app opens fast.
enum SyncState: Equatable {
    case idle
    case syncing
    case failed(String)
}

struct EpgEntry {
    var programs: [Program]
    var fetched: Date
    var failed: Bool
}

/// Everything Live TV needs, prepared off the main thread.
struct Library: Sendable {
    var categories: [ChannelCategory] = []
    var channels: [Channel] = []
    var normalizedNames: [String] = []
    var words: [[String]] = []
    var counts: [String: Int] = [:]
    var guideURLs: [String] = []

    static func build(_ data: LiveData) -> Library {
        var counts: [String: Int] = [:]
        for ch in data.channels { counts[ch.categoryId, default: 0] += 1 }
        return Library(
            categories: data.categories,
            channels: data.channels,
            normalizedNames: data.channels.map { ChannelMatcher.normalize($0.name) },
            words: data.channels.map { ChannelSearch.words($0.name) },
            counts: counts,
            guideURLs: data.guideURLs ?? []
        )
    }
}

/// Lets only a few guide requests run at once.
actor Limiter {
    private let limit: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ limit: Int) { self.limit = limit }

    func acquire() async {
        if running < limit {
            running += 1
        } else {
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    func release() {
        if waiters.isEmpty {
            running -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

@MainActor
@Observable
final class AppModel {
    static let favoritesGroup = "__fav__"
    static let allGroup = "__all__"

    // MARK: Services
    @ObservationIgnored private let store = Store()
    @ObservationIgnored private let cache = LiveCacheStore()
    @ObservationIgnored private let xtream: XtreamClient
    @ObservationIgnored private let sportsClient: SportsClient
    @ObservationIgnored private let limiter = Limiter(4)
    @ObservationIgnored private var booted = false
    @ObservationIgnored private var matchCache: [String: [Channel]] = [:]
    @ObservationIgnored private var sportsLoop: Task<Void, Never>?
    let player = PlayerModel()
    /// Movies and Series. Idle until opened: nothing in it runs at launch.
    let vod = VodModel()

    // MARK: Navigation
    var tab: AppTab = .home
    /// Mac: the library the `.otherLibrary` sidebar item shows.
    var openLibrary: JellyfinMediaLibrary?
    /// Closing the full screen player keeps watching in the mini player bar, movies and episodes included
    /// (Alex, Dec 2026: they briefly stopped on close; now only the Android TV app does that).
    var showPlayer = false
    var showSettings = false
    /// Set when the TV's QR code was opened from the Camera app: shows Send to TV for that TV.
    var sendToTVTarget: TVTransfer.Target?

    /// Opens Send to TV for a `kroma://import` link (from the Camera app). On iPhone, Settings is
    /// a sheet too, so it closes first.
    func openSendToTV(link: URL) {
        guard let target = TVTransfer.target(link: link.absoluteString) else { return }
        #if os(iOS)
        if showSettings {
            showSettings = false
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                self.sendToTVTarget = target
            }
            return
        }
        #endif
        sendToTVTarget = target
    }
    var searchQuery = ""
    /// Live TV always starts on All channels, also with favorites (Alex, Dec 2026).
    var guideGroup = AppModel.allGroup
    /// Goes up each time the iPhone's Live TV tab is tapped while already open: the guide scrolls to the top and back to now.
    var liveTVReset = 0

    // MARK: Playlists
    private(set) var playlists: [Playlist] = []
    private(set) var activeID: String?
    private(set) var account: AccountInfo?
    /// The playlist for Live TV, Sports channels and the guide (an IPTV playlist when there is one).
    var active: Playlist? { playlists.first { $0.id == activeID } ?? playlists.first { $0.hasLiveTV } ?? playlists.first }

    /// Movies and Shows come from this source: an Xtream login or a Jellyfin server, picked with the pill on
    /// Movies and Shows (per device, UserDefaults `vod_source`). Home shows its rows next to the IPTV ones;
    /// the libraries themselves are never merged.
    private(set) var vodSourceID: String? = UserDefaults.standard.string(forKey: "vod_source")
    var vodSource: Playlist? {
        if let id = vodSourceID, let p = playlists.first(where: { $0.id == id && !$0.isM3U }) { return p }
        if let a = active, !a.isM3U { return a }
        return playlists.first { !$0.isM3U }
    }
    /// Everything that can fill Movies and Shows.
    var vodSources: [Playlist] { playlists.filter { !$0.isM3U } }

    /// The Jellyfin server whose other libraries (home videos, a second Movies library...) the Home ⌄ menu and the Mac
    /// sidebar list: the Movies/Shows source when it's a Jellyfin server, else the first Jellyfin server. Opening one
    /// of its libraries makes it the Movies/Shows source (its videos open the same movie pages).
    var libraryServer: Playlist? {
        if let v = vodSource, v.isJellyfin { return v }
        return playlists.first { $0.isJellyfin }
    }

    /// Before opening one of `libraryServer`'s libraries.
    func useLibraryServer() {
        if let s = libraryServer, s.id != vodSource?.id { setVodSource(s.id) }
    }

    func setVodSource(_ id: String) {
        let old = vodSource?.id
        vodSourceID = id
        UserDefaults.standard.set(id, forKey: "vod_source")
        vodSourceMaybeChanged(from: old)
    }

    /// Movies and Shows start over when their source changes (another playlist, or one removed).
    private func vodSourceMaybeChanged(from old: String?) {
        let now = vodSource?.id
        guard now != old else { return }
        vod.reset()
        if let now { loadHiddenVod(now) } else { hiddenVodCategories = [:] }
    }
    /// Playlists the TV app can use (Send to TV). Jellyfin servers aren't supported on the TV yet.
    /// Everything Send to TV can send (Xtream, M3U and Jellyfin; the TV signs in to Jellyfin itself).
    var tvPlaylists: [Playlist] { playlists }

    // MARK: Live TV
    private(set) var library = Library()
    /// Group (category) ids hidden in Settings > Channel groups, per playlist.
    private(set) var hiddenGroups: Set<String> = []
    /// Channels from groups that aren't hidden. Guide, Search and game matching all use this.
    private(set) var visibleChannels: [Channel] = []
    @ObservationIgnored private var visibleIndex: [Int] = []
    private(set) var channelsVersion = 0
    private(set) var liveSyncedAt: Date?
    private(set) var syncStates: [ContentKind: SyncState] = [.live: .idle, .movies: .idle, .series: .idle]
    private(set) var matcher: ChannelMatcher?
    var channels: [Channel] { visibleChannels }
    var allChannelCount: Int { library.channels.count }
    var categories: [ChannelCategory] { library.categories }

    // MARK: Favorites and recents
    private(set) var favorites: [Channel] = []
    private(set) var favoriteIDs: Set<String> = []
    private(set) var recents: [Channel] = []

    // MARK: Guide
    private(set) var epg: [String: EpgEntry] = [:]
    /// M3U guide (XMLTV) status, shown in Settings > Library.
    private(set) var guideState: SyncState = .idle
    private(set) var guideUpdated: Date?
    private(set) var guideChannelCount = 0
    private(set) var guideHasSource = false
    @ObservationIgnored private let guideCache = GuideCacheStore()
    @ObservationIgnored private var guideTask: Task<Void, Never>?
    @ObservationIgnored private var guideLoadedFor: String?
    @ObservationIgnored private var refreshedForGuideLinks: String?

    // MARK: Sports
    private(set) var games: [League: [Game]] = [:]
    private(set) var sportsLoading = false
    private(set) var sportsError: String?
    private(set) var sportsUpdated: Date?
    private(set) var favoriteTeams: Set<String> = []
    private(set) var teams: [League: [Team]] = [:]
    private(set) var teamsError: String?
    private(set) var showScores = true
    /// Settings > Player > Video engine (UserDefaults `engine_mode`; per device, not synced).
    private(set) var engineMode: EngineMode = .automatic

    // MARK: Appearance
    private(set) var accentName = Brand.presets[0].name
    var preset: AccentPreset { Brand.presets.first { $0.name == accentName } ?? Brand.presets[0] }
    var accent: Color { preset.color }
    var highlight: Color { preset.highlight }

    // MARK: Featured (top of Home)
    private(set) var featured = FeaturedSettings()
    /// Channel groups the Live TV slides come from, per playlist (empty = Favorites).
    private(set) var featuredGroupIDs: [String] = []

    init() {
        let session = XtreamClient.makeSession()
        xtream = XtreamClient(session: session)
        sportsClient = SportsClient(session: session)

        playlists = store.playlists()
        activeID = store.activeID
        favorites = store.load("favorites", as: [Channel].self) ?? []
        favoriteIDs = Set(favorites.map(\.id))
        recents = store.load("recents", as: [Channel].self) ?? []
        favoriteTeams = Set(store.load("favorite_teams", as: [String].self) ?? [])
        showScores = store.showScores
        engineMode = UserDefaults.standard.string(forKey: "engine_mode").flatMap(EngineMode.init(rawValue:)) ?? .automatic
        applyEngineMode()
        if let name = store.accentName, Brand.presets.contains(where: { $0.name == name }) { accentName = name }
        featured = store.load("featured_settings", as: FeaturedSettings.self) ?? FeaturedSettings()
        if let id = active?.id {
            hiddenGroups = Set(store.load("hidden_groups_\(id)", as: [String].self) ?? [])
            featuredGroupIDs = store.load("featured_groups_\(id)", as: [String].self) ?? []
        }
        if let id = vodSource?.id { loadHiddenVod(id) }

        vod.activePlaylist = { [weak self] in self?.vodSource }
        vod.downloads.playlist = { [weak self] id in self?.playlists.first { $0.id == id } }
        player.urlProvider = { [weak self] channel in self?.streamURL(for: channel) }
        player.headersProvider = { [weak self] channel in self?.streamHeaders(for: channel) ?? [:] }
        player.onTuned = { [weak self] channel in self?.noteWatched(channel) }
        player.resumePosition = { [weak self] channel in self?.vod.resumePosition(for: channel) }
        player.onVodProgress = { [weak self] channel, position, duration in
            self?.vod.progressChanged(channel, position: position, duration: duration)
        }
        player.onVodEnded = { [weak self] channel, position in
            self?.vod.playbackEnded(channel, position: position)
        }
        player.episodeAfter = { [weak self] channel in
            guard let self, let p = self.playlists.first(where: { $0.id == channel.playlistId }) else { return nil }
            return self.vod.episodeAfter(channel, playlist: p)
        }
        player.segmentsFor = { [weak self] channel in self?.vod.segments[channel.streamId] }
        // Audio and subtitles: Jellyfin's converted streams switch tracks on the server; the rest in the player.
        player.serverTracksFor = { [weak self] channel in self?.vod.serverTracks[channel.streamId] }
        player.serverTracksSwitch = { [weak self] channel, wanted in self?.vod.switchServerTracks(channel, to: wanted) }
        vod.preferredAudioLanguage = { [weak self] in self?.player.preferredAudioLanguage ?? AudioLanguage.saved() }
        vod.preferredSubtitleLanguage = { [weak self] in self?.player.preferredSubtitleLanguage }
        vod.onServerTracksFixed = { [weak self] channel in self?.player.replaceCurrent(channel) }
        player.onPictureInPictureStarted = { [weak self] in self?.showPlayer = false }
        #if os(iOS) && canImport(GoogleCast)
        // Only hands over references; the Cast kit itself starts when a player shows its Cast button.
        CastController.shared.player = player
        CastController.shared.mediaProvider = { [weak self] channel in self?.castMedia(for: channel) }
        #endif
        player.onRestoreFromPictureInPicture = { [weak self] in self?.showPlayer = true }
    }

    private func streamURL(for channel: Channel) -> URL? {
        // M3U channels carry their own address.
        if let s = channel.url { return URL(string: s) }
        guard let p = playlists.first(where: { $0.id == channel.playlistId }) else { return nil }
        return XtreamClient.streamURL(p, channel)
    }

    #if os(iOS) && canImport(GoogleCast)
    /// What a Chromecast plays for a channel or title (it fetches the stream itself, so no local files).
    func castMedia(for channel: Channel) -> CastMedia? {
        if channel.isVod, let p = jellyfinServer(for: channel), let entry = vod.playing(channel) {
            let itemId = entry.episode?.id ?? entry.item.itemId
            guard let url = JellyfinClient.castURL(p, itemId: itemId, deviceId: JellyfinDevice.current.id) else { return nil }
            return CastMedia(url: url, contentType: "application/x-mpegURL", live: false)
        }
        guard let url = streamURL(for: channel), !url.isFileURL else { return nil }
        let type: String
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v", "mov": type = "video/mp4"
        case "mkv": type = "video/x-matroska"
        case "ts": type = "video/mp2t"
        default: type = "application/x-mpegURL"
        }
        return CastMedia(url: url, contentType: type, live: !channel.isVod)
    }
    #endif

    /// Extra connection details some M3U channels need (iptv-org lists name them per channel).
    private func streamHeaders(for channel: Channel) -> [String: String] {
        var h: [String: String] = [:]
        if let ua = channel.userAgent, !ua.isEmpty { h["User-Agent"] = ua }
        if let ref = channel.referrer, !ref.isEmpty { h["Referer"] = ref }
        return h
    }

    // MARK: Launch

    #if DEBUG
    /// Screenshots only: the title page DemoMode opens.
    var demoTitle: VodItem?
    #endif

    /// Quick start: scores begin loading at once; saved channels come from disk; the provider is only
    /// asked for a fresh list when the saved one is old. Movies and Series are never touched here.
    func bootstrap() async {
        if booted { return }
        booted = true
        startSportsUpdates()
        // iCloud (iPhone ↔ Mac) starts a moment after launch, so it never delays the first screen.
        CloudSync.shared.onChange = { [weak self] in self?.cloudChanged() }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            CloudSync.shared.start()
            // Downloads still running when Kroma closed carry on (a small saved list, no network).
            try? await Task.sleep(for: .seconds(2))
            self.vod.downloads.loadIfNeeded()
        }
        await loadActive()
    }

    /// Back in the foreground: scores resume, and a channel list older than 12 hours refreshes quietly.
    func appBecameActive() {
        guard booted else { return }
        startSportsUpdates()
        CloudSync.shared.appBecameActive()
        if active?.hasLiveTV == true, Date().timeIntervalSince(liveSyncedAt ?? .distantPast) > 12 * 3600 {
            Task { await refreshLive() }
        } else if active?.isM3U == true, let updated = guideUpdated, Date().timeIntervalSince(updated) > 12 * 3600 {
            loadGuide(force: true)
        }
    }

    func appWentToBackground() {
        sportsLoop?.cancel()
        sportsLoop = nil
    }

    /// Keeps scores fresh everywhere (Home included): every 30 seconds while a game is live,
    /// every 2 minutes otherwise. Paused while the app is in the background.
    private func startSportsUpdates() {
        guard sportsLoop == nil else { return }
        sportsLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshSports()
                let wait: Double = self.anyLive ? 30 : 120
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    private func loadActive() async {
        // Jellyfin servers have no live channel list (yet): Movies and Shows load when opened.
        guard let p = active, p.hasLiveTV else { return }
        let cache = self.cache
        let hit = await Task.detached(priority: .userInitiated) { () -> (Library, Date)? in
            guard let saved = cache.load(playlistId: p.id) else { return nil }
            return (Library.build(saved.data), saved.savedAt)
        }.value
        if let hit { apply(hit.0, savedAt: hit.1) }

        let age = Date().timeIntervalSince(liveSyncedAt ?? .distantPast)
        if channels.isEmpty || age > 12 * 3600 {
            await refreshLive()
        }
    }

    func refreshLive() async {
        guard let p = active, p.hasLiveTV, syncStates[.live] != .syncing else { return }
        syncStates[.live] = .syncing
        let client = xtream
        let cache = self.cache
        do {
            let lib = try await Task.detached(priority: .userInitiated) { () async throws -> Library in
                let data: LiveData
                if p.isM3U {
                    data = try await client.fetchM3U(p).data
                } else {
                    data = try await client.fetchLive(p)
                }
                cache.save(data, playlistId: p.id)
                return Library.build(data)
            }.value
            apply(lib, savedAt: Date())
            syncStates[.live] = .idle
        } catch {
            syncStates[.live] = .failed(friendly(error))
        }
    }

    private func apply(_ lib: Library, savedAt: Date) {
        library = lib
        liveSyncedAt = savedAt
        refreshSnapshots()
        rebuildVisible()
        if active?.isM3U == true { loadGuide() }
    }

    /// Recomputes the visible channels after a sync or a change to hidden groups.
    private func rebuildVisible() {
        let hidden = hiddenGroups
        var idx: [Int] = []
        idx.reserveCapacity(library.channels.count)
        for (i, ch) in library.channels.enumerated() where !hidden.contains(ch.categoryId) { idx.append(i) }
        visibleIndex = idx
        visibleChannels = idx.map { library.channels[$0] }
        if guideGroup != Self.allGroup && guideGroup != Self.favoritesGroup && hidden.contains(guideGroup) {
            guideGroup = Self.allGroup
        }
        channelsVersion += 1
        matchCache.removeAll()
        matcher = nil

        // Game-to-channel matching is prepared in the background; counts appear when it's ready.
        let version = channelsVersion
        let list = visibleChannels
        Task.detached(priority: .utility) { [weak self] in
            let built = ChannelMatcher(channels: list)
            await MainActor.run {
                if let self, self.channelsVersion == version { self.matcher = built }
            }
        }
    }

    /// Keeps saved favorites and recents up to date with the fresh channel list.
    private func refreshSnapshots() {
        guard !favorites.isEmpty || !recents.isEmpty else { return }
        let byId = Dictionary(library.channels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        favorites = favorites.map { byId[$0.id] ?? $0 }
        recents = recents.map { byId[$0.id] ?? $0 }
    }

    func refreshAccount() async {
        // Account details (status, expiry, connections) only exist for Xtream logins.
        guard let p = active, p.isXtream else {
            account = nil
            return
        }
        account = try? await xtream.authenticate(p)
    }

    func friendly(_ error: Error) -> String {
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet: return "You're offline."
            case .timedOut: return "The server took too long to respond."
            case .cannotFindHost, .dnsLookupFailed: return "Can't find that server. Check the address."
            default: break
            }
        }
        return error.localizedDescription
    }

    // MARK: Playlists

    func addPlaylist(name: String, server: String, username: String, password: String) async -> String? {
        let trim = CharacterSet.whitespacesAndNewlines
        let s = server.trimmingCharacters(in: trim)
        let u = username.trimmingCharacters(in: trim)
        let p = password.trimmingCharacters(in: trim)
        let n = name.trimmingCharacters(in: trim)
        if s.isEmpty || u.isEmpty || p.isEmpty { return "Please fill in the server, username and password." }

        let playlist = Playlist(
            id: String(UUID().uuidString.prefix(8)).lowercased(),
            name: n.isEmpty ? "Playlist \(playlists.count + 1)" : n,
            server: XtreamClient.normalizeServer(s),
            username: u,
            password: p
        )
        do {
            let info = try await xtream.authenticate(playlist)
            if !info.ok { return info.message ?? "Login failed." }
            playlists.append(playlist)
            savePlaylists()
            account = info
            setActive(playlist.id)
            return nil
        } catch {
            return "Couldn't connect: \(friendly(error))"
        }
    }

    /// Saves changes to an existing playlist after checking the new details work. The playlist keeps
    /// its id, so favorites, hidden groups and recents stay attached to it.
    func updatePlaylist(_ old: Playlist, name: String, server: String, username: String, password: String,
                        link: String, guideLink: String) async -> String? {
        let trim = CharacterSet.whitespacesAndNewlines
        let n = name.trimmingCharacters(in: trim)
        var updated = old
        updated.name = n.isEmpty ? old.name : n
        do {
            if old.isJellyfin {
                let u = username.trimmingCharacters(in: trim)
                let s = server.trimmingCharacters(in: trim)
                if s.isEmpty || u.isEmpty { return "Please fill in the server address and username." }
                let changed = JellyfinClient.candidateAddresses(s).first != old.server || u != old.username
                // Signing in again needs the password; just renaming doesn't.
                if changed || !password.isEmpty {
                    let info = try await vod.jellyfin.findServer(s)
                    let login = try await vod.jellyfin.signIn(server: info, username: u, password: password)
                    updated.server = info.address
                    updated.username = u
                    updated.jellyfin = login
                }
            } else if old.isM3U {
                let l = link.trimmingCharacters(in: trim)
                if l.isEmpty { return "Please enter the playlist link." }
                let url = XtreamClient.normalizeLink(l)
                updated.server = url
                updated.m3uURL = url
                let g = guideLink.trimmingCharacters(in: trim)
                updated.epgURL = g.isEmpty ? nil : XtreamClient.normalizeLink(g)
                let result = try await xtream.fetchM3U(updated)
                if result.data.channels.isEmpty { return "That playlist has no channels Kroma can play." }
                cache.save(result.data, playlistId: old.id)
                guideCache.remove(playlistId: old.id) // links may have changed; rebuild the guide
            } else {
                let s = server.trimmingCharacters(in: trim)
                let u = username.trimmingCharacters(in: trim)
                let p = password.trimmingCharacters(in: trim)
                if s.isEmpty || u.isEmpty || p.isEmpty { return "Please fill in the server, username and password." }
                updated.server = XtreamClient.normalizeServer(s)
                updated.username = u
                updated.password = p
                let info = try await xtream.authenticate(updated)
                if !info.ok { return info.message ?? "Login failed." }
                // A different server or account: the saved channel list belongs to the old one.
                if updated.server != old.server || updated.username != old.username {
                    cache.remove(playlistId: old.id)
                }
            }
        } catch {
            if let j = error as? JellyfinError { return j.localizedDescription }
            return (old.isM3U ? "Couldn't load that playlist: " : "Couldn't connect: ") + friendly(error)
        }
        if let i = playlists.firstIndex(where: { $0.id == old.id }) { playlists[i] = updated }
        savePlaylists()
        if active?.id == old.id { setActive(old.id) }
        return nil
    }

    /// Signs in to a Jellyfin server and adds it as a source of its own (Movies and Shows come from it).
    func addJellyfinServer(name: String, server: String, username: String, password: String) async -> String? {
        let trim = CharacterSet.whitespacesAndNewlines
        let s = server.trimmingCharacters(in: trim)
        let u = username.trimmingCharacters(in: trim)
        if s.isEmpty || u.isEmpty { return "Please fill in the server address and username." }
        do {
            let info = try await vod.jellyfin.findServer(s)
            let login = try await vod.jellyfin.signIn(server: info, username: u, password: password)
            let n = name.trimmingCharacters(in: trim)
            let playlist = Playlist(
                id: String(UUID().uuidString.prefix(8)).lowercased(),
                name: n.isEmpty ? info.name : n,
                server: info.address,
                username: u,
                password: "",
                jellyfin: login
            )
            if let same = playlists.first(where: { CloudMerge.sameSource($0, playlist) }) {
                // Already added: refresh its sign-in instead of adding it twice.
                var refreshed = same
                refreshed.jellyfin = login
                if let i = playlists.firstIndex(where: { $0.id == same.id }) { playlists[i] = refreshed }
                savePlaylists()
                vod.reset()
                setVodSource(same.id)
                return nil
            }
            playlists.append(playlist)
            savePlaylists()
            // Live TV keeps using the IPTV playlist; Movies and Shows switch to the new server.
            if !playlists.contains(where: { $0.hasLiveTV }) { setActive(playlist.id) }
            setVodSource(playlist.id)
            return nil
        } catch let e as JellyfinError {
            return e.localizedDescription
        } catch {
            return "Couldn't connect: \(friendly(error))"
        }
    }

    /// Adds an M3U playlist (Free-TV, iptv-org, HDHomeRun, Plex...). It's downloaded once to check it.
    func addM3UPlaylist(name: String, link: String, guideLink: String) async -> String? {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Please enter the playlist link." }
        let url = XtreamClient.normalizeLink(trimmed)
        let guide = guideLink.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        let playlist = Playlist(
            id: id,
            name: n.isEmpty ? (URL(string: url)?.host ?? "Playlist \(playlists.count + 1)") : n,
            server: url,
            username: "",
            password: "",
            m3uURL: url,
            epgURL: guide.isEmpty ? nil : XtreamClient.normalizeLink(guide)
        )
        do {
            let result = try await xtream.fetchM3U(playlist)
            if result.data.channels.isEmpty { return "That playlist has no channels Kroma can play." }
            let saved = playlist
            cache.save(result.data, playlistId: saved.id)
            playlists.append(saved)
            savePlaylists()
            account = nil
            setActive(saved.id)
            return nil
        } catch {
            return "Couldn't load that playlist: \(friendly(error))"
        }
    }

    private func savePlaylists() {
        store.savePlaylists(playlists)
        CloudSync.shared.playlistsSaved(playlists)
    }

    // MARK: iCloud (Settings > iCloud)

    var iCloudSync: Bool = UserDefaults.standard.object(forKey: "icloud_sync") as? Bool ?? true {
        didSet { CloudSync.shared.setEnabled(iCloudSync) }
    }

    /// Something came in from the other device through iCloud: reload what was saved.
    private func cloudChanged() {
        let oldActive = active
        playlists = store.playlists()
        if let saved = store.activeID, playlists.contains(where: { $0.id == saved }) { activeID = saved }
        favorites = store.load("favorites", as: [Channel].self) ?? []
        favoriteIDs = Set(favorites.map(\.id))
        recents = store.load("recents", as: [Channel].self) ?? []
        favoriteTeams = Set(store.load("favorite_teams", as: [String].self) ?? [])
        showScores = store.showScores
        if let name = store.accentName, Brand.presets.contains(where: { $0.name == name }) { accentName = name }
        featured = store.load("featured_settings", as: FeaturedSettings.self) ?? FeaturedSettings()
        let follow = UserDefaults.standard.object(forKey: "vod_follow_groups") as? Bool ?? true
        if follow != vodFollowsGroups { vodFollowsGroups = follow }

        guard let now = active else {
            // Every playlist was removed on the other device.
            if oldActive != nil {
                activeID = nil
                store.activeID = nil
                library = Library()
                visibleChannels = []
                visibleIndex = []
                hiddenGroups = []
                liveSyncedAt = nil
                account = nil
                channelsVersion += 1
                player.stop()
                showPlayer = false
            }
            return
        }
        // A new playlist to use (first one from the other device), or the one in use changed its login.
        if oldActive?.id != now.id || oldActive?.server != now.server || oldActive?.username != now.username
            || oldActive?.password != now.password || oldActive?.m3uURL != now.m3uURL
            || oldActive?.jellyfin != now.jellyfin {
            setActive(now.id)
            return
        }
        let hidden = Set(store.load("hidden_groups_\(now.id)", as: [String].self) ?? [])
        featuredGroupIDs = store.load("featured_groups_\(now.id)", as: [String].self) ?? []
        if let v = vodSource?.id {
            loadHiddenVod(v)
            vod.reloadResumes(v)
        }
        if hidden != hiddenGroups {
            hiddenGroups = hidden
            rebuildVisible()
        }
    }

    func setActive(_ id: String) {
        let oldVod = vodSource?.id
        activeID = id
        store.activeID = id
        library = Library()
        visibleChannels = []
        visibleIndex = []
        hiddenGroups = Set(store.load("hidden_groups_\(id)", as: [String].self) ?? [])
        featuredGroupIDs = store.load("featured_groups_\(id)", as: [String].self) ?? []
        vodSourceMaybeChanged(from: oldVod)
        liveSyncedAt = nil
        account = nil
        epg.removeAll()
        guideTask?.cancel()
        guideTask = nil
        guideLoadedFor = nil
        guideState = .idle
        guideUpdated = nil
        guideChannelCount = 0
        matcher = nil
        matchCache.removeAll()
        channelsVersion += 1
        guideGroup = Self.allGroup
        Task { await loadActive() }
    }

    func removePlaylist(_ id: String) {
        if let p = playlists.first(where: { $0.id == id }), p.isJellyfin {
            // Signs this device out on the server (its token stops working). Best effort.
            let client = vod.jellyfin
            Task.detached(priority: .utility) { await client.signOut(p) }
        }
        let oldVod = vodSource?.id
        playlists.removeAll { $0.id == id }
        savePlaylists()
        if vodSourceID == id {
            vodSourceID = nil
            UserDefaults.standard.removeObject(forKey: "vod_source")
        }
        vodSourceMaybeChanged(from: oldVod)
        cache.remove(playlistId: id)
        guideCache.remove(playlistId: id)
        vod.removePlaylist(id)
        UserDefaults.standard.removeObject(forKey: "hidden_groups_\(id)")
        UserDefaults.standard.removeObject(forKey: "featured_groups_\(id)")
        for k in [ContentKind.movies, .series] { UserDefaults.standard.removeObject(forKey: "hidden_vod_\(k.rawValue)_\(id)") }
        favorites.removeAll { $0.playlistId == id }
        recents.removeAll { $0.playlistId == id }
        favoriteIDs = Set(favorites.map(\.id))
        persistFavorites()
        store.save(recents, key: "recents")
        if activeID == id || !playlists.contains(where: { $0.id == activeID }) {
            if let next = playlists.first {
                setActive(next.id)
            } else {
                activeID = nil
                store.activeID = nil
                library = Library()
                visibleChannels = []
                visibleIndex = []
                hiddenGroups = []
                liveSyncedAt = nil
                account = nil
                channelsVersion += 1
                player.stop()
                showPlayer = false
            }
        }
    }

    // MARK: Channels

    func channels(inGroup id: String) -> [Channel] {
        switch id {
        case Self.favoritesGroup: return favorites
        case Self.allGroup: return visibleChannels
        default: return visibleChannels.filter { $0.categoryId == id }
        }
    }

    func groupName(_ id: String) -> String {
        switch id {
        case Self.favoritesGroup: return "Favorites"
        case Self.allGroup: return "All channels"
        default: return library.categories.first { $0.id == id }?.name ?? "Channels"
        }
    }

    /// Whole-word search over visible channels ("|us|" finds |US| channels, not "Museum").
    /// Runs off the main thread; the word lists were prepared when the channels loaded.
    func search(_ query: String) async -> [Channel] {
        let idx = visibleIndex
        let lib = library
        return await Task.detached(priority: .userInitiated) { () -> [Channel] in
            let words = idx.map { lib.words[$0] }
            let squashed = idx.map { lib.normalizedNames[$0] }
            return ChannelSearch.search(query: query, words: words, squashed: squashed).map { lib.channels[idx[$0]] }
        }.value
    }

    // MARK: Channel groups

    /// Groups that have channels, in the provider's order.
    var groupsWithChannels: [ChannelCategory] {
        library.categories.filter { (library.counts[$0.id] ?? 0) > 0 }
    }

    func isGroupVisible(_ id: String) -> Bool { !hiddenGroups.contains(id) }

    func setGroups(_ ids: [String], visible: Bool) {
        if visible { hiddenGroups.subtract(ids) } else { hiddenGroups.formUnion(ids) }
        if let id = active?.id { store.save(Array(hiddenGroups), key: "hidden_groups_\(id)") }
        rebuildVisible()
    }

    // MARK: Movies and Shows follow channel groups

    /// When on, a country whose live groups are all hidden is hidden in Movies and Shows too
    /// (Settings > Library > Channel groups).
    var vodFollowsGroups: Bool = UserDefaults.standard.object(forKey: "vod_follow_groups") as? Bool ?? true {
        didSet { UserDefaults.standard.set(vodFollowsGroups, forKey: "vod_follow_groups") }
    }

    /// Country tags ("NL", "FR"...) whose live groups are all hidden.
    var hiddenCountryTags: Set<String> {
        guard vodFollowsGroups, !hiddenGroups.isEmpty else { return [] }
        return Set(groupPrefixes().filter { $0.ids.allSatisfy { hiddenGroups.contains($0) } }.map(\.tag))
    }

    // Movie and show categories hidden by hand (Settings > Library > Movie / Show categories),
    // per playlist in UserDefaults `hidden_vod_<movies|series>_<playlistId>`.
    private(set) var hiddenVodCategories: [ContentKind: Set<String>] = [:]

    private func loadHiddenVod(_ playlistId: String) {
        for k in [ContentKind.movies, .series] {
            hiddenVodCategories[k] = Set(store.load("hidden_vod_\(k.rawValue)_\(playlistId)", as: [String].self) ?? [])
        }
    }

    func isVodCategoryShown(_ kind: ContentKind, _ id: String) -> Bool { !(hiddenVodCategories[kind] ?? []).contains(id) }

    func setVodCategories(_ kind: ContentKind, _ ids: [String], visible: Bool) {
        var set = hiddenVodCategories[kind] ?? []
        if visible { set.subtract(ids) } else { set.formUnion(ids) }
        hiddenVodCategories[kind] = set
        if let id = vodSource?.id { store.save(Array(set), key: "hidden_vod_\(kind.rawValue)_\(id)") }
    }

    /// Categories shown in Movies/Shows: not hidden by hand, and not in a country hidden in Channel groups.
    func visibleVodCategories(_ kind: ContentKind) -> [ChannelCategory] {
        let cats = vod.categories[kind] ?? []
        let ids = hiddenVodCategories[kind] ?? []
        let tags = hiddenCountryTags
        guard !ids.isEmpty || !tags.isEmpty else { return cats }
        return cats.filter { c in
            !ids.contains(c.id) && (ChannelSearch.groupPrefix(c.name).map { !tags.contains($0) } ?? true)
        }
    }

    func visibleVodItems(_ items: [VodItem]) -> [VodItem] {
        let tags = hiddenCountryTags
        let byHand = hiddenVodCategories
        guard !tags.isEmpty || byHand.values.contains(where: { !$0.isEmpty }) else { return items }
        var names: [String: String] = [:]
        if !tags.isEmpty {
            for k in [ContentKind.movies, .series] {
                for c in vod.categories[k] ?? [] { names["\(k.rawValue):\(c.id)"] = c.name }
            }
        }
        return items.filter { item in
            if byHand[item.kind]?.contains(item.categoryId) == true { return false }
            guard let name = names["\(item.kind.rawValue):\(item.categoryId)"],
                  let tag = ChannelSearch.groupPrefix(name) else { return true }
            return !tags.contains(tag)
        }
    }

    func isVodItemVisible(_ item: VodItem) -> Bool { !visibleVodItems([item]).isEmpty }

    /// Region tags found in group names ("US", "FR", ...) with their group ids, biggest first.
    func groupPrefixes() -> [(tag: String, ids: [String])] {
        var map: [String: [String]] = [:]
        for c in groupsWithChannels {
            if let tag = ChannelSearch.groupPrefix(c.name) { map[tag, default: []].append(c.id) }
        }
        return map.map { ($0.key, $0.value) }.sorted { a, b in
            a.ids.count != b.ids.count ? a.ids.count > b.ids.count : a.tag < b.tag
        }
    }

    // MARK: Favorites and recents

    func isFavorite(_ ch: Channel) -> Bool { favoriteIDs.contains(ch.id) }

    func toggleFavorite(_ ch: Channel) {
        if ch.isVod { return }
        if favoriteIDs.contains(ch.id) {
            favorites.removeAll { $0.id == ch.id }
            favoriteIDs.remove(ch.id)
        } else {
            favorites.append(ch)
            favoriteIDs.insert(ch.id)
        }
        persistFavorites()
    }

    private func persistFavorites() {
        store.save(favorites, key: "favorites")
    }

    /// Settings > History and the Recently watched card menu.
    func clearRecents() {
        recents = []
        store.save(recents, key: "recents")
    }

    func removeRecent(_ ch: Channel) {
        recents.removeAll { $0.id == ch.id }
        store.save(recents, key: "recents")
    }

    private func noteWatched(_ ch: Channel) {
        if ch.isVod { return } // movies and episodes have their own Continue watching
        recents.removeAll { $0.id == ch.id }
        recents.insert(ch, at: 0)
        if recents.count > 20 { recents.removeLast(recents.count - 20) }
        store.save(recents, key: "recents")
    }

    // MARK: Playback

    func play(_ channel: Channel, in queue: [Channel]) {
        vod.pauseForPlayback()
        if player.current?.id == channel.id {
            showPlayer = true
            return
        }
        if let i = queue.firstIndex(where: { $0.id == channel.id }) {
            player.start(queue: queue, index: i)
        } else {
            player.start(queue: [channel], index: 0)
        }
        showPlayer = true
    }

    /// Plays a movie or an episode (a queue of episodes lets CH+/CH- move between them).
    /// `shuffled`: the queue is a show's shuffle. Anything else picked by hand puts the show back in its normal order.
    func playVod(_ queue: [Channel], index: Int, fromStart: Bool = false, shuffled: Bool = false) {
        guard queue.indices.contains(index) else { return }
        vod.pauseForPlayback()
        let target = queue[index]
        if !shuffled { vod.endShuffle(target) }
        if player.current?.id == target.id {
            // Already playing: only what comes after it can change.
            if queue.count > 1 { player.surroundCurrent(with: queue) }
            if fromStart { player.seek(to: 0) }
            showPlayer = true
            return
        }
        if fromStart { vod.startOver(target) }
        player.start(queue: queue, index: index)
        showPlayer = true
    }

    /// Continue watching (and a show page's Resume): starts the title at once, then lines up the episodes around it,
    /// in the show's shuffled order if that's how it was being watched (here or on another device).
    func resumeVod(_ item: VodItem, episode: Episode?) {
        guard let p = vodSource else { return }
        let sid = VodModel.streamId(item, episode)
        if let c = player.current, c.playlistId == p.id, c.streamId == sid {
            showPlayer = true
            return
        }
        guard let ch = vod.channel(for: item, episode: episode, playlist: p) else { return }
        vod.pauseForPlayback()
        player.start(queue: [ch], index: 0)
        showPlayer = true
        guard let episode else { return }
        Task { [weak self] in
            guard let list = await self?.vod.episodesAround(episode, of: item, playlist: p) else { return }
            guard let self, self.player.current?.id == ch.id else { return }
            // The playing one keeps its own channel (building it again would start a second session on the server).
            let channels = list.compactMap { ep in
                ep.id == episode.id ? ch : self.vod.channel(for: item, episode: ep, playlist: p)
            }
            self.player.surroundCurrent(with: channels, carryOn: true)
        }
    }

    func stopPlayback() {
        player.stop()
        showPlayer = false
    }

    // MARK: Guide

    private func isFresh(_ e: EpgEntry?) -> Bool {
        guard let e else { return false }
        let age = Date().timeIntervalSince(e.fetched)
        return age < (e.failed ? 5 * 60 : 30 * 60)
    }

    /// Loads guide data for one channel when it's missing or stale. At most 4 requests run at once.
    func ensureEpg(_ ch: Channel) async {
        if let p = playlists.first(where: { $0.id == ch.playlistId }), p.isM3U {
            // M3U guides come from XMLTV files, loaded for the whole playlist at once.
            if guideLoadedFor != p.id && guideTask == nil { loadGuide() }
            return
        }
        guard let eid = ch.epgId, !eid.isEmpty,
              let p = playlists.first(where: { $0.id == ch.playlistId }) else { return }
        if isFresh(epg[ch.id]) { return }
        await limiter.acquire()
        if Task.isCancelled || isFresh(epg[ch.id]) {
            await limiter.release()
            return
        }
        let client = xtream
        var entry: EpgEntry?
        do {
            let programs = try await client.shortEpg(p, streamId: ch.streamId)
            entry = EpgEntry(programs: programs, fetched: Date(), failed: false)
        } catch {
            // A row scrolling off screen cancels its request; that isn't a failure.
            if !Task.isCancelled { entry = EpgEntry(programs: [], fetched: Date(), failed: true) }
        }
        await limiter.release()
        guard let entry else { return }
        if epg.count > 800 {
            for key in epg.keys.prefix(200) { epg.removeValue(forKey: key) }
        }
        epg[ch.id] = entry
    }

    // MARK: M3U guide (XMLTV)

    /// Starts the M3U guide over, for example after the shown groups changed (which changes which
    /// guide files are needed).
    func reloadGuide() {
        guideTask?.cancel()
        guideTask = nil
        loadGuide(force: true)
    }

    #if DEBUG
    /// Screenshot workflow only.
    func demoSetRecents(_ list: [Channel]) {
        recents = list
        store.save(recents, key: "recents")
    }
    #endif

    /// Which guide files to use: a link you typed wins; otherwise the playlist's own list, cut down to
    /// the countries of the channels you've kept shown (Free-TV lists 100+ files).
    private func guideSources(for p: Playlist) -> [String] {
        let header = library.guideURLs
        if let typed = p.epgURL, !typed.isEmpty, !header.contains(typed) {
            return typed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("http") }
        }
        let urls = header.isEmpty ? [p.epgURL].compactMap { $0 } : header
        return XMLTV.chooseSources(urls: urls, countries: XMLTV.countryCodes(of: visibleChannels))
    }

    /// Shows the saved guide right away, and downloads a fresh one when it's missing, older than
    /// 12 hours, or `force` is set. Runs in the background; never holds up the app.
    func loadGuide(force: Bool = false) {
        guard let p = active, p.isM3U, guideTask == nil else { return }
        // Playlists saved before guide support didn't keep their guide links: download the playlist
        // once more to get them (this calls loadGuide again when done).
        if library.guideURLs.isEmpty, refreshedForGuideLinks != p.id, !library.channels.isEmpty {
            refreshedForGuideLinks = p.id
            Task { await refreshLive() }
            return
        }
        let sources = guideSources(for: p)
        guideHasSource = !sources.isEmpty
        let channels = library.channels
        let store = guideCache
        let session = xtream.session
        guideTask = Task { [weak self] in
            // 1. The saved guide, if any (instant).
            let saved = await Task.detached(priority: .userInitiated) { store.load(playlistId: p.id) }.value
            if let saved, let self, self.active?.id == p.id {
                self.applyGuide(saved.programs, savedAt: saved.savedAt, for: p.id)
            }
            let stale = saved.map { Date().timeIntervalSince($0.savedAt) > 12 * 3600 } ?? true
            guard force || stale else {
                self?.guideTask = nil
                return
            }
            guard !sources.isEmpty else {
                if let self, self.active?.id == p.id {
                    self.applyGuide([:], savedAt: nil, for: p.id)
                    self.guideTask = nil
                }
                return
            }
            // 2. Download and read the guide files, one at a time, off the main thread.
            self?.guideState = .syncing
            let result = await Task.detached(priority: .utility) { () -> (programs: [String: [Program]], failures: Int) in
                let matcher = XMLTV.Matcher(channels: channels)
                let now = Date()
                var guide: [String: [Program]] = [:]
                var failures = 0
                for s in sources {
                    if Task.isCancelled { break }
                    guard let url = URL(string: s),
                          let fetched = try? await session.data(from: url),
                          (fetched.1 as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                          let xml = XMLTV.gunzipIfNeeded(fetched.0) else {
                        failures += 1
                        continue
                    }
                    XMLTV.parse(xml, matcher: matcher, from: now.addingTimeInterval(-XMLTV.lookBack),
                                to: now.addingTimeInterval(XMLTV.lookAhead), into: &guide)
                }
                XMLTV.tidy(&guide)
                return (guide, failures)
            }.value
            guard let self, !Task.isCancelled, self.active?.id == p.id else { return }
            if result.failures == sources.count {
                self.guideState = .failed("Couldn't download the guide.")
            } else {
                store.save(result.programs, playlistId: p.id)
                self.applyGuide(result.programs, savedAt: Date(), for: p.id)
                self.guideState = .idle
            }
            self.guideTask = nil
        }
    }

    /// Puts the guide on every channel of the playlist (channels it doesn't cover show "No guide info").
    private func applyGuide(_ programs: [String: [Program]], savedAt: Date?, for playlistId: String) {
        let now = Date()
        var next = epg
        for ch in library.channels where ch.playlistId == playlistId {
            next[ch.id] = EpgEntry(programs: programs[ch.id] ?? [], fetched: now, failed: false)
        }
        epg = next
        guideLoadedFor = playlistId
        guideUpdated = savedAt
        guideChannelCount = programs.values.filter { !$0.isEmpty }.count
    }

    /// The program on now and the one after it, if the guide has them.
    func nowNext(_ ch: Channel, at now: Date = Date()) -> (now: Program?, next: Program?) {
        guard let list = epg[ch.id]?.programs else { return (nil, nil) }
        if let i = list.firstIndex(where: { $0.isOn(at: now) }) {
            return (list[i], i + 1 < list.count ? list[i + 1] : nil)
        }
        return (nil, list.first { $0.start > now })
    }

    // MARK: Sports

    func refreshSports() async {
        if sportsLoading { return }
        sportsLoading = true
        defer { sportsLoading = false }
        let client = sportsClient
        var next = games
        var failures = 0
        await withTaskGroup(of: (League, [Game]?).self) { group in
            for league in League.allCases {
                group.addTask { (league, try? await client.games(for: league)) }
            }
            for await (league, result) in group {
                if let result { next[league] = result } else { failures += 1 }
            }
        }
        games = next
        matchCache.removeAll()
        sportsError = failures == League.allCases.count ? "Couldn't reach the scores service." : nil
        sportsUpdated = Date()
    }

    var anyLive: Bool { games.values.contains { list in list.contains { $0.state == .live } } }

    func sorted(_ list: [Game]) -> [Game] {
        list.sorted { a, b in
            func rank(_ g: Game) -> Int {
                switch g.state {
                case .live: return 0
                case .pre: return 1
                case .post: return 2
                }
            }
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            return a.state == .post ? a.start > b.start : a.start < b.start
        }
    }

    func liveGames() -> [Game] { sorted(games.values.flatMap { $0 }.filter { $0.state == .live }) }

    func myGames() -> [Game] { sorted(games.values.flatMap { $0 }.filter { $0.involves(favoriteTeams) }) }

    /// The short summary on Home: live games (your teams first), or what's coming up if nothing is live.
    func homeGames() -> (title: String, games: [Game]) {
        let live = liveGames()
        if !live.isEmpty {
            let mine = live.filter { $0.involves(favoriteTeams) }
            let others = live.filter { !$0.involves(favoriteTeams) }
            return ("Live now", Array((mine + others).prefix(4)))
        }
        let upcoming = sorted(games.values.flatMap { $0 }.filter { $0.state == .pre })
        let mine = upcoming.filter { $0.involves(favoriteTeams) }
        return ("Coming up", Array((mine + upcoming.filter { !$0.involves(favoriteTeams) }).prefix(3)))
    }

    /// The freshest copy of a game (scores update while a detail screen is open).
    func currentGame(_ game: Game) -> Game {
        games[game.league]?.first { $0.gameId == game.gameId } ?? game
    }

    func channels(for game: Game) -> [Channel] {
        guard let matcher else { return [] }
        let key = game.id + "|" + game.networks.joined(separator: ",")
        if let hit = matchCache[key] { return hit }
        let found = matcher.match(game)
        matchCache[key] = found
        return found
    }

    func loadTeams(_ league: League) async {
        if teams[league] != nil { return }
        teamsError = nil
        let client = sportsClient
        do {
            teams[league] = try await client.teams(for: league)
        } catch {
            teamsError = "Couldn't load teams: \(friendly(error))"
        }
    }

    func isFavoriteTeam(_ t: Team) -> Bool { favoriteTeams.contains(t.key) }

    func toggleTeam(_ t: Team) {
        if favoriteTeams.contains(t.key) { favoriteTeams.remove(t.key) } else { favoriteTeams.insert(t.key) }
        store.save(Array(favoriteTeams), key: "favorite_teams")
    }

    func setShowScores(_ value: Bool) {
        showScores = value
        store.showScores = value
    }

    func setEngineMode(_ mode: EngineMode) {
        engineMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "engine_mode")
        applyEngineMode()
    }

    private func applyEngineMode() {
        player.engineMode = engineMode
        // With the FFmpeg engine, MKV/AVI movies play here too instead of being marked "Plays on your TV".
        VodFormat.ffmpegAvailable = FFmpegPlayback.isAvailable && engineMode != .appleOnly
    }

    // MARK: Appearance

    func setAccent(_ p: AccentPreset) {
        accentName = p.name
        store.accentName = p.name
    }

    // MARK: Featured

    func setFeatured(_ s: FeaturedSettings) {
        featured = s
        store.save(s, key: "featured_settings")
    }

    func setFeaturedGroups(_ ids: [String]) {
        featuredGroupIDs = ids
        if let id = active?.id { store.save(ids, key: "featured_groups_\(id)") }
    }
}
