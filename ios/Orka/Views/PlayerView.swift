#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import AVFoundation
import AVKit
import SwiftUI
import OrkaCore

/// The video of whatever is playing: AVPlayer's layer, or the FFmpeg engine's surface when
/// the current stream plays there. Every player view (full screen, mini bar, Mac card) uses this.
struct VideoSurface: View {
    let player: PlayerModel

    var body: some View {
        if player.activeEngine == .ffmpeg {
            FFmpegSurface(playback: player.ffmpeg)
        } else {
            PlayerSurface(player: player.avPlayer) { player.attach(layer: $0) }
        }
    }
}

#if canImport(UIKit)
/// Plain video surface backed by an AVPlayerLayer (needed for picture in picture).
final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// A spot on screen where the video shows (the full screen player, the mini player bar).
/// There is ONE video view for the whole app and it moves into whichever spot is on screen.
/// Giving each spot its own AVPlayerLayer made coming back from picture in picture hitch: the
/// PiP window shrank onto a layer that wasn't on screen, then a brand new layer had to wait for a
/// fresh picture (Alex, Dec 2026: on a shaky sports stream that pause could cost a play).
/// With one layer, PiP flies straight back into the video that is already playing.
final class VideoHostView: UIView {
    /// The single video view, created for the app's one AVPlayer.
    private static var video: PlayerLayerView?
    /// Every spot that exists right now (weak), so the video can go back to one still on screen.
    private static let hosts = NSHashTable<VideoHostView>.weakObjects()

    let player: AVPlayer
    /// Called each time this spot gets the video while on screen (hidden tabs keep theirs off screen).
    var onLayer: ((AVPlayerLayer) -> Void)?

    init(player: AVPlayer) {
        self.player = player
        super.init(frame: .zero)
        backgroundColor = .black
        Self.hosts.add(self)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private static func sharedVideo(for player: AVPlayer) -> PlayerLayerView {
        if let v = video, v.playerLayer.player === player { return v }
        let v = PlayerLayerView()
        v.backgroundColor = .black
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        video = v
        return v
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            // While the spot holding the video is still on screen (the full screen player sliding away
            // as the mini bar appears), leave it there; it hands the video over once it's gone.
            if let holder = Self.video?.superview as? VideoHostView, holder !== self, holder.window != nil { return }
            adoptVideo()
        } else if let v = Self.video, v.superview === self {
            // Leaving the screen while holding the video: hand it to a spot that is still showing.
            let others = Self.hosts.allObjects.filter { $0 !== self && $0.window != nil }
            others.last?.adoptVideo()
        }
    }

    private func adoptVideo() {
        let v = Self.sharedVideo(for: player)
        if v.superview !== self {
            v.removeFromSuperview()
            v.frame = bounds
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(v)
        }
        onLayer?(v.playerLayer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let v = Self.video, v.superview === self { v.frame = bounds }
    }
}

struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let onLayer: (AVPlayerLayer) -> Void

    func makeUIView(context: Context) -> VideoHostView {
        let view = VideoHostView(player: player)
        view.onLayer = onLayer
        return view
    }

    func updateUIView(_ uiView: VideoHostView, context: Context) {}
}
#else
/// Mac version of the video surface: an NSView whose backing layer is the AVPlayerLayer.
final class PlayerLayerView: NSView {
    let playerLayer = AVPlayerLayer()
    var onWindow: ((AVPlayerLayer) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func makeBackingLayer() -> CALayer { playerLayer }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onWindow?(playerLayer) }
    }
}

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    let onLayer: (AVPlayerLayer) -> Void

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.backgroundColor = NSColor.black.cgColor
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.onWindow = onLayer
        return view
    }

    func updateNSView(_ nsView: PlayerLayerView, context: Context) {}
}
#endif

