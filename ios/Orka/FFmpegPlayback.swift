import AVFoundation
import Combine
import OrkaCore
import SwiftUI

/// What the FFmpeg engine is doing, in the terms PlayerModel needs.
enum FFmpegPhase: Equatable {
    case idle, loading, playing, paused, rebuffering, reconnecting, ended
    case failed(String)
}

#if canImport(AetherEngine)
import AetherEngine

/// The second video engine: AetherEngine (FFmpeg reads the stream, VideoToolbox decodes it,
/// AVPlayer still shows it where it can). PlayerModel uses it when AVPlayer can't open a stream
/// (MKV, AVI, raw .ts, odd IPTV streams) or keeps failing on it. One engine for the app's lifetime.
@MainActor
final class FFmpegPlayback {
    static let isAvailable = true

    /// Created the first time a stream needs it, so launch never pays for it.
    private(set) var engine: AetherEngine?
    private var cancellables = Set<AnyCancellable>()
    private var loadTask: Task<Void, Never>?

    var onPhase: ((FFmpegPhase) -> Void)?
    /// Seconds played and total length, about once a second.
    var onTime: ((Double, Double) -> Void)?
    /// The stream's audio tracks changed (or which one plays).
    var onAudioTracks: (() -> Void)?

    private func makeEngine() -> AetherEngine? {
        if let engine { return engine }
        guard let e = try? AetherEngine() else { return nil }
        // We show the picture through AetherPlayerSurface (a bare layer), not AVPlayerViewController.
        e.nativeAudioSessionActivationEnabled = true
        e.$playbackPhase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in self?.phaseChanged(phase) }
            .store(in: &cancellables)
        e.clock.$currentTime
            .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .sink { [weak self, weak e] t in
                guard let e else { return }
                self?.onTime?(t, e.duration)
            }
            .store(in: &cancellables)
        e.$audioTracks.combineLatest(e.$activeAudioTrackIndex)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.onAudioTracks?() }
            .store(in: &cancellables)
        e.$subtitleTracks.combineLatest(e.$activeSubtitleTrackIndex)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.onAudioTracks?() }
            .store(in: &cancellables)
        engine = e
        return e
    }

    /// The stream's audio tracks (ids = the engine's stream index). Empty when AVPlayer picks the audio
    /// itself (the engine's pass-through route for remote HLS), where choosing here would do nothing.
    var audioTracks: [AudioTrack] {
        guard let engine, engine.videoRoute != .remoteBypass else { return [] }
        return engine.audioTracks.map {
            AudioTrack(id: $0.id, language: $0.language, title: $0.name.isEmpty ? nil : $0.name, codec: $0.codec,
                       channels: $0.channels, isDefault: $0.isDefault, isCommentary: $0.isCommentary)
        }
    }

    var activeAudioTrack: Int? { engine?.activeAudioTrackIndex }

    func selectAudioTrack(_ id: Int) { engine?.selectAudioTrack(index: id) }

    /// The stream's subtitle tracks (ids = the engine's). The engine hands back the words; `FFmpegSubtitles` draws them.
    var subtitleTracks: [SubtitleTrack] {
        guard let engine, engine.videoRoute != .remoteBypass else { return [] }
        return engine.subtitleTracks.map {
            SubtitleTrack(id: $0.id, language: $0.language, title: $0.name.isEmpty ? nil : $0.name, codec: $0.codec,
                          isDefault: $0.isDefault, isForced: $0.isForced, isHearingImpaired: $0.isHearingImpaired,
                          isExternal: $0.isExternal)
        }
    }

    var activeSubtitleTrack: Int? { engine?.activeSubtitleTrackIndex }
    func selectSubtitleTrack(_ id: Int) { engine?.selectSubtitleTrack(index: id) }
    func clearSubtitle() { engine?.clearSubtitle() }

    /// False if the engine couldn't be created (the caller stays on AVPlayer).
    /// [audioLanguage]: two-letter code of the language to start with ("" = the file's default track).
    func load(url: URL, headers: [String: String], isLive: Bool, startPosition: Double?, audioLanguage: String) -> Bool {
        guard let e = makeEngine() else { return false }
        var options = LoadOptions()
        options.httpHeaders = headers
        options.isLive = isLive
        if !audioLanguage.isEmpty { options.preferredAudioLanguages = [audioLanguage] }
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            do {
                let start = (startPosition ?? 0) > 0 ? startPosition : nil
                _ = try await e.load(url: url, startPosition: start, options: options)
            } catch is CancellationError {
                // A newer load replaced this one: not a failure.
            } catch {
                guard !Task.isCancelled else { return }
                self?.onPhase?(.failed(error.localizedDescription))
            }
        }
        return true
    }

    func play() { engine?.play() }
    func pause() { engine?.pause() }

    func stop() {
        loadTask?.cancel()
        loadTask = nil
        guard let engine, engine.state != .idle else { return }
        engine.stop()
    }

    var currentTime: Double { engine?.currentTime ?? 0 }
    var duration: Double { engine?.duration ?? 0 }
    var canSeek: Bool { engine?.canSeek ?? false }

    func seek(to seconds: Double) {
        guard let engine else { return }
        Task { await engine.seek(to: seconds) }
    }

    /// The engine's own AVPlayerLayer when it plays through AVPlayer (nil on its software path).
    var pictureInPictureLayer: AVPlayerLayer? { engine?.nativePlayerLayer }

    func setPictureInPictureActive(_ active: Bool) {
        engine?.pictureInPictureActive = active
    }

    private func phaseChanged(_ phase: PlaybackPhase) {
        switch phase {
        case .idle: onPhase?(.idle)
        case .loading, .seeking: onPhase?(.loading)
        case .playing: onPhase?(.playing)
        case .paused: onPhase?(.paused)
        case .rebuffering: onPhase?(.rebuffering)
        case .stalled: onPhase?(.reconnecting)
        case .ended: onPhase?(.ended)
        case .error(let message): onPhase?(.failed(message))
        @unknown default: break
        }
    }
}

