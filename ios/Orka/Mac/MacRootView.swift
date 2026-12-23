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
            // Rows draw their own highlight in the chosen accent color: the system's sidebar
            // selection always uses the Mac's own accent color and ignores the app's theme.
            List {
                sidebarRow("Home", "house", .home)
                sidebarRow("Live TV", "list.bullet.rectangle", .guide)
                sidebarRow("Sports", "sportscourt", .sports)
                sidebarRow("Movies", "film", .movies)
                sidebarRow("Shows", "tv", .shows)
                // The Movies/Shows server's other libraries (home videos, music videos...), each its own item.
                ForEach(model.vod.otherLibraries) { lib in
                    libraryRow(lib)
                }
                sidebarRow("Favorites", "heart", .favorites)
                sidebarRow("Search", "magnifyingglass", .search)
                if model.playlists.contains(where: \.isJellyfin) {
                    sidebarRow("Downloads", "arrow.down.circle", .downloads)
                }

                if let p = model.active {
                    Section("Playlist") {
                        Text("\(p.name) · \(model.allChannelCount.formatted()) channels")
                            .font(.callout)
                            .foregroundStyle(.secondary)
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
                case .movies: VodBrowseView(kind: .movies)
                case .shows: VodBrowseView(kind: .series)
                case .library: VodBrowseView(kind: .movies, library: true)
                case .favorites: FavoritesView()
                case .search: SearchView()
                case .downloads: NavigationStack { DownloadsView() }
                case .otherLibrary:
                    if let lib = model.openLibrary {
                        NavigationStack {
                            LibraryPageView(library: lib)
                                .navigationDestination(for: LibraryRoute.self) { LibraryPageView(library: $0.library, folder: $0.folder) }
                                .navigationDestination(for: VodItem.self) { VodDetailView(item: $0) }
                        }
                        .id(lib.id)
                    } else {
                        HomeView()
                    }
                case .padLibrary: HomeView()  // iPad only
                case .settings: HomeView()  // the Mac has its own Settings window (⌘,)
                }
            }
            .frame(minWidth: 640, minHeight: 480)
        }
        .task(id: model.libraryServer?.id) {
            // Lists the server's other libraries in the sidebar (saved copy at once; the server's answer a moment later).
            try? await Task.sleep(for: .seconds(3))
            if Task.isCancelled { return }
            model.vod.loadOtherLibraries(playlist: model.libraryServer)
        }
    }

    private func libraryRow(_ lib: JellyfinMediaLibrary) -> some View {
        let on = model.tab == .otherLibrary && model.openLibrary?.id == lib.id
        return Button {
            model.useLibraryServer()
            model.openLibrary = lib
            model.tab = .otherLibrary
        } label: {
            Label {
                Text(lib.name).lineLimit(1)
            } icon: {
                Image(systemName: LibraryIcon.name(lib)).foregroundStyle(model.accent)
            }
            .fontWeight(on ? .semibold : .regular)
            .foregroundStyle(on ? model.accent : .primary)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? model.accent.opacity(0.16) : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sidebarRow(_ title: String, _ icon: String, _ tab: AppTab) -> some View {
        let on = model.tab == tab
        return Button {
            model.tab = tab
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon).foregroundStyle(model.accent)
            }
            .fontWeight(on ? .semibold : .regular)
            .foregroundStyle(on ? model.accent : .primary)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? model.accent.opacity(0.16) : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 1, leading: 4, bottom: 1, trailing: 4))
        .accessibilityAddTraits(on ? .isSelected : [])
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
                    VideoSurface(player: player)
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