/// Full screen player. Tap for controls, swipe up or down to change channel.
struct PlayerView: View {
    @Environment(AppModel.self) private var model
    @State private var showControls = true
    @State private var showInfo = false
    @State private var hideTask: Task<Void, Never>?
    /// Kid lock (Alex, Dec 2026): every touch on the player is ignored until the lock is held for 2 seconds.
    @State private var locked = false
    /// The download size picker is open: keep the controls (and so the picker) on screen.
    @State private var sheetOpen = false
    /// The audio track list is open (it stays up even when the controls hide).
    @State private var audioSheet = false
    /// The ⋯ menu (Favorite, Download, Lock) is open.
    @State private var moreOpen = false
    /// When the app last stopped being active (Control Center, Notification Center, an alert).
    @State private var lastInactive = Date.distantPast
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let player = model.player
        ZStack {
            Color.black.ignoresSafeArea()
            VideoSurface(player: player)
                .ignoresSafeArea()

            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    if moreOpen {
                        withAnimation(.snappy) { moreOpen = false }
                        poke()
                    } else if showInfo { withAnimation(.snappy) { showInfo = false } } else { toggleControls() }
                }
                .gesture(
                    DragGesture(minimumDistance: 40, coordinateSpace: .global).onEnded { value in
                        guard abs(value.translation.height) > abs(value.translation.width) else { return }
                        // Swipes from the top edge belong to the system: on iPad, pulling down Control Center (top
                        // right) also reached this gesture and closed the video (Alex, Dec 2026). Ignore drags that
                        // start near the top, and any drag that ended while the app was covered by Control Center.
                        guard value.startLocation.y > 60, scenePhase == .active,
                              Date().timeIntervalSince(lastInactive) > 1.5 else { return }
                        if value.translation.height < 0 {
                            // Swipe up: stream information.
                            withAnimation(.snappy) { showInfo = true }
                            hideTask?.cancel()
                        } else if showInfo {
                            withAnimation(.snappy) { showInfo = false }
                        } else {
                            // Swipe down: keep watching in the mini player (live TV's ⌄ button does the same).
                            model.showPlayer = false
                        }
                    }
                )

