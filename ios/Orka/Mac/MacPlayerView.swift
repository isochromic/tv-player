#if os(macOS)
import SwiftUI
import AppKit
import AVKit
import OrkaCore

/// The Mac player window: live video, a glass control bar at the bottom, the channel name and
/// program on top, and a channel list on the right (⌘L). Controls fade out when the mouse rests.
/// Keys: Space play/pause, ← / → 15 seconds, ↑ / ↓ change channel (also in the Playback menu).
struct MacPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(MacPlayerUI.self) private var ui
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var volume: Double = 1
    @FocusState private var focused: Bool
    @State private var hostWindow: NSWindow?

    var body: some View {
        let player = model.player
        ZStack {
            Color.black
            VideoSurface(player: player)
                .padding(.trailing, ui.showChannels ? 340 : 0)
                .onTapGesture(count: 2) { toggleFullScreen() }

            if showControls || player.isPaused || player.failed {
                topBar(player).frame(maxHeight: .infinity, alignment: .top)
                controlBar(player)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.trailing, ui.showChannels ? 340 : 0)
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }

            SkipSegmentButton(player: player)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.trailing, ui.showChannels ? 364 : 24)
                .padding(.bottom, showControls ? 190 : 32)

            if ui.showChannels {
                MacChannelList()
                    .frame(width: 316)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .padding(12)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            if ui.showInfo, let channel = player.current {
                // A click anywhere outside the panel closes it.
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture { ui.showInfo = false }
                StreamInfoPanel(channel: channel) { ui.showInfo = false }
                    .frame(maxWidth: 520)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 24)
                    .padding(.trailing, ui.showChannels ? 340 : 0)
            }
        }
        .frame(minWidth: 720, minHeight: 420)
        .task(id: player.current?.id) { model.loadPlayerExtras() }
        .preferredColorScheme(.dark)
        .tint(model.accent)
        .animation(.snappy, value: ui.showChannels)
        .animation(.easeInOut(duration: 0.2), value: showControls)
        .onContinuousHover { phase in
            if case .active = phase { poke() }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.space) { player.togglePlay(); poke(); return .handled }
        .onKeyPress(.leftArrow) { player.seek(by: -15); poke(); return .handled }
        .onKeyPress(.rightArrow) { player.seek(by: 15); poke(); return .handled }
        .onKeyPress(.upArrow) { player.previousOrRestart(); poke(); return .handled }
        .onKeyPress(.downArrow) {
            if player.isVod { player.playNextEpisode() } else { player.zap(1) }
            poke()
            return .handled
        }
        .onAppear {
            focused = true
            volume = Double(player.avPlayer.volume)
            poke()
        }
        .onChange(of: player.current?.id) {
            if player.current == nil { model.showPlayer = false }
        }
        .onDisappear {
            hideTask?.cancel()
            // Closing the window keeps the channel playing in the sidebar card, like the
            // iPhone's mini player; the card's ✕ (or ⌘.) stops it.
            if model.showPlayer { model.showPlayer = false }
        }
        .navigationTitle(player.current?.name ?? "Kroma")
        .background(WindowAccessor { window in
            // Let the player window go full screen (green button, ⌃⌘F and our button).
            guard hostWindow !== window else { return }
            window.collectionBehavior.insert(.fullScreenPrimary)
            hostWindow = window
        })
    }

    // MARK: Pieces

    private func topBar(_ player: PlayerModel) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if let channel = player.current {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("LIVE")
                            .font(.caption2.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Brand.live, in: RoundedRectangle(cornerRadius: 4))
                        Text(channel.name).font(.headline)
                    }
                    if let now = model.nowNext(channel).now {
                        Text(now.title + " · " + now.start.formatted(date: .omitted, time: .shortened)
                             + " – " + now.end.formatted(date: .omitted, time: .shortened))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if !player.status.isEmpty {
                        Text(player.status).font(.callout.weight(.medium))
                            .foregroundStyle(player.failed ? .red : .white)
                    }
                }
                Spacer()
            }
        }
        // Leaves room for the window's own close/minimize/zoom buttons.
        .padding(.leading, 80).padding(.top, 10).padding(.trailing, ui.showChannels ? 360 : 20)
        .padding(.bottom, 40)
        .background(LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
    }

    private func controlBar(_ player: PlayerModel) -> some View {
        VStack(spacing: 12) {
            if player.isVod && player.vodDuration > 0 {
                VodSeekBar(player: player)
            }
            if let channel = player.current, let now = model.nowNext(channel).now {
                HStack(spacing: 10) {
                    Text(now.start.formatted(date: .omitted, time: .shortened))
                    ProgressBar(value: now.progress(at: Date()))
                    Text(now.end.formatted(date: .omitted, time: .shortened))
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Image(systemName: volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 22)
                Slider(value: $volume, in: 0...1)
                    .frame(width: 100)
                    .onChange(of: volume) { _, v in player.avPlayer.volume = Float(v) }
                    .accessibilityLabel("Volume")
                Spacer(minLength: 12)
                if !player.isVod { round("backward.end.fill", "Previous channel (↑)") { player.zap(-1) } }
                if player.isVod {
                    round("backward.end.fill", "Previous (↑)") { player.previousOrRestart() }
                }
                round("gobackward.15", "Back 15 seconds (←)") { player.seek(by: -15) }
                round(player.isPaused || player.failed ? "play.fill" : "pause.fill",
                      player.isPaused ? "Play (Space)" : "Pause (Space)", size: 54) { player.togglePlay() }
                round("goforward.15", "Ahead 15 seconds (→)") { player.seek(by: 15) }
                if !player.isVod { round("forward.end.fill", "Next channel (↓)") { player.zap(1) } }
                if player.isVod && player.nextEpisode() != nil {
                    round("forward.end.fill", "Next episode (↓)") { player.playNextEpisode() }
                }
                Spacer(minLength: 12)
                // Audio and subtitles (Alex, Dec 2026).
                if player.showsTrackButton {
                    Menu {
                        if player.audioTracks.isEmpty {
                            Text("One audio track")
                        } else {
                            Picker("Audio", selection: Binding(get: { player.selectedAudioTrack ?? -1 },
                                                               set: { player.selectAudioTrack($0); poke() })) {
                                ForEach(player.audioTracks) { track in
                                    Text(track.detail.map { "\(track.label)  (\($0))" } ?? track.label).tag(track.id)
                                }
                            }
                            .pickerStyle(.inline)
                        }
                        Divider()
                        if player.subtitleTracks.isEmpty {
                            Text("No subtitles")
                        } else {
                            Picker("Subtitles", selection: Binding(get: { player.selectedSubtitleTrack ?? -1 },
                                                                   set: { player.selectSubtitleTrack($0 < 0 ? nil : $0); poke() })) {
                                Text("Off").tag(-1)
                                ForEach(player.subtitleTracks) { track in
                                    Text(track.detail.map { "\(track.label)  (\($0))" } ?? track.label).tag(track.id)
                                }
                            }
                            .pickerStyle(.inline)
                        }
                    } label: {
                        Image(systemName: player.selectedSubtitleTrack != nil ? "captions.bubble.fill" : "captions.bubble")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 30, height: 30)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Audio and subtitles")
                }
                plain("info.circle", "Stream info (⌘I)") { ui.showInfo.toggle() }
                plain("list.bullet", "Channel list (⌘L)") { ui.showChannels.toggle() }
                if let channel = player.current, !channel.isVod {
                    plain(model.isFavorite(channel) ? "heart.fill" : "heart", "Favorite (⌘D)") { model.toggleFavorite(channel) }
                } else if let channel = player.current, let p = model.jellyfinServer(for: channel),
                          let entry = model.vod.playing(channel) {
                    let fav = model.vod.isFavorite(entry.item, playlistId: p.id)
                    plain(fav ? "heart.fill" : "heart", fav ? "Remove from favorites" : "Add to favorites") {
                        model.vod.toggleFavorite(entry.item, playlist: p)
                    }
                    DownloadButton(item: entry.item, episode: entry.episode, compact: true, playlist: p)
                }
                AirPlayButton(player: player.avPlayer)
                    .frame(width: 30, height: 30)
                    .help("AirPlay")
                plain("pip.enter", "Picture in picture (⌥⌘P)") { player.togglePictureInPicture() }
                plain("arrow.up.left.and.arrow.down.right", "Full screen (⌃⌘F)") { toggleFullScreen() }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxWidth: 760)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 20)
    }

    private func round(_ icon: String, _ help: String, size: CGFloat = 42, action: @escaping () -> Void) -> some View {
        Button {
            action(); poke()
        } label: {
            Image(systemName: icon)
                .font(.system(size: size * 0.38, weight: .semibold))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .help(help)
        .accessibilityLabel(help)
    }

    private func plain(_ icon: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button {
            action(); poke()
        } label: {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    /// Uses the player's own window (the key window can be another one, or none, mid-click).
    private func toggleFullScreen() {
        guard let window = hostWindow else { return }
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.toggleFullScreen(nil)
    }

    /// Shows the controls and hides them after the mouse rests for a few seconds.
    private func poke() {
        if !showControls { showControls = true }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if Task.isCancelled { return }
            let p = model.player
            if !p.failed && !p.isPaused && !ui.showInfo { showControls = false }
        }
    }
}

/// Hands back the NSWindow a SwiftUI view lives in, once it is in one.
private struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { if let w = view.window { onWindow(w) } }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { if let w = nsView.window { onWindow(w) } }
    }
}

