import AVFoundation
import AVKit
import Combine
import MediaPlayer
import Observation
import OrkaCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Owns the one AVPlayer: queue, channel up/down, reconnecting, picture in picture,
/// lock screen controls. It keeps playing when the full screen player is closed, so the
/// mini player can keep showing it.
@MainActor
@Observable
final class PlayerModel {
    private(set) var queue: [Channel] = []
    private(set) var index = 0
    private(set) var isPaused = false
    private(set) var status = ""
    private(set) var failed = false

    var current: Channel? { queue.indices.contains(index) ? queue[index] : nil }
    /// A movie or episode (not live): seeking covers the whole file, the end is the end.
    var isVod: Bool { current?.isVod ?? false }
    /// Seconds watched and total, for a movie or episode's seek bar.
    private(set) var vodPosition: Double = 0
    private(set) var vodDuration: Double = 0
    /// Where a movie or episode should start (resume), asked when it loads.
    @ObservationIgnored var resumePosition: (@MainActor (Channel) -> Double?)?
    /// Reports how far into a movie or episode we are (every few seconds, and when it stops).
    @ObservationIgnored var onVodProgress: (@MainActor (Channel, Double, Double) -> Void)?
    /// A movie or episode stopped playing (closed, finished, or another one started). Position in seconds.
    @ObservationIgnored var onVodEnded: (@MainActor (Channel, Double) -> Void)?
    /// The episode after this one when the queue has run out (first of the next season), from the show's details.
    @ObservationIgnored var episodeAfter: (@MainActor (Channel) -> Channel?)?
    /// Skip times (intro, credits…) for what's playing; Jellyfin only.
    @ObservationIgnored var segmentsFor: (@MainActor (Channel) -> [MediaSegment]?)?
    /// End of an episode with "Play next episode automatically" on: the one coming up, and seconds left.
    private(set) var upNext: Channel?
    private(set) var upNextSeconds = 0
    static let upNextCountdown = 10
    /// "Skipped intro" for a moment after an automatic skip.
    private(set) var skipNotice: String?
    @ObservationIgnored private var upNextTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    /// Segments already skipped by themselves (by start time), so seeking back into one doesn't skip it again.
    @ObservationIgnored private var autoSkipped = Set<Double>()
    /// nextEpisode() for the current stream id (building a Jellyfin address starts a server session id).
    @ObservationIgnored private var nextCache: (String, Channel?)?
    @ObservationIgnored private var pendingSeek: Double?
    @ObservationIgnored private var seekCheck: Task<Void, Never>?
    /// The spot a seek bar jump is heading for, until AVPlayer says it got there. Meanwhile the clock ticks
    /// (still from the old spot) don't move the bar back, which made scrubbing look like it hadn't worked.
    @ObservationIgnored private var seekingTo: Double?
    @ObservationIgnored private var seekGeneration = 0
    @ObservationIgnored private var timeObserver: Any?

    @ObservationIgnored let avPlayer = AVPlayer()
    /// The second engine (FFmpeg, through AetherEngine) for streams AVPlayer can't play.
    @ObservationIgnored let ffmpeg = FFmpegPlayback()
    /// Which engine is playing the current stream. Views show the matching video surface.
    private(set) var activeEngine: PlaybackEngine = .apple
    /// Settings > Player > Video engine.
    @ObservationIgnored var engineMode: EngineMode = .automatic
    /// The engines still worth trying for the current stream, best first.
    @ObservationIgnored private var enginePlan: [PlaybackEngine] = [.apple]
    /// The current stream has shown a picture on the engine in use (so a failure is a drop, not "can't play").
    @ObservationIgnored private var hasPlayed = false
    @ObservationIgnored var urlProvider: (@MainActor (Channel) -> URL?)?
    @ObservationIgnored var headersProvider: (@MainActor (Channel) -> [String: String])?
    @ObservationIgnored var onTuned: (@MainActor (Channel) -> Void)?
    /// Picture in picture took over: close the full screen player.
    @ObservationIgnored var onPictureInPictureStarted: (@MainActor () -> Void)?
    /// The PiP window's "back to app" button: reopen the full screen player.
    @ObservationIgnored var onRestoreFromPictureInPicture: (@MainActor () -> Void)?
    private(set) var isPictureInPictureActive = false
    @ObservationIgnored private var pipDelegate: PiPDelegate?
    /// Video surfaces that asked for picture in picture while it was showing (newest last).
    @ObservationIgnored private var pendingLayers: [WeakLayer] = []
    @ObservationIgnored fileprivate var restoringFromPiP = false
    /// iOS waits for this before it shrinks the PiP window back into the app: it is called
    /// once the full screen player's video surface is really on screen again.
    @ObservationIgnored private var restoreCompletion: ((Bool) -> Void)?
    @ObservationIgnored private var restoreFallback: Task<Void, Never>?
    @ObservationIgnored private var restoreCheck: Task<Void, Never>?

    @ObservationIgnored private var pip: AVPictureInPictureController?
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var itemCancellable: AnyCancellable?
    @ObservationIgnored private var endCancellable: AnyCancellable?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var retryPending = false
    @ObservationIgnored private var stallTask: Task<Void, Never>?
    @ObservationIgnored private var zapTask: Task<Void, Never>?
    @ObservationIgnored private var remoteCommandsReady = false
    @ObservationIgnored private var retries = 0
    private let maxRetries = 6
    /// A live stream that has been "waiting" this long without an error is treated as dropped.
    private let stallTimeout: Duration = .seconds(15)

