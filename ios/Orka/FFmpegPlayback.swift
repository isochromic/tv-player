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

/// The FFmpeg engine's video surface (it swaps its own layer in per stream).
struct FFmpegSurface: View {
    let playback: FFmpegPlayback

    var body: some View {
        if let engine = playback.engine {
            AetherPlayerSurface(engine: engine)
        } else {
            Color.black
        }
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