            if !player.status.isEmpty && !showControls && !showInfo {
                Text(player.status)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 16)
            }

            if showControls && !showInfo && !locked { controls(player) }

            if !showInfo && !locked {
                SkipSegmentButton(player: player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 20)
                    .padding(.bottom, showControls ? 250 : 48)
                    .animation(.snappy, value: showControls)
            }

            if showInfo, let channel = player.current {
                StreamInfoPanel(channel: channel) {
                    withAnimation(.snappy) { showInfo = false }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            #if os(iOS)
            if locked {
                KidLockOverlay {
                    withAnimation(.snappy) { locked = false }
                    poke()
                }
                .transition(.opacity)
            }
            #endif
        }
        .hidesStatusBar(locked || (!showControls && !showInfo))
        #if os(iOS)
        // Locked: edge swipes (Home, Control Center) need a second swipe, so a stray small hand doesn't leave the app.
        .defersSystemGestures(on: locked ? .all : [])
        .persistentSystemOverlays(locked ? .hidden : .automatic)
        #endif
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { lastInactive = Date() }
        }
        .preferredColorScheme(.dark)
        .task { poke() }
        .task(id: player.current?.id) {
            model.loadPlayerExtras()
            #if canImport(GoogleCast)
            CastController.shared.castCurrent()
            #endif
        }
        .onChange(of: player.current?.id) {
            if player.current == nil { model.showPlayer = false } else { poke() }
        }
        .onDisappear { hideTask?.cancel() }
        .sheet(isPresented: $audioSheet, onDismiss: { poke() }) {
            TracksSheet(player: player) { audioSheet = false }
                .presentationDetents([.medium, .large])
                .preferredColorScheme(.dark)
        }
    }

    /// Hands the video to picture in picture (the full screen player closes when it starts).
    /// If the phone can't do that right now, it falls back to the mini player.
    private func goToPictureInPicture() {
        if !model.player.startPictureInPicture() {
            model.showPlayer = false
        }
    }

    // MARK: Controls

    @ViewBuilder
    private func controls(_ player: PlayerModel) -> some View {
        VStack {
            // Buttons on one row, the title on its own row under them: with Favorite, Download, AirPlay, Cast and
            // PiP all on one row, the title got squeezed to a sliver and showed one letter per line (Alex, Dec 2026).
            HStack(spacing: 10) {
                // Movies/episodes/videos: no ⌄ (swipe down still shrinks to the mini player); live TV keeps its ⌄
                // so shrinking and surfing stays one tap.
                if player.current?.isVod != true {
                    roundButton("chevron.down", label: "Close") { model.showPlayer = false }
                }
                Spacer(minLength: 0)
                // Favorite, Download and Lock live in the ⋯ menu by the timeline (Alex's pick, Dec 2026: "Audio and ⋯
                // by the timeline"); the top row keeps AirPlay, Cast, PiP and ✕.
                AirPlayButton(player: player.avPlayer)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("AirPlay")
                #if canImport(GoogleCast)
                CastButton()
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Cast to a Chromecast")
                #endif
                if AVPictureInPictureController.isPictureInPictureSupported() {
                    roundButton("pip.enter", label: "Picture in picture") { goToPictureInPicture() }
                }
                // ✕ stops, on every stream (Alex, Dec 2026); live TV also keeps ⌄ on the left for channel surfing.
                roundButton("xmark", label: "Stop and close") { model.stopPlayback() }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            if let channel = player.current {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(channel.name).font(.headline).lineLimit(2)
                        if player.queue.count > 1 {
                            Text("\(player.index + 1) of \(player.queue.count)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .shadow(radius: 6)
                .padding(.horizontal, 20)
                .padding(.top, 4)
            }

            Spacer()

            if let channel = player.current {
                let nn = model.nowNext(channel)
                VStack(spacing: 14) {
                    if !player.status.isEmpty {
                        Text(player.status)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(player.failed ? .red : .white)
                    }
                    // Audio/subtitles and ⋯ (Favorite, Download, Lock), right above the timeline, in thumb reach.
                    HStack(spacing: 10) {
                        Spacer(minLength: 0)
                        if player.showsTrackButton {
                            TracksButton(player: player) {
                                moreOpen = false
                                hideTask?.cancel()
                                audioSheet = true
                            }
                        }
                        roundButton(moreOpen ? "ellipsis.circle.fill" : "ellipsis", label: "More") {
                            withAnimation(.snappy) { moreOpen.toggle() }
                            if moreOpen { hideTask?.cancel() } else { poke() }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if moreOpen {
                                moreMenu(player, channel: channel)
                                    .offset(y: -56)
                                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomTrailing)))
                            }
                        }
                    }
                    .zIndex(1)
                    // Live TV: channel down · play/pause · channel up (no 15s skips until DVR exists, Alex Dec 2026).
                    // Movies/episodes: previous · back 15s · play/pause · ahead 15s · next episode.
                    if player.isVod && player.vodDuration > 0 {
                        // Keep the controls up while dragging, or they'd vanish (and drop the drag) mid-scrub.
                        VodSeekBar(player: player) { scrubbing in
                            if scrubbing { hideTask?.cancel() } else { poke() }
                        }
                    }
                    // Live TV: channel up/down. Episodes: previous/next episode in the season (or shuffle) queue.
                    let channelButtons = !player.isVod
                    let episodeButtons = player.isVod
                    HStack(spacing: channelButtons ? 32 : 14) {
                        if channelButtons { channelButton(up: false) { player.zap(-1); poke() } }
                        if episodeButtons {
                            // Restarts this one, or goes to the episode before when near the start.
                            roundButton("backward.end.fill", size: 44, label: "Previous") { player.previousOrRestart(); poke() }
                        }
                        if player.isVod {
                            roundButton("gobackward.15", size: 50, label: "Back 15 seconds") { player.seek(by: -15); poke() }
                        }
                        roundButton(player.isPaused || player.failed ? "play.fill" : "pause.fill", size: 66,
                                    label: player.isPaused ? "Play" : "Pause") {
                            player.togglePlay()
                            poke()
                        }
                        if player.isVod {
                            roundButton("goforward.15", size: 50, label: "Ahead 15 seconds") { player.seek(by: 15); poke() }
                        }
                        if channelButtons { channelButton(up: true) { player.zap(1); poke() } }
                        if episodeButtons {
                            let last = player.nextEpisode() == nil
                            roundButton("forward.end.fill", size: 44, label: "Next episode") { player.playNextEpisode(); poke() }
                                .disabled(last)
                                .opacity(last ? 0.35 : 1)
                        }
                    }
                    if let now = nn.now {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(now.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            ProgressBar(value: now.progress(at: Date()))
                            Text(nextLine(now, nn.next)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassCard(cornerRadius: 20)
                    }
                    Text("Swipe up for info  ·  Swipe down to minimize")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .transition(.opacity)
    }

    private func nextLine(_ now: Program, _ next: Program?) -> String {
        var parts = ["until " + now.end.formatted(date: .omitted, time: .shortened)]
        if let next { parts.append("Next: " + next.title) }
        return parts.joined(separator: "  ·  ")
    }

    /// The ⋯ menu: Favorite (a channel's star, or the Jellyfin title's heart), Download (Jellyfin), Lock screen.
    /// Drawn by us rather than a system menu so it stays open while the controls would otherwise hide.
    @ViewBuilder
    private func moreMenu(_ player: PlayerModel, channel: Channel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !channel.isVod {
                let fav = model.isFavorite(channel)
                menuRow(fav ? "star.fill" : "star", fav ? "Remove from favorites" : "Add to favorites") {
                    model.toggleFavorite(channel)
                }
            } else if let p = model.jellyfinServer(for: channel), let entry = model.vod.playing(channel) {
                let fav = entry.episode.map { model.vod.isFavorite($0, playlistId: p.id) }
                    ?? model.vod.isFavorite(entry.item, playlistId: p.id)
                menuRow(fav ? "heart.fill" : "heart",
                        fav ? "Remove from favorites" : (entry.episode == nil ? "Add to favorites" : "Add episode to favorites")) {
                    if let ep = entry.episode {
                        model.vod.toggleFavorite(ep, playlist: p)
                    } else {
                        model.vod.toggleFavorite(entry.item, playlist: p)
                    }
                }
                Divider().overlay(.white.opacity(0.12))
                DownloadButton(item: entry.item, episode: entry.episode, playlist: p) { open in
                    sheetOpen = open
                    if !open { poke() }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            #if os(iOS)
            if channel.isVod ? model.jellyfinServer(for: channel) != nil : true {
                Divider().overlay(.white.opacity(0.12))
            }
            menuRow("lock", "Lock screen") {
                hideTask?.cancel()
                withAnimation(.snappy) {
                    moreOpen = false
                    showInfo = false
                    showControls = false
                    locked = true
                }
            }
            #endif
        }
        .frame(width: 250)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .fixedSize()
    }

    private func menuRow(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold)).frame(width: 24)
                Text(title).font(.body).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func roundButton(_ icon: String, size: CGFloat = 44, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.4, weight: .semibold))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }

    /// Channel up/down: a chevron with a small "CH" so it reads differently from the seek buttons.
    private func channelButton(up: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 0) {
                if up { Image(systemName: "chevron.up").font(.system(size: 15, weight: .bold)) }
                Text("CH").font(.system(size: 10, weight: .heavy))
                if !up { Image(systemName: "chevron.down").font(.system(size: 15, weight: .bold)) }
            }
            .frame(width: 44, height: 50)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel(up ? "Next channel" : "Previous channel")
    }

    private func toggleControls() {
        if showControls {
            withAnimation { showControls = false }
        } else {
            poke()
        }
    }

    /// Shows the controls and hides them again after a few seconds.
    private func poke() {
        withAnimation { showControls = true }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if Task.isCancelled { return }
            let p = model.player
            if !p.failed && !p.isPaused && !showInfo && !sheetOpen && !audioSheet && !moreOpen {
                withAnimation { showControls = false }
            }
        }
    }
}

