import SwiftUI
import OrkaCore

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(TabLayout.key) private var tabLayout: TabLayout = .separate

    var body: some View {
        @Bindable var model = model
        ZStack {
            OrkaBackground()
            if model.playlists.isEmpty {
                WelcomeView()
            } else {
                #if os(macOS)
                MacMainView()
                #else
                if Device.isPad {
                    padTabs
                } else {
                    phoneTabs
                }
                #endif
            }
        }
        #if os(macOS)
        // On the Mac the player and Settings are windows of their own.
        .modifier(MacWindowRouting())
        #else
        .fullScreenCover(isPresented: $model.showPlayer) { PlayerView() }
        .sheet(isPresented: $model.showSettings) { SettingsView() }
        #endif
        .sheet(item: $model.sendToTVTarget) { target in
            SendToTVView(target: target)
        }
        .onOpenURL { url in model.openSendToTV(link: url) }
        .task {
            #if DEBUG
            await DemoMode.prepare(model)
            #endif
            await model.bootstrap()
            #if DEBUG
            await DemoMode.arrange(model)
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.appBecameActive()
            case .background: model.appWentToBackground()
            default: break
            }
        }
    }

    #if os(iOS)
    /// iPhone: five tabs (Settings > Home > Tabs picks Movies + Shows or Library + Search).
    @ViewBuilder
    private var phoneTabs: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) { HomeView() }
            // "Live TV" on iPhone: its own compact time grid (PhoneGuideView, Dec 2026); the iPad and Mac keep "Guide".
            Tab("Live TV", systemImage: "list.bullet.rectangle", value: AppTab.guide) { PhoneGuideView() }
            Tab("Sports", systemImage: "sportscourt.fill", value: AppTab.sports) { SportsView() }
            // The iPhone tab bar holds five items and a search tab counts as one. Default: Movies and
            // Shows tabs, with Search as a magnifying glass at the top of each tab (`searchButton()`).
            // Settings > Home > Tabs can switch to one Library tab plus the round Search button.
            if tabLayout == .library {
                Tab("Library", systemImage: "books.vertical", value: AppTab.library) { VodBrowseView(kind: .movies, library: true) }
                Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) { SearchView() }
            } else {
                Tab("Movies", systemImage: "film", value: AppTab.movies) { VodBrowseView(kind: .movies) }
                Tab("Shows", systemImage: "tv", value: AppTab.shows) { VodBrowseView(kind: .series) }
            }
        }
        .minimizesTabBarOnScroll()
        .onChange(of: tabLayout) { _, layout in
            // Keep the selected tab one that exists in the new layout.
            switch (layout, model.tab) {
            case (.library, .movies), (.library, .shows): model.tab = .library
            case (.separate, .library): model.tab = .movies
            case (.separate, .search): model.tab = .home
            default: break
            }
        }
    }

    /// iPad: every section is a tab, and the tab bar turns into a sidebar like the Mac's
    /// (Dec 2026). Guide is the time grid when the window is wide enough.
    private var padTabs: some View {
        @Bindable var model = model
        return TabView(selection: $model.tab) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) { HomeView() }
            Tab("Guide", systemImage: "list.bullet.rectangle", value: AppTab.guide) { PadGuideView() }
            Tab("Sports", systemImage: "sportscourt.fill", value: AppTab.sports) { SportsView() }
            Tab("Movies", systemImage: "film", value: AppTab.movies) { VodBrowseView(kind: .movies) }
            Tab("Shows", systemImage: "tv", value: AppTab.shows) { VodBrowseView(kind: .series) }
            Tab("Favorites", systemImage: "star.fill", value: AppTab.favorites) { FavoritesView() }
            if model.playlists.contains(where: \.isJellyfin) {
                Tab("Downloads", systemImage: "arrow.down.circle", value: AppTab.downloads) {
                    NavigationStack { DownloadsView() }
                }
            }
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) { SettingsView(inSidebar: true) }
            Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) { SearchView() }
        }
        .tabViewStyle(.sidebarAdaptable)
        .onAppear {
            // The iPhone's Library tab doesn't exist here.
            if model.tab == .library { model.tab = .movies }
        }
    }
    #endif
}

#if os(iOS)
/// The iPad's Guide: the Mac's time grid in a wide window, the iPhone's channel list in a narrow one
/// (Split View, Slide Over).
struct PadGuideView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if sizeClass == .regular {
            MacGuideView()
        } else {
            GuideView()
        }
    }
}
#endif