    init() {
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in self?.tick(time.seconds) }
        }
        avPlayer.publisher(for: \.timeControlStatus)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                Task { @MainActor in self?.timeControlChanged(value) }
            }
            .store(in: &cancellables)
        // Keeps our paused state in step when something else pauses or resumes the player:
        // the PiP window's own play/pause button, a phone call, AirPods taken out.
        NotificationCenter.default.publisher(for: AVPlayer.rateDidChangeNotification, object: avPlayer)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in
                let reason = note.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason
                Task { @MainActor in self?.rateChanged(reason: reason) }
            }
            .store(in: &cancellables)
        ffmpeg.onPhase = { [weak self] phase in self?.ffmpegPhaseChanged(phase) }
        ffmpeg.onAudioTracks = { [weak self] in
            guard let self, self.activeEngine == .ffmpeg else { return }
            self.refreshAudioTracks()
        }
        applyAudioCriteria()
        ffmpeg.onTime = { [weak self] seconds, duration in
            guard let self, self.activeEngine == .ffmpeg else { return }
            self.tick(seconds, duration: duration)
        }
    }

    // MARK: Control

    func start(queue: [Channel], index: Int) {
        reportVodProgress(ending: true)
        zapTask?.cancel()
        activateAudio()
        self.queue = queue
        self.index = index
        load()
        if let c = current { onTuned?(c) }
    }

    /// Fills in the episodes around the one playing without touching the video. `list` must hold that episode;
    /// ignored when something else plays by now. `carryOn`: if it has ended meanwhile, offer the next one.
    func surroundCurrent(with list: [Channel], carryOn: Bool = false) {
        guard let c = current, c.isVod, let i = list.firstIndex(where: { $0.id == c.id }) else { return }
        var next = list
        next[i] = c // keeps the address that is playing
        queue = next
        index = i
        nextCache = nil
        if carryOn, status == "Finished", upNext == nil, vodDuration > 0, vodPosition >= vodDuration { offerNextEpisode() }
    }

    /// Channel up/down. A short delay lets you flick through several channels without starting each stream.
    func zap(_ delta: Int) {
        guard !queue.isEmpty else { return }
        cancelUpNext()
        reportVodProgress(ending: true)
        index = ((index + delta) % queue.count + queue.count) % queue.count
        status = "Loading…"
        failed = false
        cancelRetry()
        zapTask?.cancel()
        updateNowPlaying()
        zapTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.load()
            if let c = self.current { self.onTuned?(c) }
        }
    }

    // MARK: Next episode and automatic skips

    /// The episode after the one playing: next in the queue, else the first of the next season. Nil for movies.
    func nextEpisode() -> Channel? {
        guard let c = current, c.isVod else { return nil }
        if index + 1 < queue.count {
            let n = queue[index + 1]
            return n.streamId.hasPrefix("vod.e.") ? n : nil
        }
        guard c.streamId.hasPrefix("vod.e.") else { return nil }
        if let cached = nextCache, cached.0 == c.streamId { return cached.1 }
        var n = episodeAfter?(c)
        // A shuffled queue that ran out: everything was in it already.
        if let found = n, queue.contains(where: { $0.streamId == found.streamId }) { n = nil }
        nextCache = (c.streamId, n)
        return n
    }

    /// Plays nextEpisode() (adding it to the queue when it starts a new season). False when there is none.
    @discardableResult
    func playNextEpisode() -> Bool {
        guard let n = nextEpisode() else { return false }
        if index + 1 >= queue.count { queue.append(n) }
        zap(1)
        return true
    }

    /// Previous (always shown for movies and episodes): back to the start of this one; pressed again within
    /// the first 5 seconds, the episode before (if there is one).
    func previousOrRestart() {
        guard isVod else { zap(-1); return }
        if vodPosition > 5 || index == 0 { seek(to: 0) } else { zap(-1) }
    }

    func cancelUpNext() {
        upNextTask?.cancel()
        upNextTask = nil
        upNext = nil
    }

    /// The Up next card's "Play now".
    func playUpNext() {
        cancelUpNext()
        playNextEpisode()
    }

    private func startUpNext(_ next: Channel) {
        cancelUpNext()
        upNext = next
        upNextSeconds = Self.upNextCountdown
        upNextTask = Task { [weak self] in
            while let self, self.upNextSeconds > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                self.upNextSeconds -= 1
            }
            guard !Task.isCancelled, let self else { return }
            self.upNext = nil
            self.upNextTask = nil
            self.playNextEpisode()
        }
    }

    /// Settings > Movies and Shows: intros (and recaps) and credits can skip by themselves (both off by default).
    private func checkAutoSkip(_ seconds: Double) {
        guard let c = current, let list = segmentsFor?(c), !list.isEmpty,
              let seg = MediaSegment.current(list, at: seconds) else { return }
        let defaults = UserDefaults.standard
        let wanted: Bool
        switch seg.kind {
        case .intro, .recap: wanted = defaults.bool(forKey: "auto_skip_intros")
        case .outro: wanted = defaults.bool(forKey: "auto_skip_credits")
        default: wanted = false
        }
        guard wanted, autoSkipped.insert(seg.start).inserted else { return }
        if seg.kind == .outro, playNextEpisode() { return }
        seek(to: seg.end)
        showSkipNotice(seg.kind == .outro ? "Skipped credits" : seg.kind == .recap ? "Skipped recap" : "Skipped intro")
    }

    private func showSkipNotice(_ text: String) {
        skipNotice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.skipNotice = nil
        }
    }

    func togglePlay() {
        if failed {
            load()
            return
        }
        setPaused(!isPaused)
    }

    func setPaused(_ paused: Bool) {
        guard current != nil else { return }
        if !paused { cancelUpNext() }
        if failed && !paused {
            load()
            return
        }
        isPaused = paused
        if activeEngine == .ffmpeg {
            if paused { ffmpeg.pause() } else { ffmpeg.play() }
            updateNowPlaying()
            return
        }
        if paused {
            stallTask?.cancel()
            avPlayer.pause()
        } else {
            jumpToLiveIfBehind()
            avPlayer.play()
        }
        updateNowPlaying()
    }

    /// After a long pause the spot we stopped at may have dropped out of the live stream's
    /// window; playing from there fails, so jump to "live" instead.
    private func jumpToLiveIfBehind() {
        guard !isVod else { return }
        guard let item = avPlayer.currentItem,
              let range = item.seekableTimeRanges.last?.timeRangeValue,
              range.duration.seconds > 1 else { return }
        let now = avPlayer.currentTime().seconds
        if !now.isFinite || now < range.start.seconds + 1 {
            avPlayer.seek(to: range.end)
        }
    }

    private func rateChanged(reason: AVPlayer.RateDidChangeReason?) {
        guard current != nil, !failed, !retryPending, activeEngine == .apple,
              let item = avPlayer.currentItem, item.status != .failed, item.error == nil else { return }
        let playing = avPlayer.rate != 0
        switch reason {
        case .setRateCalled?, .audioSessionInterrupted?:
            // Ignore the moment iOS hands the video back from PiP: we resume it ourselves.
            if restoringFromPiP || restoreCheck != nil && !playing { return }
            if playing == isPaused {
                isPaused = !playing
                if isPaused { stallTask?.cancel() }
                updateNowPlaying()
            }
        default:
            break
        }
    }

    func stop() {
        cancelUpNext()
        reportVodProgress(ending: true)
        zapTask?.cancel()
        cancelRetry()
        stallTask?.cancel()
        restoreCheck?.cancel()
        restoreCheck = nil
        itemCancellable = nil
        endCancellable = nil
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        ffmpeg.stop()
        activeEngine = .apple
        enginePlan = [.apple]
        queue = []
        index = 0
        status = ""
        failed = false
        isPaused = false
        retries = 0
        vodPosition = 0
        vodDuration = 0
        pendingSeek = nil
        seekingTo = nil
        seekCheck?.cancel()
        resetLocalTracks()
        audioOverride = nil
        subtitleOverride = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        // Hand the audio back so music or podcasts can resume. (The Mac has no audio session.)
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    // MARK: Audio session and lock screen

    /// Claimed only when something starts playing, so opening Kroma never stops other apps' audio.
    private func activateAudio() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
        #endif
        setUpRemoteCommands()
    }

    private func setUpRemoteCommands() {
        guard !remoteCommandsReady else { return }
        remoteCommandsReady = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.setPaused(false) }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.setPaused(true) }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlay() }
            return .success
        }
        // Next/previous on the lock screen or headphones change channel.
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.zap(1) }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.zap(-1) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let c = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: c.name,
            MPMediaItemPropertyArtist: "Kroma",
            MPNowPlayingInfoPropertyIsLiveStream: !c.isVod,
            MPNowPlayingInfoPropertyPlaybackRate: isPaused ? 0.0 : 1.0,
        ]
    }

    // MARK: Audio and subtitle tracks (Alex, Dec 2026: pick them while playing; audio in English unless changed)

    /// Where the current stream's track lists come from.
    private enum TrackSource {
        case none
        /// AVPlayer's own list (HLS renditions, the tracks of an MP4).
        case apple(AVMediaSelectionGroup)
        /// AetherEngine's list (MKV and the rest).
        case engine
    }
    @ObservationIgnored private var audioSource: TrackSource = .none
    @ObservationIgnored private var subtitleSource: TrackSource = .none
    /// Tracks the player itself found in the stream (audio only kept when there are two or more).
    private var localAudio: [AudioTrack] = []
    private var selectedLocalAudio: Int?
    private var localSubtitles: [SubtitleTrack] = []
    private var selectedLocalSubtitle: Int?
    /// A language picked by hand: following episodes start in it too, until playback stops.
    @ObservationIgnored private(set) var audioOverride: String?
    /// Subtitles picked by hand (two-letter code; "" = turned off): following episodes keep it, until playback stops.
    @ObservationIgnored private(set) var subtitleOverride: String?
    /// Jellyfin's converted (HLS) streams carry one audio track and at most one subtitle track; the server lists
    /// the file's tracks and switching means asking for the stream again. AppModel answers from the server's list.
    @ObservationIgnored var serverTracksFor: (@MainActor (Channel) -> ServerTracks?)?
    /// Builds the same movie/episode carrying other server tracks (nil if it can't).
    @ObservationIgnored var serverTracksSwitch: (@MainActor (Channel, ServerTracks) -> Channel?)?

    /// Two-letter code to start streams in: a hand-picked one, else Settings > Player > Audio language
    /// (English unless changed; "" = the file's own default).
    var preferredAudioLanguage: String { audioOverride ?? AudioLanguage.saved() }
    /// Subtitles to turn on for the next episode (nil = off): only once picked by hand.
    var preferredSubtitleLanguage: String? { subtitleOverride.flatMap { $0.isEmpty ? nil : $0 } }

    private var serverTracks: ServerTracks? { current.flatMap { serverTracksFor?($0) } }

    /// The audio tracks of what's playing, when there's a choice (two or more), else empty.
    var audioTracks: [AudioTrack] {
        if localAudio.count >= 2 { return localAudio }
        guard let server = serverTracks, server.audio.count >= 2 else { return [] }
        return server.audio
    }

    /// The id (in `audioTracks`) of the track playing.
    var selectedAudioTrack: Int? {
        if localAudio.count >= 2 { return selectedLocalAudio }
        return serverTracks?.selectedAudio
    }

    /// The subtitle tracks of what's playing (Jellyfin's list for its converted streams, else the stream's own).
    var subtitleTracks: [SubtitleTrack] {
        if let server = serverTracks, !server.subtitles.isEmpty { return server.subtitles }
        return localSubtitles
    }

    /// The id (in `subtitleTracks`) of the subtitles showing; nil = off.
    var selectedSubtitleTrack: Int? {
        if let server = serverTracks, !server.subtitles.isEmpty { return server.selectedSubtitle }
        return selectedLocalSubtitle
    }

    func selectAudioTrack(_ id: Int) {
        guard let track = audioTracks.first(where: { $0.id == id }) else { return }
        if let code = track.languageCode { audioOverride = code }
        if localAudio.count >= 2 {
            switch audioSource {
            case .apple(let group):
                guard let item = avPlayer.currentItem, group.options.indices.contains(id) else { return }
                item.select(group.options[id], in: group)
                selectedLocalAudio = id
            case .engine:
                ffmpeg.selectAudioTrack(id)
                selectedLocalAudio = id
            case .none:
                break
            }
            return
        }
        guard let c = current, var wanted = serverTracks else { return }
        wanted.selectedAudio = id
        if let next = serverTracksSwitch?(c, wanted) { replaceCurrent(next) }
    }

    /// Turns subtitles on with track [id], or off with nil.
    func selectSubtitleTrack(_ id: Int?) {
        let track = id.flatMap { i in subtitleTracks.first { $0.id == i } }
        if id != nil && track == nil { return }
        subtitleOverride = track.map { $0.languageCode ?? "" } ?? ""
        if let server = serverTracks, !server.subtitles.isEmpty {
            guard let c = current, server.selectedSubtitle != id else { return }
            var wanted = server
            wanted.selectedSubtitle = id
            if let next = serverTracksSwitch?(c, wanted) { replaceCurrent(next) }
            return
        }
        switch subtitleSource {
        case .apple(let group):
            guard let item = avPlayer.currentItem else { return }
            if let id, group.options.indices.contains(id) {
                item.select(group.options[id], in: group)
            } else {
                item.select(nil, in: group)
            }
            selectedLocalSubtitle = id
        case .engine:
            if let id { ffmpeg.selectSubtitleTrack(id) } else { ffmpeg.clearSubtitle() }
            selectedLocalSubtitle = id
        case .none:
            break
        }
    }

    /// Same movie or episode with a new address (other server tracks): picks up where it was.
    func replaceCurrent(_ channel: Channel) {
        guard queue.indices.contains(index), queue[index].streamId == channel.streamId else { return }
        queue[index] = channel
        if isVod, let to = seekingTo ?? (vodPosition > 1 ? vodPosition : nil) { pendingSeek = to }
        cancelRetry()
        stallTask?.cancel()
        retries = 0
        status = ""
        reload()
    }

    private func resetLocalTracks() {
        localAudio = []
        selectedLocalAudio = nil
        audioSource = .none
        localSubtitles = []
        selectedLocalSubtitle = nil
        subtitleSource = .none
    }

    /// AVPlayer picks the preferred language by itself among HLS renditions and MP4 tracks.
    private func applyAudioCriteria() {
        let lang = preferredAudioLanguage
        let criteria = lang.isEmpty ? nil : AVPlayerMediaSelectionCriteria(preferredLanguages: [lang], preferredMediaCharacteristics: nil)
        avPlayer.setMediaSelectionCriteria(criteria, forMediaCharacteristic: .audible)
    }

    private func refreshAudioTracks() {
        if activeEngine == .ffmpeg {
            let list = ffmpeg.audioTracks
            audioSource = list.count >= 2 ? .engine : .none
            localAudio = list.count >= 2 ? list : []
            selectedLocalAudio = ffmpeg.activeAudioTrack
            let subs = ffmpeg.subtitleTracks
            subtitleSource = subs.isEmpty ? .none : .engine
            localSubtitles = subs
            selectedLocalSubtitle = ffmpeg.activeSubtitleTrack
            // A language picked by hand on the episode before.
            if selectedLocalSubtitle == nil, !subs.isEmpty, let lang = preferredSubtitleLanguage,
               !appliedSubtitlePreference, let pick = SubtitleChoice.best(subs, language: lang) {
                appliedSubtitlePreference = true
                ffmpeg.selectSubtitleTrack(pick.id)
                selectedLocalSubtitle = pick.id
            }
            return
        }
        guard let item = avPlayer.currentItem else { return }
        Task { [weak self] in
            let audible = try? await item.asset.loadMediaSelectionGroup(for: .audible)
            let legible = try? await item.asset.loadMediaSelectionGroup(for: .legible)
            guard let self, item === self.avPlayer.currentItem, self.activeEngine == .apple else { return }
            if let group = audible, group.options.filter(\.isPlayable).count >= 2 {
                self.audioSource = .apple(group)
                self.localAudio = group.options.enumerated().map { i, o in
                    AudioTrack(id: i, language: o.extendedLanguageTag ?? o.locale?.identifier, title: o.displayName,
                               isDefault: group.defaultOption == o,
                               isCommentary: o.hasMediaCharacteristic(.isAuxiliaryContent))
                }
                let chosen = item.currentMediaSelection.selectedMediaOption(in: group)
                self.selectedLocalAudio = chosen.flatMap { group.options.firstIndex(of: $0) }
            }
            if let group = legible, !group.options.isEmpty {
                self.subtitleSource = .apple(group)
                self.localSubtitles = group.options.enumerated().map { i, o in
                    SubtitleTrack(id: i, language: o.extendedLanguageTag ?? o.locale?.identifier, title: o.displayName,
                                  isForced: o.hasMediaCharacteristic(.containsOnlyForcedSubtitles),
                                  isHearingImpaired: o.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility)
                                      || o.hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility))
                }
                // Jellyfin's converted stream carries only the subtitles asked for: show them.
                if let server = self.serverTracks, server.selectedSubtitle != nil, let first = group.options.first {
                    item.select(first, in: group)
                } else if let lang = self.preferredSubtitleLanguage, !self.appliedSubtitlePreference,
                          let pick = SubtitleChoice.best(self.localSubtitles, language: lang) {
                    self.appliedSubtitlePreference = true
                    item.select(group.options[pick.id], in: group)
                }
                let chosen = item.currentMediaSelection.selectedMediaOption(in: group)
                self.selectedLocalSubtitle = chosen.flatMap { group.options.firstIndex(of: $0) }
            }
        }
    }
    /// The hand-picked subtitle language was applied to the current stream already (once per stream).
    @ObservationIgnored private var appliedSubtitlePreference = false

    // MARK: Picture in picture

    /// Called by whichever video surface is on screen (full screen player or the mini player),
    /// so going to the home screen while something plays continues in picture in picture.
    func attach(layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        // Replacing the controller while PiP is showing would close the PiP window; wait for it to end.
        if pip?.isPictureInPictureActive == true {
            pendingLayers.removeAll { $0.layer == nil || $0.layer === layer }
            pendingLayers.append(WeakLayer(layer: layer))
            // Coming back from PiP: the full screen player is on screen now, so let iOS finish
            // shrinking the PiP window into it (after the cover has slid in).
            if restoreCompletion != nil {
                restoreFallback?.cancel()
                restoreFallback = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(450))
                    self?.finishRestore()
                }
            }
            return
        }
        if pip?.playerLayer === layer { return }
        let controller = AVPictureInPictureController(playerLayer: layer)
        #if os(iOS)
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        #endif
        if pipDelegate == nil { pipDelegate = PiPDelegate(model: self) }
        controller?.delegate = pipDelegate
        pip = controller
    }

    func togglePictureInPicture() {
        guard let pip else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() } else { pip.startPictureInPicture() }
    }

    /// Starts picture in picture. False if the phone can't right now (the caller then uses the mini player).
    @discardableResult
    func startPictureInPicture() -> Bool {
        guard let pip, pip.isPictureInPicturePossible, current != nil else { return false }
        pip.startPictureInPicture()
        return true
    }

    // MARK: Seeking (within what the stream keeps buffered)

    /// Jumps back or forward within the live stream's buffer. Forward past the end lands on "live".
    /// For a movie or episode the whole file can be sought.
    func seek(by seconds: Double) {
        if activeEngine == .ffmpeg {
            guard ffmpeg.canSeek else { return }
            var target = max(0, ffmpeg.currentTime + seconds)
            if isVod, vodDuration > 0 { target = min(target, vodDuration - 1) }
            ffmpeg.seek(to: target)
            return
        }
        if isVod {
            let end = vodDuration > 0 ? vodDuration - 1 : .greatestFiniteMagnitude
            // Several taps in a row add up (from where the last jump is heading, not where the picture still is).
            let from = seekingTo ?? avPlayer.currentTime().seconds
            seek(to: min(max(0, from + seconds), end))
            return
        }
        guard let item = avPlayer.currentItem,
              let range = item.seekableTimeRanges.last?.timeRangeValue,
              range.duration.seconds > 1 else { return }
        let now = avPlayer.currentTime().seconds
        let start = range.start.seconds
        let end = range.end.seconds
        let target = min(max(now + seconds, start), end)
        avPlayer.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    /// Picture size and bitrate of the current stream, for the info panel.
    func streamDetails() -> String? {
        if activeEngine == .ffmpeg { return "AetherEngine" }
        guard let item = avPlayer.currentItem else { return nil }
        var parts: [String] = []
        let size = item.presentationSize
        if size.width > 0 { parts.append("\(Int(size.width))×\(Int(size.height))") }
        if let event = item.accessLog()?.events.last {
            let bps = event.indicatedBitrate > 0 ? event.indicatedBitrate : event.observedBitrate
            if bps > 0 { parts.append(String(format: "%.1f Mbps", bps / 1_000_000)) }
        }
        parts.append("Apple")
        return parts.joined(separator: "  ·  ")
    }

    fileprivate func pictureInPictureDidStart() {
        isPictureInPictureActive = true
        if activeEngine == .ffmpeg { ffmpeg.setPictureInPictureActive(true) }
        onPictureInPictureStarted?()
    }

    /// The PiP window's "back to app" button. Reopens the full screen player and tells iOS
    /// it's done only once its video surface is on screen (or after a second at most).
    fileprivate func restoreUserInterface(completion: @escaping (Bool) -> Void) {
        restoringFromPiP = true
        restoreCompletion?(true)
        restoreCompletion = completion
        onRestoreFromPictureInPicture?()
        restoreFallback?.cancel()
        restoreFallback = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.finishRestore()
        }
    }

    private func finishRestore() {
        restoreFallback?.cancel()
        restoreFallback = nil
        let completion = restoreCompletion
        restoreCompletion = nil
        completion?(true)
    }

    fileprivate func pictureInPictureDidStop() {
        isPictureInPictureActive = false
        ffmpeg.setPictureInPictureActive(false)
        finishRestore()
        // Hand PiP to the surface that is on screen now. (One that asked during PiP may be gone:
        // the mini player disappears when the full screen player comes back.)
        let layers = pendingLayers.compactMap(\.layer)
        pendingLayers = []
        if let layer = layers.last(where: Self.isOnScreen) ?? layers.last {
            attach(layer: layer)
        }
        // Closing the PiP window (rather than going back to the app) stops the stream.
        if restoringFromPiP {
            restoringFromPiP = false
            resumeAfterPictureInPicture()
        } else {
            stop()
        }
    }

    /// Back from PiP: keep the stream going exactly where it is. Never reopen a stream that is
    /// still working: a shaky live stream that is just buffering would start over from nothing
    /// (Alex, Dec 2026: the reload after PiP could cost a play). A stream that is merely waiting
    /// is left to the usual 15 second stall check; only a failed item, or a picture that stays
    /// frozen while AVPlayer claims to play, is reopened.
    private func resumeAfterPictureInPicture() {
        guard current != nil, !failed else { return }
        if activeEngine == .ffmpeg {
            if !isPaused { ffmpeg.play() }
            return
        }
        if !isPaused && avPlayer.rate == 0 {
            jumpToLiveIfBehind()
            avPlayer.play()
        }
        restoreCheck?.cancel()
        lastCheckedTime = avPlayer.currentTime().seconds
        restoreCheck = Task { [weak self] in
            // Two looks 3 seconds apart: a frozen picture has to stay frozen for 6 seconds.
            var frozenLooks = 0
            for _ in 0..<2 {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self else { return }
                guard self.current != nil, !self.isPaused, !self.failed, !self.retryPending else { break }
                let item = self.avPlayer.currentItem
                if item == nil || item?.status == .failed {
                    self.restoreCheck = nil
                    self.reconnectNow()
                    return
                }
                switch self.avPlayer.timeControlStatus {
                case .paused:
                    // iOS left it paused on the way back: just play on.
                    self.avPlayer.play()
                    frozenLooks = 0
                case .waitingToPlayAtSpecifiedRate:
                    // Buffering: the stall check decides, as it does any other time.
                    frozenLooks = 0
                case .playing:
                    if !self.isAdvancing() { frozenLooks += 1 } else { frozenLooks = 0 }
                @unknown default:
                    break
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.restoreCheck = nil
            if frozenLooks >= 2, self.current != nil, !self.isPaused, !self.failed, !self.retryPending {
                self.reconnectNow()
            }
        }
    }

    @ObservationIgnored private var lastCheckedTime: Double = .nan

    /// True if playback moved forward since the PiP window closed (a frozen picture doesn't).
    private func isAdvancing() -> Bool {
        let now = avPlayer.currentTime().seconds
        defer { lastCheckedTime = now }
        guard now.isFinite, lastCheckedTime.isFinite else { return true }
        return now > lastCheckedTime + 0.5
    }

    /// Opens the stream again at once, keeping the usual retry count and backoff for later failures.
    private func reconnectNow() {
        cancelRetry()
        stallTask?.cancel()
        retries += 1
        status = "Reconnecting…"
        reload()
    }

    private static func isOnScreen(_ layer: AVPlayerLayer) -> Bool {
        #if canImport(UIKit)
        return (layer.delegate as? UIView)?.window != nil
        #else
        return (layer.delegate as? NSView)?.window != nil
        #endif
    }

    // MARK: Loading and reconnecting

    private func load() {
        cancelUpNext()
        autoSkipped = []
        vodPosition = 0
        vodDuration = 0
        pendingSeek = current.flatMap { c in c.isVod ? resumePosition?(c) : nil }
        seekingTo = nil
        seekCheck?.cancel()
        cancelRetry()
        failed = false
        retries = 0
        isPaused = false
        if let c = current, let url = urlProvider?(c) {
            enginePlan = EnginePlanner.order(for: url, mode: engineMode, ffmpegAvailable: FFmpegPlayback.isAvailable)
        } else {
            enginePlan = [.apple]
        }
        activeEngine = enginePlan.first ?? .apple
        reload()
        updateNowPlaying()
    }

    /// Moves the current stream to the next engine in its plan. False when there is none left.
    private func tryNextEngine() -> Bool {
        guard let i = enginePlan.firstIndex(of: activeEngine), i + 1 < enginePlan.count else { return false }
        enginePlan.removeFirst(i + 1)
        activeEngine = enginePlan[0]
        cancelRetry()
        stallTask?.cancel()
        retries = 0
        status = activeEngine == .ffmpeg ? "Trying AetherEngine…" : "Trying Apple…"
        reload()
        return true
    }

    private func reload() {
        guard let channel = current, let url = urlProvider?(channel) else {
            failed = true
            status = "This channel's playlist is missing."
            return
        }
        // Some M3U channels only play with a particular app name or referring site.
        let headers = headersProvider?(channel) ?? [:]
        // A movie that dropped picks up where it was.
        if channel.isVod, pendingSeek == nil, vodPosition > 5 { pendingSeek = vodPosition }
        // A jump still on its way belongs to the old item (its "not finished" answer must not reload again).
        seekingTo = nil
        seekGeneration += 1
        hasPlayed = false
        resetLocalTracks()
        appliedSubtitlePreference = false
        if activeEngine == .ffmpeg {
            itemCancellable = nil
            endCancellable = nil
            avPlayer.replaceCurrentItem(with: nil)
            let start = pendingSeek
            pendingSeek = nil
            if ffmpeg.load(url: url, headers: headers, isLive: !channel.isVod, startPosition: start,
                           audioLanguage: preferredAudioLanguage) {
                if retries == 0 && status.isEmpty { status = "Loading…" }
                return
            }
            // The engine couldn't start at all: stay on AVPlayer.
            enginePlan = [.apple]
            activeEngine = .apple
            pendingSeek = start
        } else {
            ffmpeg.stop()
        }
        let asset = headers.isEmpty
            ? AVURLAsset(url: url)
            : AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        applyAudioCriteria()
        observe(item)
        avPlayer.replaceCurrentItem(with: item)
        if !isPaused { avPlayer.play() }
        if retries == 0 { status = "Loading…" }
    }

    private func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
        retryPending = false
    }

    private func observe(_ item: AVPlayerItem) {
        itemCancellable = item.publisher(for: \.status)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                Task { @MainActor in self?.itemStatusChanged(value, item: item) }
            }
        endCancellable = NotificationCenter.default
            .publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .merge(with: NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item))
            .sink { [weak self] _ in
                // Live streams shouldn't end; treat it as a dropped connection. A movie just ends.
                Task { @MainActor in self?.itemEnded() }
            }
    }

    private func itemStatusChanged(_ value: AVPlayerItem.Status, item: AVPlayerItem) {
        guard item === avPlayer.currentItem, activeEngine == .apple else { return }
        switch value {
        case .failed:
            // AVPlayer can't play this kind of stream at all: no point retrying it there.
            if !hasPlayed, EnginePlanner.isFormatError(Self.errorChain(item.error)), tryNextEngine() { return }
            connectionDropped()
        case .readyToPlay:
            if !retryPending { status = "" }
            refreshAudioTracks()
            if let to = pendingSeek {
                pendingSeek = nil
                avPlayer.seek(to: CMTime(seconds: to, preferredTimescale: 600))
            }
        default: break
        }
    }

    private func timeControlChanged(_ value: AVPlayer.TimeControlStatus) {
        guard activeEngine == .apple else { return }
        switch value {
        case .playing:
            hasPlayed = true
            stallTask?.cancel()
            status = ""
            retries = 0
        case .waitingToPlayAtSpecifiedRate:
            if !failed && current != nil {
                if !retryPending { status = retries > 0 ? "Reconnecting…" : "Loading…" }
                watchForStall()
            }
        case .paused:
            stallTask?.cancel()
        @unknown default:
            break
        }
    }

    /// AVPlayer sometimes waits on a dead live stream forever without reporting an error.
    private func watchForStall() {
        stallTask?.cancel()
        let timeout = stallTimeout
        stallTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self else { return }
            if self.activeEngine == .apple,
               self.avPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate && !self.isPaused {
                self.connectionDropped()
            }
        }
    }

    private func itemEnded() {
        guard activeEngine == .apple else { return }
        guard isVod else { connectionDropped(); return }
        if let item = avPlayer.currentItem, item.status == .failed || item.error != nil {
            connectionDropped()
            return
        }
        movieFinished()
    }

    private func movieFinished() {
        isPaused = true
        stallTask?.cancel()
        status = "Finished"
        if vodDuration > 0 { vodPosition = vodDuration }
        reportVodProgress(ending: true)
        updateNowPlaying()
        offerNextEpisode()
    }

    /// Shows: the next episode starts after a countdown (Settings > Movies and Shows; on by default).
    private func offerNextEpisode() {
        if UserDefaults.standard.object(forKey: "autoplay_next") as? Bool ?? true, let next = nextEpisode() {
            startUpNext(next)
        }
    }

    private func tick(_ seconds: Double, duration: Double? = nil) {
        guard isVod, seconds.isFinite, pendingSeek == nil, seekingTo == nil else { return }
        if duration == nil, activeEngine != .apple { return }
        vodPosition = seconds
        let d = duration ?? avPlayer.currentItem?.duration.seconds ?? 0
        if d.isFinite, d > 0 { vodDuration = d }
        // Saved every 10 seconds of watching.
        if Int(seconds) % 10 == 0 { reportVodProgress() }
        checkAutoSkip(seconds)
    }

    private func reportVodProgress(ending: Bool = false) {
        guard let c = current, c.isVod else { return }
        if vodDuration > 0 { onVodProgress?(c, vodPosition, vodDuration) }
        if ending { onVodEnded?(c, vodPosition) }
    }

    /// Movies and episodes: jump to a spot (the seek bar).
    /// A small tolerance lets AVPlayer land on the nearest keyframe instead of decoding up to the exact frame,
    /// which is much quicker on the server's HLS. A newer jump replaces one still on its way.
    func seek(to seconds: Double) {
        guard isVod else { return }
        if upNext != nil { cancelUpNext() }
        let target = max(0, vodDuration > 0 ? min(seconds, vodDuration - 1) : seconds)
        vodPosition = target
        seekGeneration += 1
        let generation = seekGeneration
        if activeEngine == .ffmpeg {
            ffmpeg.seek(to: target)
            checkSeekLanded(target)
            return
        }
        seekingTo = target
        let tolerance = CMTime(seconds: 1.5, preferredTimescale: 600)
        avPlayer.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                      toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] finished in
            Task { @MainActor in
                guard let self, generation == self.seekGeneration, self.seekingTo != nil else { return }
                self.seekingTo = nil
                if finished {
                    self.seekCheck?.cancel()
                } else {
                    // Not replaced by a newer jump, yet it didn't get there: start the stream again from the spot.
                    self.vodPosition = target
                    self.pendingSeek = target
                    self.reload()
                }
            }
        }
        checkSeekLanded(target, wait: 15)
    }

    /// Some streams quietly ignore a jump (playback carries on where it was). If the player isn't near the
    /// spot a few seconds later, the stream starts again from there.
    private func checkSeekLanded(_ target: Double, wait: Double = 6) {
        seekCheck?.cancel()
        let id = current?.id
        seekCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled, self.current?.id == id, !self.failed else { return }
            self.seekingTo = nil
            let now = self.activeEngine == .ffmpeg ? self.ffmpeg.currentTime : self.avPlayer.currentTime().seconds
            guard now.isFinite, abs(now - target) > 20 else { return }
            self.vodPosition = target
            self.pendingSeek = target
            self.reload()
        }
    }

    private func connectionDropped() {
        // One failure often arrives twice (item failed + failed-to-end notice); count it once.
        guard current != nil, !failed, !retryPending else { return }
        stallTask?.cancel()
        if retries < maxRetries {
            retries += 1
            retryPending = true
            let attempt = retries
            status = "Reconnecting… (\(attempt))"
            retryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Double(attempt)))
                guard !Task.isCancelled, let self else { return }
                self.retryPending = false
                self.reload()
            }
        } else {
            // AVPlayer gave up: let the next engine have a go before telling the viewer.
            if tryNextEngine() { return }
            failed = true
            status = "This channel isn't responding. Tap play to try again."
            updateNowPlaying()
        }
    }

    // MARK: FFmpeg engine

    private func ffmpegPhaseChanged(_ phase: FFmpegPhase) {
        guard activeEngine == .ffmpeg, current != nil, !failed else { return }
        switch phase {
        case .idle, .paused:
            break
        case .loading:
            if !retryPending { status = retries > 0 ? "Reconnecting…" : "Loading…" }
        case .rebuffering:
            if !retryPending { status = "Loading…" }
        case .reconnecting:
            // The engine retries the connection itself.
            status = "Reconnecting…"
        case .playing:
            hasPlayed = true
            status = ""
            retries = 0
            refreshAudioTracks()
            // Picture in picture through the engine's own AVPlayerLayer, when it plays that way.
            if let layer = ffmpeg.pictureInPictureLayer, pip?.playerLayer !== layer { attach(layer: layer) }
        case .ended:
            if isVod {
                if vodDuration > 0 { vodPosition = vodDuration }
                movieFinished()
            } else {
                connectionDropped()
            }
        case .failed:
            // Never got going on this engine: try the next one (FFmpeg-first mode falls back to AVPlayer).
            if !hasPlayed, tryNextEngine() { return }
            connectionDropped()
        }
    }

    /// The error and the errors under it, as (domain, code) pairs.
    private static func errorChain(_ error: Error?) -> [(domain: String, code: Int)] {
        var out: [(domain: String, code: Int)] = []
        var next = error as NSError?
        while let e = next, out.count < 6 {
            out.append((domain: e.domain, code: e.code))
            next = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return out
    }
}

/// Receives picture-in-picture events (AVKit needs an NSObject for this).
private final class PiPDelegate: NSObject, AVPictureInPictureControllerDelegate {
    weak var model: PlayerModel?

    init(model: PlayerModel) {
        self.model = model
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak model] in model?.pictureInPictureDidStart() }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak model] in model?.pictureInPictureDidStop() }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        Task { @MainActor [weak model] in
            guard let model else {
                completionHandler(false)
                return
            }
            model.restoreUserInterface(completion: completionHandler)
        }
    }
}

/// Holds a video surface without keeping it alive after its view is gone.
private struct WeakLayer {
    weak var layer: AVPlayerLayer?
}
