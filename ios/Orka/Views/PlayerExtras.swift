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

// MARK: Audio and subtitles (Alex, Dec 2026)

extension PlayerModel {
    /// The audio/subtitles button shows for every movie or episode (so a one-track file says so), and on live TV
    /// when the stream has a choice.
    var showsTrackButton: Bool { isVod || !audioTracks.isEmpty || !subtitleTracks.isEmpty }
}

/// The player's speech-bubble button: opens the audio and subtitle lists.
struct TracksButton: View {
    let player: PlayerModel
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        let on = player.selectedSubtitleTrack != nil
        Button(action: action) {
            Image(systemName: on ? "captions.bubble.fill" : "captions.bubble")
                .font(.system(size: size * 0.4, weight: .semibold))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Audio and subtitles")
    }
}

/// Audio tracks and subtitles; picking one switches to it (the choice then sticks for the next episodes).
struct TracksSheet: View {
    let player: PlayerModel
    let done: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    let audio = player.audioTracks
                    if audio.isEmpty {
                        Text("This video has one audio track.").foregroundStyle(.secondary)
                    }
                    ForEach(audio) { track in
                        row(track.label, detail: track.detail ?? track.title, selected: track.id == player.selectedAudioTrack) {
                            if track.id != player.selectedAudioTrack { player.selectAudioTrack(track.id) }
                        }
                    }
                } header: {
                    Text("Audio")
                } footer: {
                    Text(Self.audioFooter)
                }
                Section {
                    let subs = player.subtitleTracks
                    if subs.isEmpty {
                        Text("This video has no subtitles.").foregroundStyle(.secondary)
                    } else {
                        row("Off", detail: nil, selected: player.selectedSubtitleTrack == nil) {
                            player.selectSubtitleTrack(nil)
                        }
                        ForEach(subs) { track in
                            row(track.label, detail: track.detail, selected: track.id == player.selectedSubtitleTrack) {
                                player.selectSubtitleTrack(track.id)
                            }
                        }
                    }
                } header: {
                    Text("Subtitles")
                } footer: {
                    if player.subtitleTracks.contains(where: \.isImage) {
                        Text("PGS and DVD subtitles are pictures: from a server, the video is converted with them drawn in, so they can take a moment to start.")
                    }
                }
            }
            .navigationTitle("Audio and subtitles")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done)
                }
            }
        }
    }

    private func row(_ title: String, detail: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            done()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    if let detail, detail != title {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    static var audioFooter: String {
        let saved = AudioLanguage.saved()
        let name = saved.isEmpty ? "the file's default" : (AudioLanguage.name(saved) ?? saved)
        return "Videos start in \(name) when they have it (Settings > Player > Audio language). What you pick here carries on to the next episodes."
    }
}
