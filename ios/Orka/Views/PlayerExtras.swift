import AVKit
import SwiftUI
import OrkaCore

// Extra player controls: AirPlay, the Jellyfin favorite mark, Download, and Skip intro / recap / credits.

#if canImport(UIKit)
/// The system AirPlay button (picks an Apple TV or AirPlay speaker for the video and sound).
struct AirPlayButton: UIViewRepresentable {
    /// Only used on the Mac (iOS routes the whole app's playback).
    var player: AVPlayer? = nil
    var tint: UIColor = .white

    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = tint
        v.activeTintColor = tint
        v.prioritizesVideoDevices = true
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#else
struct AirPlayButton: NSViewRepresentable {
    var player: AVPlayer?

    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.player = player
        v.isRoutePickerButtonBordered = false
        return v
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) { nsView.player = player }
}
#endif

/// "Skip intro" / "Skip recap" / "Skip credits" while the player is in a part the server marked (Jellyfin's
/// media segments, filled in by the Intro Skipper plugin). In the credits of an episode with another one
/// after it, the button plays the next episode.
struct SkipSegmentButton: View {
    @Environment(AppModel.self) private var model
    let player: PlayerModel

    var body: some View {
        if let c = player.current, c.isVod, let list = model.vod.segments[c.streamId],
           let seg = MediaSegment.current(list, at: player.vodPosition) {
            let next = seg.kind == .outro && player.index + 1 < player.queue.count
            Button {
                if next { player.zap(1) } else { player.seek(to: seg.end) }
            } label: {
                Label(next ? "Next episode" : seg.kind.skipTitle, systemImage: "forward.fill")
                    .font(.headline)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
        }
    }
}

extension AppModel {
    /// The Jellyfin server a playing movie or episode comes from.
    func jellyfinServer(for channel: Channel) -> Playlist? {
        guard channel.isVod, let p = playlists.first(where: { $0.id == channel.playlistId }), p.isJellyfin else { return nil }
        return p
    }

    /// Favorite mark and skip times for what's playing (Jellyfin only; asked once per title).
    func loadPlayerExtras() {
        guard let c = player.current, let p = jellyfinServer(for: c) else { return }
        vod.loadPlayerExtras(c, playlist: p)
    }
}
