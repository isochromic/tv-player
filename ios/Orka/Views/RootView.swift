import SwiftUI
import OrkaCore

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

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
                    Tab("Guide", systemImage: "list.bullet.rectangle", value: AppTab.guide) { GuideView() }
                    Tab("Sports", systemImage: "sportscourt.fill", value: AppTab.sports) { SportsView() }
                    Tab("Movies", systemImage: "film", value: AppTab.movies) { VodBrowseView(kind: .movies) }
                    Tab("Shows", systemImage: "tv", value: AppTab.shows) { VodBrowseView(kind: .series) }
                    // The iPhone tab bar holds five items and a search tab counts as one, so Search opens
                    // from a magnifying glass at the top of each tab instead (`searchButton()`).
                }
                .minimizesTabBarOnScroll()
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
