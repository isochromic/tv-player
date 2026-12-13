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
                TabView(selection: $model.tab) {
                    Tab("Home", systemImage: "house.fill", value: AppTab.home) { HomeView() }
                    // "Live TV" on iPhone: it shows channel lists, not a time grid (the Mac and TV keep "Guide").
                    Tab("Live TV", systemImage: "list.bullet.rectangle", value: AppTab.guide) { GuideView() }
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
}
