import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// Small shims so the same SwiftUI views build for iPhone and Mac.
// iPhone keeps its exact behavior; on the Mac the phone-only modifiers do nothing for now.
// (The Mac's own layout — sidebar, menus, player window — comes later, after the mockup.)

#if canImport(UIKit)
typealias PlatformImage = UIImage
#else
typealias PlatformImage = NSImage
#endif

extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}

/// Which kind of device the app runs on (iPad gets the sidebar and the time-grid guide).
enum Device {
    @MainActor static var isPad: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }
}

/// The keyboard a text field wants on iPhone. Ignored on the Mac.
enum FieldKeyboard {
    case standard, url
}

extension ToolbarItemPlacement {
    /// Top-right of the navigation bar on iPhone; the window toolbar on the Mac.
    static var trailingBar: ToolbarItemPlacement {
        #if os(iOS)
        .topBarTrailing
        #else
        .primaryAction
        #endif
    }
}

extension View {
    /// A tab's title: the brand font, at the left of the top row, level with the buttons.
    /// On iPhone and iPad we draw it ourselves (`TabTitleText`, the same text Home uses), so every tab has the same
    /// font, size and left edge. The system title lost the brand font on Live TV, which hides the bar's background,
    /// and an iPad shows none at all while its tab bar is at the top.
    @ViewBuilder
    func tabTitle(_ title: String) -> some View {
        #if os(iOS)
        // Not `.inlineLarge`: that keeps showing the system's own title too, whatever `toolbar(removing:)` says.
        // On iPhone a `.searchable` on a tab would sit open under this title (why Live TV has none).
        hiddenNavigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    TabTitleText(title: title)
                        .fixedSize()
                        // An iPad's bar starts 6pt further left than the pages' own content.
                        .padding(.leading, Device.isPad ? 6 : 0)
                }
                .sharedBackgroundVisibility(.hidden)
            }
        #else
        navigationTitle(title)
        #endif
    }

    /// Favorites, Downloads and the server's other libraries: tabs on iPad (so a tab title there), but pages
    /// opened from Home on iPhone (a small centered title in the system font). `isTab` false = never a tab.
    @ViewBuilder
    func tabOrPageTitle(_ title: String, isTab: Bool = true) -> some View {
        if Device.isPad && isTab {
            tabTitle(title)
        } else {
            navigationTitle(title).inlineNavigationTitle()
        }
    }

    /// Names the page (back button menu, VoiceOver) without showing the name in the top bar, for pages that
    /// already show it themselves.
    func hiddenNavigationTitle(_ title: String) -> some View {
        #if os(iOS)
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(removing: .title)
        #else
        navigationTitle(title)
        #endif
    }

    /// Small centered title on iPhone.
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// No auto-capitals (logins, links), and the right keyboard on iPhone.
    func plainTextEntry(_ keyboard: FieldKeyboard = .standard) -> some View {
        #if os(iOS)
        self
            .keyboardType(keyboard == .url ? .URL : .default)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        self.autocorrectionDisabled()
        #endif
    }

    /// Hides the status bar on iPhone.
    func hidesStatusBar(_ hidden: Bool) -> some View {
        #if os(iOS)
        statusBarHidden(hidden)
        #else
        self
        #endif
    }

    /// Tab bar shrinks while scrolling on iPhone.
    func minimizesTabBarOnScroll() -> some View {
        #if os(iOS)
        tabBarMinimizeBehavior(.onScrollDown)
        #else
        self
        #endif
    }
}
