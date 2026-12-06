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
    /// Big scrolling title on iPhone.
    func largeNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.large)
        #else
        self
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

    /// The player: full screen cover on iPhone. On the Mac a large sheet for now; the real
    /// Mac player window is part of the Mac UI work.
    func playerPresentation<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented, content: content)
        #else
        sheet(isPresented: isPresented) {
            content().frame(minWidth: 800, minHeight: 450)
        }
        #endif
    }
}
