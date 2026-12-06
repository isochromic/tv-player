#if os(macOS)
import SwiftUI
import OrkaCore

/// Mac-only UI state shared by the player window and the menu bar.
@MainActor
@Observable
final class MacPlayerUI {
    var showInfo = false
    var showChannels = true
}

/// The Mac's main window: a sidebar (in place of the iPhone's tab bar) and the chosen section.
/// Home, Sports, Favorites and Search reuse the iPhone screens; the Guide has its own time grid.
struct MacMainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<AppTab?>(get: { model.tab }, set: { if let t = $0 { model.tab = t } })) {
                Label("Home", systemImage: "house").tag(AppTab.home)
                Label("Guide", systemImage: "list.bullet.rectangle").tag(AppTab.guide)
                Label("Sports", systemImage: "sportscourt").tag(AppTab.sports)
                Label("Favorites", systemImage: "star").tag(AppTab.favorites)
                Label("Search", systemImage: "magnifyingglass").tag(AppTab.search)

                if let p = model.active {
                    Section("Playlist") {
                        Text("\(p.name) · \(model.allChannelCount.formatted()) channels")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .selectionDisabled()
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 232, max: 300)
            .safeAreaInset(edge: .bottom, spacing: 0) { MacNowPlayingCard().padding(10) }
        } detail: {
            Group {
                switch model.tab {
                case .home: HomeView()
                case .guide: MacGuideView()
                case .sports: SportsView()
                case .favorites: FavoritesView()
                case .search: SearchView()
                }
            }
            .frame(minWidth: 640, minHeight: 480)
        }
    }
}

/// What's playing, at the bottom of the sidebar: live picture, name, play/pause, stop.
/// Clicking it opens the player window.
struct MacNowPlayingCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let channel = model.player.current {
            let player = model.player
            let now = model.nowNext(channel).now
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    model.showPlayer = true
                } label: {
                    PlayerSurface(player: player.avPlayer) { player.attach(layer: $0) }
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(alignment: .bottomLeading) {
                            Text("LIVE")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Brand.live, in: RoundedRectangle(cornerRadius: 4))
                                .padding(6)
                        }
                        .allowsHitTesting(false)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open the player")

                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(channel.name).font(.callout.weight(.semibold)).lineLimit(1)
                        Text(player.status.isEmpty ? (now?.title ?? "Now playing") : player.status)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button {
                        player.togglePlay()
                    } label: {
                        Image(systemName: player.isPaused || player.failed ? "play.fill" : "pause.fill")
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help(player.isPaused ? "Play" : "Pause")
                    Button {
                        model.stopPlayback()
                    } label: {
                        Image(systemName: "xmark").frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help("Stop")
                }
            }
            .padding(10)
            .glassCard(cornerRadius: 14)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(model.accent.opacity(0.45), lineWidth: 1)
            )
        }
    }
}

/// Mac behavior for the shared root: the player is its own window and Settings is the app's
/// Settings window (⌘,), both opened from the same flags the iPhone uses for its sheets.
struct MacWindowRouting: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content
            .onChange(of: model.showPlayer) { _, show in
                if show { openWindow(id: "player") } else { dismissWindow(id: "player") }
            }
            .onChange(of: model.showSettings) { _, show in
                if show {
                    openSettings()
                    model.showSettings = false
                }
            }
    }
}
#endif
