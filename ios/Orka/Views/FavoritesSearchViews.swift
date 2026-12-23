import SwiftUI
import OrkaCore

struct FavoritesView: View {
    var body: some View {
        NavigationStack {
            FavoritesList().navigationDestination(for: VodItem.self) { VodDetailView(item: $0) }
        }
    }
}

/// The favorites list itself (Home's "See all" and Home ⌄ > Favorites push it on iPhone, where Favorites has no tab):
/// favorite channels, plus the Jellyfin server's favorite movies, shows and episodes.
struct FavoritesList: View {
    @Environment(AppModel.self) private var model

    private var server: Playlist? {
        if let p = model.vodSource, p.isJellyfin { return p }
        return model.playlists.first(where: \.isJellyfin)
    }

    var body: some View {
        let movies = server == nil ? [] : (model.vod.serverFavorites[.movies] ?? [])
        let shows = server == nil ? [] : (model.vod.serverFavorites[.series] ?? [])
        let episodes = server == nil ? [] : model.vod.favoriteEpisodes
        let nothing = model.favorites.isEmpty && movies.isEmpty && shows.isEmpty && episodes.isEmpty
        ScrollView {
            if nothing {
                VStack(spacing: 10) {
                    Image(systemName: "heart").font(.largeTitle).foregroundStyle(.secondary)
                    Text("No favorites yet").font(.headline)
                    Text(server == nil
                         ? "Touch and hold any channel, then choose Add to Favorites."
                         : "Touch and hold any channel or episode, or tap the heart on a movie or show.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(.top, 80)
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 22) {
                    if !movies.isEmpty { VodShelf(title: "Movies", items: movies, seeAll: nil) }
                    if !shows.isEmpty { VodShelf(title: "Shows", items: shows, seeAll: nil) }
                    if let p = server, !episodes.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionHeader(title: "Episodes", actionTitle: nil, action: nil).padding(.horizontal, 16)
                            ForEach(episodes.indices, id: \.self) { i in
                                if let ep = episodes[i].episode { FavoriteEpisodeRow(entry: episodes[i], episode: ep, playlist: p) }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    if !model.favorites.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            if !(movies.isEmpty && shows.isEmpty && episodes.isEmpty) {
                                SectionHeader(title: "Channels", actionTitle: nil, action: nil)
                            }
                            LazyVStack(spacing: 8) {
                                ForEach(model.favorites) { channel in
                                    ChannelRow(channel: channel, queue: model.favorites)
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .miniPlayerInset()
        .background(OrkaBackground())
        .tabOrPageTitle("Favorites")
        .task(id: server?.id) { if let server { model.vod.loadFavorites(playlist: server) } }
    }
}

/// One favorite episode: plays it; touch and hold to open its show or remove the heart.
private struct FavoriteEpisodeRow: View {
    @Environment(AppModel.self) private var model
    let entry: JellyfinEntry
    let episode: Episode
    let playlist: Playlist

    var body: some View {
        Button {
            if let ch = model.vod.channel(for: entry.item, episode: episode, playlist: playlist) {
                model.playVod([ch], index: 0)
            }
        } label: {
            HStack(spacing: 12) {
                RemoteImage(url: (episode.image ?? entry.item.poster).flatMap(URL.init(string:)), fill: true) {
                    Color.white.opacity(0.06)
                }
                .frame(width: 112, height: 63)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.item.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text("S\(episode.season) · E\(episode.number) · \(episode.title)")
                        .font(.subheadline.weight(.semibold)).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "heart.fill").font(.caption).foregroundStyle(Brand.live)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            NavigationLink(value: entry.item) { Label("Go to show", systemImage: "tv") }
            Button(role: .destructive) {
                model.vod.toggleFavorite(episode, playlist: playlist)
            } label: {
                Label("Remove from favorites", systemImage: "heart.slash")
            }
        }
    }
}

/// Mac: the Search sidebar item. iPhone: pushed from the magnifying glass on each tab (`searchButton()`).
struct SearchView: View {
    var body: some View {
        NavigationStack {
            SearchResults(autoFocus: false)
                .navigationDestination(for: VodItem.self) { VodDetailView(item: $0) }
        }
    }
}

struct SearchResults: View {
    var autoFocus: Bool
    @Environment(AppModel.self) private var model
    @State private var searchActive = false
    @State private var results: [Channel] = []
    @State private var movies: [VodItem] = []
    @State private var shows: [VodItem] = []

    var body: some View {
        @Bindable var model = model
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if model.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("Search all your channels by name. Try ESPN, Fox or NBC.")
                            .foregroundStyle(.secondary)
                            .padding(.top, 24)
                    } else if results.isEmpty && movies.isEmpty && shows.isEmpty {
                        Text("No channels match \"\(model.searchQuery)\".")
                            .foregroundStyle(.secondary)
                            .padding(.top, 24)
                    } else {
                        if !movies.isEmpty {
                            VodShelf(title: "Movies", items: movies, seeAll: nil).padding(.horizontal, -16)
                        }
                        if !shows.isEmpty {
                            VodShelf(title: "Shows", items: shows, seeAll: nil).padding(.horizontal, -16)
                        }
                        if !results.isEmpty {
                            Text("\(results.count) channels").font(.footnote).foregroundStyle(.secondary)
                        }
                        LazyVStack(spacing: 8) {
                            ForEach(results) { channel in
                                ChannelRow(channel: channel, queue: results)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .miniPlayerInset()
            .background(OrkaBackground())
            .modifier(SearchTitle(isTab: !autoFocus))
            .searchable(text: $model.searchQuery, isPresented: $searchActive, prompt: "Channels, movies and shows")
            .onAppear { if autoFocus && model.searchQuery.isEmpty { searchActive = true } }
            .task(id: model.searchQuery) {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
                let found = await model.search(model.searchQuery)
                if !Task.isCancelled { results = found }
                // Movies and Shows come from the saved catalog, once it has been downloaded.
                let q = model.searchQuery.trimmingCharacters(in: .whitespaces)
                var m: [VodItem] = []
                var sh: [VodItem] = []
                if q.count >= 2 {
                    m = await model.vod.search(.movies, q, playlist: model.vodSource)
                    sh = await model.vod.search(.series, q, playlist: model.vodSource)
                }
                if !Task.isCancelled { movies = model.visibleVodItems(m); shows = model.visibleVodItems(sh) }
            }
    }
}

/// Search is a tab title when it is a tab, a small centered one when opened from another tab's magnifying glass.
private struct SearchTitle: ViewModifier {
    let isTab: Bool

    func body(content: Content) -> some View {
        if isTab {
            content.tabTitle("Search")
        } else {
            content.navigationTitle("Search").inlineNavigationTitle()
        }
    }
}

/// Opens Search inside the current tab (the iPhone tab bar has room for five tabs, so Search isn't one).
struct SearchRoute: Hashable {}

extension View {
    /// iPhone: a magnifying glass at the top right that opens Search. `vodPages` registers the movie/show
    /// pages search results open (skip it where the screen already does).
    func searchButton(vodPages: Bool = true) -> some View {
        modifier(SearchButtonModifier(vodPages: vodPages, accessory: nil))
    }

    /// Same, with the screen's own top-right button. Search always stays the right-most button, and the two
    /// are separate glass circles (like Search and Settings on Home), not one shared capsule (Alex, Dec 2026).
    func searchButton<A: View>(vodPages: Bool = true, @ViewBuilder accessory: () -> A) -> some View {
        modifier(SearchButtonModifier(vodPages: vodPages, accessory: AnyView(accessory())))
    }
}

struct SearchButtonModifier: ViewModifier {
    let vodPages: Bool
    let accessory: AnyView?
    /// With the Library layout Search is the round tab-bar button, so no extra button here.
    @AppStorage(TabLayout.key) private var tabLayout: TabLayout = .separate

    func body(content: Content) -> some View {
        #if os(iOS)
        let base = content
            .toolbar {
                if let accessory {
                    ToolbarItem(placement: .trailingBar) { accessory }
                }
                // iPad: Search is a tab of its own (top bar and sidebar), so no extra button (Alex, Dec 2026).
                if tabLayout == .separate && !Device.isPad {
                    if accessory != nil {
                        ToolbarSpacer(.fixed, placement: .trailingBar)
                    }
                    ToolbarItem(placement: .trailingBar) {
                        NavigationLink(value: SearchRoute()) {
                            Image(systemName: "magnifyingglass")
                        }
                        .accessibilityLabel("Search")
                    }
                }
            }
            .navigationDestination(for: SearchRoute.self) { _ in SearchResults(autoFocus: true) }
        if vodPages {
            base.navigationDestination(for: VodItem.self) { VodDetailView(item: $0) }
        } else {
            base
        }
        #else
        content
            .toolbar {
                if let accessory {
                    ToolbarItem(placement: .trailingBar) { accessory }
                }
            }
        #endif
    }
}