/// Swipe up in the player: what's on, what's next, and details about the stream itself.
struct StreamInfoPanel: View {
    @Environment(AppModel.self) private var model
    let channel: Channel
    let onClose: () -> Void
    @State private var dragY: CGFloat = 0

    var body: some View {
        // Refreshes every couple of seconds so the picture size and bitrate stay current.
        TimelineView(.periodic(from: .now, by: 2)) { context in
            let nn = model.nowNext(channel, at: context.date)
            let player = model.player
            VStack(alignment: .leading, spacing: 14) {
                #if os(iOS)
                // iPhone: a grab handle (swipe down or tap to close).
                Capsule().fill(.white.opacity(0.35)).frame(width: 40, height: 5)
                    .frame(maxWidth: .infinity)
                #endif
                HStack(spacing: 12) {
                    ChannelLogo(channel: channel, width: 64, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(channel.name).font(.headline).lineLimit(2)
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if model.isFavorite(channel) {
                        Image(systemName: "star.fill").foregroundStyle(Brand.star)
                    }
                    #if os(macOS)
                    // Mac: a close button instead of the grab handle.
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .keyboardShortcut(.cancelAction)
                    .help("Close (Esc)")
                    .accessibilityLabel("Close stream info")
                    #endif
                }
                if channel.isVod {
                    vodDetails
                } else if let now = nn.now {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("NOW").font(.caption2.weight(.heavy)).foregroundStyle(model.highlight)
                        Text(now.title).font(.title3.weight(.semibold))
                        Text(timeRange(now) + "  ·  \(minutesLeft(now, at: context.date)) min left")
                            .font(.footnote).foregroundStyle(.secondary)
                        ProgressBar(value: now.progress(at: context.date))
                        if let summary = now.summary {
                            Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                        }
                    }
                } else if !channel.isVod {
                    Text(channel.epgId?.isEmpty == false ? "No guide info right now" : "No guide info for this channel")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if let next = nn.next {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("NEXT").font(.caption2.weight(.heavy)).foregroundStyle(.secondary)
                        Text(next.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        Text(timeRange(next)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Divider().overlay(.white.opacity(0.15))
                HStack {
                    Label(player.status.isEmpty ? "Playing" : player.status,
                          systemImage: player.failed ? "exclamationmark.triangle" : "dot.radiowaves.left.and.right")
                    Spacer()
                    if let details = player.streamDetails() { Text(details) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(20)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            #if os(iOS)
            // Follows the finger down; let go far enough (or flick) and it closes (Alex, Dec 2026).
            .offset(y: dragY)
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { v in dragY = max(0, v.translation.height) }
                    .onEnded { v in
                        if v.translation.height > 80 || v.predictedEndTranslation.height > 200 {
                            onClose()
                        } else {
                            withAnimation(.snappy) { dragY = 0 }
                        }
                    }
            )
            .onTapGesture(perform: onClose)
            #endif
        }
    }

    private var subtitle: String {
        if channel.isVod {
            if let ep = model.vod.playing(channel)?.episode { return ep.title }
            return "Movie"
        }
        return model.groupName(channel.categoryId)
    }

    /// Movies and episodes: the file's name, where it lives and what's in it (Alex, Dec 2026).
    @ViewBuilder
    private var vodDetails: some View {
        let rows = model.vod.fileDetails(channel)
        if rows.isEmpty {
            Text("Looking up the file…").font(.subheadline).foregroundStyle(.secondary)
        } else {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        Text(row.label.uppercased())
                            .font(.caption2.weight(.heavy)).foregroundStyle(.secondary)
                            .gridColumnAlignment(.leading)
                        Text(row.value)
                            .font(.footnote)
                            .lineLimit(row.label == "Path" || row.label == "On the server" ? 4 : 2)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func timeRange(_ p: Program) -> String {
        p.start.formatted(date: .omitted, time: .shortened) + " – " + p.end.formatted(date: .omitted, time: .shortened)
    }

    private func minutesLeft(_ p: Program, at date: Date) -> Int {
        max(1, Int(p.end.timeIntervalSince(date) / 60) + 1)
    }
}

#if os(iOS)
/// Covers the player while it's locked: every touch lands here and does nothing. A tap shows the lock badge
/// for a few seconds; holding the badge for 2 seconds unlocks.
private struct KidLockOverlay: View {
    let onUnlock: () -> Void
    @State private var showBadge = true
    @State private var holding = false
    @State private var badgeTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                // Taps and swipes alike just show the badge.
                .gesture(DragGesture(minimumDistance: 0).onEnded { _ in flashBadge() })

            if showBadge {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.25), lineWidth: 3)
                        Circle()
                            .trim(from: 0, to: holding ? 1 : 0)
                            .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(holding ? .linear(duration: 2) : .snappy, value: holding)
                        Image(systemName: holding ? "lock.open.fill" : "lock.fill")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .frame(width: 34, height: 34)
                    Text(holding ? "Keep holding…" : "Screen locked · hold to unlock")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.leading, 8)
                .padding(.trailing, 16)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .onLongPressGesture(minimumDuration: 2, maximumDistance: 40) {
                    holding = false
                    onUnlock()
                } onPressingChanged: { pressing in
                    holding = pressing
                    if pressing { badgeTask?.cancel() } else { hideBadgeLater() }
                }
                .padding(.top, 24)
                .transition(.opacity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Screen locked")
                .accessibilityHint("Touch and hold for 2 seconds to unlock")
                .accessibilityAction(named: "Unlock") { onUnlock() }
            }
        }
        .onAppear { hideBadgeLater() }
        .onDisappear { badgeTask?.cancel() }
    }

    private func flashBadge() {
        withAnimation(.snappy) { showBadge = true }
        hideBadgeLater()
    }

    private func hideBadgeLater() {
        badgeTask?.cancel()
        badgeTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if Task.isCancelled || holding { return }
            withAnimation(.snappy) { showBadge = false }
        }
    }
}
#endif