/// The channel list beside the video: the channels being flipped through, with what's on.
struct MacChannelList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let player = model.player
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(player.current.map { model.groupName($0.categoryId) } ?? "Channels").font(.headline)
                Spacer()
                Text("\(player.queue.count) channels").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(player.queue.enumerated()), id: \.element.id) { i, ch in
                            row(ch, index: i, isCurrent: i == player.index)
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 8)
                }
                .onAppear { proxy.scrollTo(player.current?.id, anchor: .center) }
            }
        }
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func row(_ ch: Channel, index: Int, isCurrent: Bool) -> some View {
        Button {
            model.player.start(queue: model.player.queue, index: index)
        } label: {
            HStack(spacing: 10) {
                ChannelLogo(channel: ch, width: 34, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ch.name).font(.callout.weight(.semibold)).lineLimit(1)
                    Text(model.nowNext(ch).now?.title ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(isCurrent ? model.accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isCurrent ? model.accent : .clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(ch.id)
        .task(id: ch.id) {
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { await model.ensureEpg(ch) }
        }
    }
}

/// The menu bar: Go, Playback, plus Refresh in the Kroma menu. Settings (⌘,) comes from the
/// Settings scene; full screen (⌃⌘F) from the standard View menu.
struct KromaCommands: Commands {
    let model: AppModel
    let ui: MacPlayerUI

    var body: some Commands {
        // One main window: no File > New Window.
        CommandGroup(replacing: .newItem) {}

        CommandGroup(after: .appSettings) {
            Button("Refresh Playlist") { Task { await model.refreshLive() } }
                .keyboardShortcut("r")
        }

        CommandMenu("Go") {
            Button("Home") { model.tab = .home }.keyboardShortcut("1")
            Button("Live TV") { model.tab = .guide }.keyboardShortcut("2")
            Button("Sports") { model.tab = .sports }.keyboardShortcut("3")
            Button("Movies") { model.tab = .movies }.keyboardShortcut("4")
            Button("Shows") { model.tab = .shows }.keyboardShortcut("5")
            Button("Favorites") { model.tab = .favorites }.keyboardShortcut("6")
            Button("Search") { model.tab = .search }.keyboardShortcut("f")
        }

        CommandMenu("Playback") {
            let p = model.player
            let playing = p.current != nil
            Button(p.isPaused ? "Play" : "Pause") { p.togglePlay() }
                .keyboardShortcut("p")
                .disabled(!playing)
            Button("Stop") { model.stopPlayback() }
                .keyboardShortcut(".")
                .disabled(!playing)
            Divider()
            Button("Next Channel") { p.zap(1) }
                .keyboardShortcut(.downArrow)
                .disabled(!playing)
            Button("Previous Channel") { p.zap(-1) }
                .keyboardShortcut(.upArrow)
                .disabled(!playing)
            Divider()
            Button("Back 15 Seconds") { p.seek(by: -15) }
                .keyboardShortcut(.leftArrow)
                .disabled(!playing)
            Button("Ahead 15 Seconds") { p.seek(by: 15) }
                .keyboardShortcut(.rightArrow)
                .disabled(!playing)
            Divider()
            Button("Show Player") { model.showPlayer = true }
                .keyboardShortcut("0")
                .disabled(!playing)
            Button(ui.showInfo ? "Hide Stream Info" : "Show Stream Info") { ui.showInfo.toggle() }
                .keyboardShortcut("i")
                .disabled(!playing)
            Button(ui.showChannels ? "Hide Channel List" : "Show Channel List") { ui.showChannels.toggle() }
                .keyboardShortcut("l")
            if let ch = p.current {
                Button(model.isFavorite(ch) ? "Remove from Favorites" : "Add to Favorites") { model.toggleFavorite(ch) }
                    .keyboardShortcut("d")
            }
            Divider()
            Button("Picture in Picture") { p.togglePictureInPicture() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(!playing)
        }
    }
}
#endif