/// The FFmpeg engine's video surface (it swaps its own layer in per stream), with its subtitles on top.
struct FFmpegSurface: View {
    let playback: FFmpegPlayback

    var body: some View {
        if let engine = playback.engine {
            AetherPlayerSurface(engine: engine)
                .overlay { FFmpegSubtitles(engine: engine, clock: engine.clock) }
        } else {
            Color.black
        }
    }
}

/// The engine only decodes subtitles; this draws the ones due now near the bottom of the picture.
private struct FFmpegSubtitles: View {
    @ObservedObject var engine: AetherEngine
    @ObservedObject var clock: PlaybackClock

    var body: some View {
        // Cues carry the stream's own clock (source time), not the time shown on the seek bar.
        let now = clock.sourceTime
        let due = engine.activeSubtitleTrackIndex == nil ? [] : engine.subtitleCues.filter { now >= $0.startTime && now <= $0.endTime }
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Color.clear
                VStack(spacing: 4) {
                    ForEach(due) { cue in
                        switch cue.body {
                        case .text(let text):
                            line(text, width: geo.size.width)
                        case .richText(let runs):
                            line(runs.map(\.text).joined(), width: geo.size.width)
                        case .image(let image):
                            Image(decorative: image.cgImage, scale: 1)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: geo.size.width * 0.9,
                                       maxHeight: geo.size.height * 0.3)
                        @unknown default:
                            EmptyView()
                        }
                    }
                }
                .padding(.bottom, geo.size.height * 0.06)
            }
        }
        .allowsHitTesting(false)
    }

    private func line(_ text: String, width: CGFloat) -> some View {
        Text(text)
            .font(.system(size: max(15, min(30, width / 34)), weight: .semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .shadow(color: .black, radius: 2)
            .shadow(color: .black.opacity(0.8), radius: 4)
            .padding(.horizontal, 24)
    }
}

#else

/// Stand-in when the app is built without AetherEngine: everything stays on AVPlayer.
@MainActor
final class FFmpegPlayback {
    static let isAvailable = false
    var onPhase: ((FFmpegPhase) -> Void)?
    var onTime: ((Double, Double) -> Void)?
    var onAudioTracks: (() -> Void)?
    var audioTracks: [AudioTrack] { [] }
    var activeAudioTrack: Int? { nil }
    func selectAudioTrack(_ id: Int) {}
    var subtitleTracks: [SubtitleTrack] { [] }
    var activeSubtitleTrack: Int? { nil }
    func selectSubtitleTrack(_ id: Int) {}
    func clearSubtitle() {}
    func load(url: URL, headers: [String: String], isLive: Bool, startPosition: Double?, audioLanguage: String) -> Bool { false }
    func play() {}
    func pause() {}
    func stop() {}
    var currentTime: Double { 0 }
    var duration: Double { 0 }
    var canSeek: Bool { false }
    func seek(to seconds: Double) {}
    var pictureInPictureLayer: AVPlayerLayer? { nil }
    func setPictureInPictureActive(_ active: Bool) {}
}

struct FFmpegSurface: View {
    let playback: FFmpegPlayback
    var body: some View { Color.black }
}

#endif
