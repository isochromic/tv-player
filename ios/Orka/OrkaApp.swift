import SwiftUI

@main
struct OrkaApp: App {
    @State private var model = AppModel()

    init() {
        Brand.styleNavigationTitles()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(model.accent)
        }
    }
}
