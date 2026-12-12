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
    @ObservationIgnored private var pendingSeek: Double?
    @ObservationIgnored private var timeObserver: Any?

    @ObservationIgnored let avPlayer = AVPlayer()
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
    }

    // MARK: Control

    func start(queue: [Channel], index: Int) {
        reportVodProgress()
        zapTask?.cancel()
        activateAudio()
        self.queue = queue
        self.index = index
        load()
        if let c = current { onTuned?(c) }
    }

    /// Channel up/down. A short delay lets you flick through several channels without starting each stream.
    func zap(_ delta: Int) {
        guard !queue.isEmpty else { return }
        reportVodProgress()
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

    func togglePlay() {
        if failed {
            load()
            return
        }
        setPaused(!isPaused)
    }

    func setPaused(_ paused: Bool) {
        guard current != nil else { return }
        if failed && !paused {
            load()
            return
        }
        isPaused = paused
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
        guard current != nil, !failed, !retryPending,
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
        reportVodProgress()
        zapTask?.cancel()
        cancelRetry()
        stallTask?.cancel()
        restoreCheck?.cancel()
        restoreCheck = nil
        itemCancellable = nil
        endCancellable = nil
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        queue = []
        index = 0
        status = ""
        failed = false
        isPaused = false
        retries = 0
        vodPosition = 0
        vodDuration = 0
        pendingSeek = nil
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
        if isVod {
            let end = vodDuration > 0 ? vodDuration - 1 : .greatestFiniteMagnitude
            seek(to: min(max(0, avPlayer.currentTime().seconds + seconds), end))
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
        guard let item = avPlayer.currentItem else { return nil }
        var parts: [String] = []
        let size = item.presentationSize
        if size.width > 0 { parts.append("\(Int(size.width))×\(Int(size.height))") }
        if let event = item.accessLog()?.events.last {
            let bps = event.indicatedBitrate > 0 ? event.indicatedBitrate : event.observedBitrate
            if bps > 0 { parts.append(String(format: "%.1f Mbps", bps / 1_000_000)) }
        }
        parts.append("HLS")
        return parts.joined(separator: "  ·  ")
    }

    fileprivate func pictureInPictureDidStart() {
        isPictureInPictureActive = true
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

    /// Back from PiP: keep the stream going, and if it doesn't get going again within a few
    /// seconds, open it afresh straight away rather than wait for the 15 second stall check.
    private func resumeAfterPictureInPicture() {
        guard current != nil, !failed else { return }
        if !isPaused {
            jumpToLiveIfBehind()
            avPlayer.play()
        }
        restoreCheck?.cancel()
        restoreCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.restoreCheck = nil
            guard self.current != nil, !self.isPaused, !self.failed, !self.retryPending else { return }
            let item = self.avPlayer.currentItem
            if item == nil || item?.status == .failed || self.avPlayer.timeControlStatus != .playing
                || !self.isAdvancing() {
                self.reconnectNow()
            }
        }
        lastCheckedTime = avPlayer.currentTime().seconds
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
        vodPosition = 0
        vodDuration = 0
        pendingSeek = current.flatMap { c in c.isVod ? resumePosition?(c) : nil }
        cancelRetry()
        failed = false
        retries = 0
        isPaused = false
        reload()
        updateNowPlaying()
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
        let asset = headers.isEmpty
            ? AVURLAsset(url: url)
            : AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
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
        guard item === avPlayer.currentItem else { return }
        switch value {
        case .failed: connectionDropped()
        case .readyToPlay:
            if !retryPending { status = "" }
            if let to = pendingSeek {
                pendingSeek = nil
                avPlayer.seek(to: CMTime(seconds: to, preferredTimescale: 600))
            }
        default: break
        }
    }

    private func timeControlChanged(_ value: AVPlayer.TimeControlStatus) {
        switch value {
        case .playing:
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
            if self.avPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate && !self.isPaused {
                self.connectionDropped()
            }
        }
    }

    private func itemEnded() {
        guard isVod else { connectionDropped(); return }
        if let item = avPlayer.currentItem, item.status == .failed || item.error != nil {
            connectionDropped()
            return
        }
        isPaused = true
        stallTask?.cancel()
        status = "Finished"
        if vodDuration > 0 { vodPosition = vodDuration }
        reportVodProgress()
        updateNowPlaying()
    }

    private func tick(_ seconds: Double) {
        guard isVod, seconds.isFinite, pendingSeek == nil else { return }
        vodPosition = seconds
        if let d = avPlayer.currentItem?.duration.seconds, d.isFinite, d > 0 { vodDuration = d }
        // Saved every 10 seconds of watching.
        if Int(seconds) % 10 == 0 { reportVodProgress() }
    }

    private func reportVodProgress() {
        guard let c = current, c.isVod, vodDuration > 0 else { return }
        onVodProgress?(c, vodPosition, vodDuration)
    }

    /// Movies and episodes: jump to a spot (the seek bar).
    func seek(to seconds: Double) {
        guard isVod else { return }
        vodPosition = seconds
        avPlayer.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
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
            failed = true
            status = "This channel isn't responding. Tap play to try again."
            updateNowPlaying()
        }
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
