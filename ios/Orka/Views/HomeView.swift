import SwiftUI
import OrkaCore

/// The front door: the featured slider, then live games, what you watched lately, and your favorites.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var path = NavigationPath()
    @AppStorage(TabLayout.key) private var tabLayout: TabLayout = .separate
    #if os(iOS)
    @State private var homeMenuOpener = ArrowMenuOpener()
    @State private var homeWordWidth: CGFloat = 0
    #endif

    /// iPhone: Favorites moved off the tab bar (Movies and Shows took its place), so push it here.
    private func showFavorites() {
        #if os(macOS)
        model.tab = .favorites
        #else
        path.append(FavoritesRoute())
        #endif
    }

    private func showDownloads() {
        #if os(macOS)
        model.tab = .downloads
        #else
        path.append(DownloadsRoute())
        #endif
    }

    private func showLibrary(_ lib: JellyfinMediaLibrary) {
        model.useLibraryServer()
        #if os(macOS)
        model.openLibrary = lib
        model.tab = .otherLibrary
        #else
        path.append(LibraryRoute(library: lib))
        #endif
    }

    var body: some View {
        let items = model.featuredItems()
        let showFeatured = model.featured.enabled && (!items.isEmpty || model.featuredLoading)
        let spotlight = showFeatured && model.featured.style == .spotlight
        NavigationStack(path: $path) {
            Group {
                #if os(iOS)
                if spotlight {
                    spotlightPage(items)
                } else {
                    standardPage(items, compact: showFeatured)
                }
                #else
                standardPage(items, compact: showFeatured, macSpotlight: spotlight)
                #endif
            }
            .miniPlayerInset()
            .background(OrkaBackground())
            .refreshable { await model.refreshSports() }
            .modifier(FeaturedGuideLoader())
            .navigationDestination(for: Game.self) { GameDetailView(game: $0) }
            .navigationDestination(for: FavoritesRoute.self) { _ in FavoritesList() }
            .navigationDestination(for: DownloadsRoute.self) { _ in DownloadsView() }
            .navigationDestination(for: LibraryRoute.self) { LibraryPageView(library: $0.library, folder: $0.folder) }
            .navigationDestination(for: VodItem.self) { VodDetailView(item: $0) }
            // iPad: Settings is in the sidebar (and Search a tab), so no buttons here (Alex, Dec 2026).
            .modifier(SearchButtonModifier(vodPages: false, accessory: Device.isPad ? nil : AnyView(settingsButton)))
            .task(id: model.vodSource?.id) {
                // A few seconds after Home appears, so live channels and scores come first.
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
                model.vod.loadForHome(playlist: model.vodSource)
                model.vod.loadOtherLibraries(playlist: model.libraryServer)
            }
            .task(id: featuredVodKey) {
                // Movies/Shows slides read the saved catalog, a few seconds after launch so the
                // live channels and scores come first. Never a sync; the only network call is TMDB's
                // weekly trending list, at most once a day.
                guard !featuredVodKey.isEmpty else { return }
                try? await Task.sleep(for: .seconds(3))
                if Task.isCancelled { return }
                for k in model.featuredKindsInUse.compactMap(\.contentKind) {
                    model.vod.loadTopForHome(k, playlist: model.vodSource)
                }
            }
        }
    }

    /// Changes when the picked Movies/Shows slides or the playlist change.
    private var featuredVodKey: String {
        guard model.featured.enabled else { return "" }
        let kinds = model.featuredKindsInUse.compactMap(\.contentKind).map(\.rawValue)
        return kinds.isEmpty ? "" : (model.vodSource?.id ?? "") + ":" + kinds.joined(separator: ",")
    }

    private var actions: FeaturedActions {
        FeaturedActions(model: model, showGame: { path.append($0) }, channelQueue: model.featuredChannels(),
                        showVod: { path.append($0) })
    }

    /// The usual large "Home" title, with the Compact slider (or the Mac's spotlight card) on top.
    private func standardPage(_ items: [FeaturedItem], compact: Bool, macSpotlight: Bool = false) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if macSpotlight {
                    FeaturedSpotlight(items: items, actions: actions)
                } else if compact {
                    FeaturedCompact(items: items, actions: actions)
                }
                sections
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .tabTitle("Home")
    }

    #if os(iOS)
    /// Spotlight: the slides run behind the status bar and our own "Home" title row.
    private func spotlightPage(_ items: [FeaturedItem]) -> some View {
        GeometryReader { geo in
            let top = geo.safeAreaInsets.top
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Tall, like the Apple TV app: about 60% of the screen (Alex's mockup "Spotlight Concept AFA").
                    FeaturedSpotlight(items: items, actions: actions, topInset: top, titleRow: AnyView(titleRow(top: top)),
                                      artHeight: max(360, geo.size.height * 0.6 - top))
                    sections
                        .padding(.horizontal, 16)
                        .padding(.top, 18)
                        .padding(.bottom, 24)
                }
            }
            .scrollIndicators(.hidden)
            .ignoresSafeArea(edges: .top)
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    @ViewBuilder
    private func titleRow(top: CGFloat) -> some View {
        if Device.isPad {
            // iPad: a plain title. The sidebar already holds every place, Settings and Search (Alex, Dec 2026).
            TabTitleText(title: "Home")
                .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                .frame(height: 44)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, top)
        } else {
            phoneTitleRow(top: top)
        }
    }

    private func phoneTitleRow(top: CGFloat) -> some View {
        // "Home" sits level with the buttons, where the other screens now put their titles too.
        HStack(alignment: .center) {
            homeMenu
            Spacer()
            // Settings, then Search right-most, like every other tab (Alex, Dec 2026).
            settingsButton
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: Circle())
            NavigationLink(value: SearchRoute()) {
                Image(systemName: "magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .accessibilityLabel("Search")
        }
        .padding(.horizontal, 16)
        // Level with the navigation-bar buttons of the other tabs (it sat a few points lower).
        .padding(.top, top)
    }

    /// "Home" as plain text like the other tabs' titles, then a small round arrow button (Alex, Dec 2026).
    /// A tap on either opens the menu; only the arrow's circle animates, the word stays still.
    private var homeMenu: some View {
        // The arrow's view is 6pt wider than its circle on each side, so the visible gap is 10pt.
        HStack(spacing: 0) {
            TabTitleText(title: "Home")
                .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                .padding(.trailing, 4)
                .frame(height: 44)
                .contentShape(Rectangle())
                .onTapGesture { homeMenuOpener.open() }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { homeWordWidth = $0 }
            // The open menu lines up with the left edge of "Home", not with the arrow (Alex, Dec 2026).
            ArrowMenuButton(sections: homeMenuSections, tint: model.accent, label: "Go to another tab",
                            menuInset: homeWordWidth, opener: homeMenuOpener)
        }
    }

    /// The other tabs (like UHF), the Jellyfin server's other libraries, then Favorites and Downloads.
    private var homeMenuSections: [ArrowMenuSection] {
        var sections = [ArrowMenuSection(title: "Go to", items: [
            ArrowMenuItem(title: "Live TV", symbol: "dot.radiowaves.left.and.right") { model.tab = .guide },
            ArrowMenuItem(title: "Sports", symbol: "sportscourt") { model.tab = .sports },
            ArrowMenuItem(title: "Movies", symbol: "film") { model.tab = tabLayout == .library ? .library : .movies },
            ArrowMenuItem(title: "Shows", symbol: "tv") { model.tab = tabLayout == .library ? .library : .shows },
        ])]
        let libraries = model.vod.otherLibraries
        if !libraries.isEmpty {
            sections.append(ArrowMenuSection(title: "More from \(model.libraryServer?.name ?? "Jellyfin")",
                                             items: libraries.map { lib in
                ArrowMenuItem(title: lib.name, symbol: LibraryIcon.name(lib)) { showLibrary(lib) }
            }))
        }
        var places = [ArrowMenuItem(title: "Favorites", symbol: "heart", action: showFavorites)]
        if model.playlists.contains(where: \.isJellyfin) {
            places.append(ArrowMenuItem(title: "Downloads", symbol: "arrow.down.circle", action: showDownloads))
        }
        sections.append(ArrowMenuSection(items: places))
        return sections
    }
    #endif

    /// Movies and episodes left part-way, from the Movies and Shows source (a Jellyfin server's have a badge).
    @ViewBuilder
    private var continueSection: some View {
        if let src = model.vodSource {
            let resumes = (model.vod.continueWatching(.movies) + model.vod.continueWatching(.series))
                .sorted { $0.updated > $1.updated }
            if !resumes.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: "Continue watching")
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 10) {
                            ForEach(Array(resumes.prefix(20)), id: \.self) { r in
                                VodResumeCard(resume: r, badge: src.isJellyfin)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                }
            }
        }
    }

    private var settingsButton: some View {
        Button {
            model.showSettings = true
        } label: {
            Image(systemName: "gearshape")
        }
        .accessibilityLabel("Settings")
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 28) {
            sportsSection
            continueSection
            channelSection(
                title: "Recently watched",
                channels: model.recents,
                emptyText: "Channels you watch show up here so you can jump back in.",
                removable: true
            )
            channelSection(
                title: "Favorites",
                channels: model.favorites,
                emptyText: "Touch and hold any channel, then choose Add to Favorites.",
                actionTitle: model.favorites.isEmpty ? nil : "See all",
                action: { showFavorites() }
            )
        }
    }

    @ViewBuilder
    private var sportsSection: some View {
        let home = model.homeGames()
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: home.title, actionTitle: "All sports") { model.tab = .sports }
            if home.games.isEmpty {
                if model.sportsUpdated == nil || model.sportsLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading scores…").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                } else {
                    Text(model.sportsError ?? "No games right now.")
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                }
            } else {
                // One row that scrolls sideways; the next game peeks in from the right.
                let several = home.games.count > 1
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(home.games) { game in
                            NavigationLink(value: game) {
                                GameSummaryRow(game: game)
                            }
                            .buttonStyle(.plain)
                            .containerRelativeFrame(.horizontal) { w, _ in several ? min(w * 0.86, 420) : w }
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, 2)
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
        }
    }

    @ViewBuilder
    private func channelSection(
        title: String,
        channels: [Channel],
        emptyText: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil,
        removable: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title, actionTitle: actionTitle, action: action)
            if channels.isEmpty {
                Text(emptyText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .listPanel()
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(channels) { channel in
                            ChannelCard(channel: channel, queue: channels, removable: removable)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
        }
    }
}

struct FavoritesRoute: Hashable {}
