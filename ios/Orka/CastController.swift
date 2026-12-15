#if os(iOS) && canImport(GoogleCast)
import GoogleCast
import SwiftUI
import UIKit
import OrkaCore

/// Chromecast (iPhone only; Google's Cast kit has no Mac version). Nothing starts at launch: the Cast kit is set
/// up the first time a player shows its Cast button, and it only looks for Chromecasts after that button is
/// tapped (so the local network question doesn't pop up on its own). While a session runs, whatever plays is
/// sent to the Chromecast (Google's default media receiver) and the phone's own player pauses.
@MainActor
final class CastController: NSObject, GCKSessionManagerListener {
    static let shared = CastController()

    private var ready = false
    /// What to cast for a channel (address, MIME type, live or not). Set by AppModel.
    var mediaProvider: ((Channel) -> CastMedia?)?
    weak var player: PlayerModel?
    private(set) var castingTo: String?

    func setUpIfNeeded() {
        guard !ready else { return }
        ready = true
        let criteria = GCKDiscoveryCriteria(applicationID: kGCKDefaultMediaReceiverApplicationID)
        let options = GCKCastOptions(discoveryCriteria: criteria)
        options.startDiscoveryAfterFirstTapOnCastButton = true
        options.physicalVolumeButtonsWillControlDeviceVolume = true
        GCKCastContext.setSharedInstanceWith(options)
        GCKCastContext.sharedInstance().sessionManager.add(self)
    }

    var isCasting: Bool { ready && GCKCastContext.sharedInstance().sessionManager.hasConnectedSession() }

    /// Sends the player's current channel or title to the Chromecast (on connect, and when it changes).
    func castCurrent() {
        guard isCasting, let player, let channel = player.current,
              let session = GCKCastContext.sharedInstance().sessionManager.currentSession,
              let client = session.remoteMediaClient,
              let media = mediaProvider?(channel) else { return }
        let meta = GCKMediaMetadata(metadataType: channel.isVod ? .movie : .generic)
        meta.setString(channel.name, forKey: kGCKMetadataKeyTitle)
        if let logo = channel.logo, let url = URL(string: logo) {
            meta.addImage(GCKImage(url: url, width: 480, height: 720))
        }
        let info = GCKMediaInformationBuilder(contentURL: media.url)
        info.contentType = media.contentType
        info.streamType = media.live ? .live : .buffered
        info.metadata = meta
        let request = GCKMediaLoadRequestDataBuilder()
        request.mediaInformation = info.build()
        request.autoplay = true
        if !media.live, player.vodPosition > 5 { request.startTime = player.vodPosition }
        client.loadMedia(with: request.build())
        player.setPaused(true)
    }

    // MARK: GCKSessionManagerListener

    nonisolated func sessionManager(_ sessionManager: GCKSessionManager, didStart session: GCKSession) {
        let name = session.device.friendlyName
        Task { @MainActor in
            self.castingTo = name ?? "Chromecast"
            self.castCurrent()
        }
    }

    nonisolated func sessionManager(_ sessionManager: GCKSessionManager, didResumeSession session: GCKSession) {
        let name = session.device.friendlyName
        Task { @MainActor in self.castingTo = name ?? "Chromecast" }
    }

    nonisolated func sessionManager(_ sessionManager: GCKSessionManager, willEnd session: GCKSession) {
        let position = session.remoteMediaClient?.approximateStreamPosition() ?? 0
        Task { @MainActor in
            // Back on the phone: a movie picks up where the TV left it (paused).
            if let player = self.player, player.isVod, position > 5 { player.seek(to: position) }
        }
    }

    nonisolated func sessionManager(_ sessionManager: GCKSessionManager, didEnd session: GCKSession, withError error: Error?) {
        Task { @MainActor in self.castingTo = nil }
    }
}

/// What a Chromecast is asked to play.
struct CastMedia {
    var url: URL
    var contentType: String
    var live: Bool
}

/// Google's Cast button (picks a Chromecast or Google TV).
struct CastButton: UIViewRepresentable {
    func makeUIView(context: Context) -> GCKUICastButton {
        CastController.shared.setUpIfNeeded()
        let b = GCKUICastButton(frame: CGRect(x: 0, y: 0, width: 24, height: 24))
        b.tintColor = .white
        return b
    }

    func updateUIView(_ uiView: GCKUICastButton, context: Context) {}
}
#endif
