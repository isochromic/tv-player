import SwiftUI

@main
struct OrkaApp: App {
    @State private var model = AppModel()
    #if os(macOS)
    @State private var macUI = MacPlayerUI()
    #endif

    init() {
        Brand.styleNavigationTitles()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(model.accent)
            #if os(macOS)
                .environment(macUI)
                .frame(minWidth: 900, minHeight: 600)
            #endif
        }
        #if os(macOS)
        .defaultSize(width: 1360, height: 860)
        .commands { KromaCommands(model: model, ui: macUI) }

        // The player gets its own window on the Mac (one at a time).
        Window("Player", id: "player") {
            MacPlayerView()
                .environment(model)
                .environment(macUI)
        }
        .defaultSize(width: 1280, height: 760)
        .windowStyle(.hiddenTitleBar)

        // Kroma > Settings… (⌘,)
        Settings {
            SettingsView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(model.accent)
                .frame(minWidth: 560, minHeight: 640)
        }
        #endif
    }
}
