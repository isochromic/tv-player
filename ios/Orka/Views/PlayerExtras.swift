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
/// after it, the button plays the next episode. The same corner also shows the "Skipped intro" note after an
/// automatic skip and the Up next card at the end of an episode (Settings > Movies and Shows).
struct SkipSegmentButton: View {
    @Environment(AppModel.self) private var model
    let player: PlayerModel

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            if let next = player.upNext {
                UpNextCard(player: player, next: next)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            } else if let notice = player.skipNotice {
                Label(notice, systemImage: "forward.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.opacity)
            } else if let c = player.current, c.isVod, let list = model.vod.segments[c.streamId],
                      let seg = MediaSegment.current(list, at: player.vodPosition) {
                let next = seg.kind == .outro && player.nextEpisode() != nil
                Button {
                    if !(next && player.playNextEpisode()) { player.seek(to: seg.end) }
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
        .animation(.snappy, value: player.upNext?.streamId)
        .animation(.snappy, value: player.skipNotice)
    }
}

/// End of an episode: "Next episode in 8", its name, a bar filling up, Play now and Cancel.
private struct UpNextCard: View {
    let player: PlayerModel
    let next: Channel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Next episode in \(player.upNextSeconds)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tint)
                .contentTransition(.numericText(countsDown: true))
            Text(next.name)
                .font(.headline)
                .lineLimit(2)
            ProgressView(value: Double(PlayerModel.upNextCountdown - player.upNextSeconds),
                         total: Double(PlayerModel.upNextCountdown))
                .animation(.linear(duration: 1), value: player.upNextSeconds)
            HStack(spacing: 10) {
                Button {
                    player.playUpNext()
                } label: {
                    Label("Play now", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                Button("Cancel") { player.cancelUpNext() }
                    .font(.subheadline)
                    .buttonStyle(.glass)
            }
        }
        .padding(16)
        .frame(width: 300)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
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
