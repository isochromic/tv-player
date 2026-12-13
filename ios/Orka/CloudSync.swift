import Foundation
import CryptoKit
import OrkaCore

/// Keeps the iPhone and Mac apps in step through the user's iCloud account (Settings > iCloud).
///
/// - Settings, favorites, teams, channel groups, hidden categories, Home settings and Continue
///   watching: the UserDefaults keys in `CloudMerge` are mirrored into iCloud's key-value store.
///   Each entry is `["v": value, "t": time]` (or `["t": time, "gone": true]` once removed), and the
///   newest change wins. Changes are noticed through UserDefaults' change notification, so the rest
///   of the app just saves as before.
/// - Playlists, which hold logins, travel in iCloud Keychain (`playlists_icloud`, end-to-end
///   encrypted); the key-value store only carries a fingerprint (`playlists`: time + SHA-256) so the
///   other device knows a new copy is on its way.
/// - The first time a device meets iCloud, lists are joined rather than replaced (`CloudMerge`).
///
/// Nothing here runs before the app is on screen: `start()` is called a moment after launch, and
/// everything it does reads the local copy iCloud keeps on the device (no network waits).
@MainActor
final class CloudSync {
    static let shared = CloudSync()

    static let enabledKey = "icloud_sync"
    private static let stampsKey = "icloud_stamps"
    private static let playlistsKey = "playlists"
    private static let keychainKey = "playlists_icloud"

    /// Called after values came in from iCloud and were saved locally.
    var onChange: (@MainActor () -> Void)?

    private let kvs = NSUbiquitousKeyValueStore.default
    private let defaults = UserDefaults.standard
    private let store = Store()
    /// Synced values as this device last saw them, to spot local changes.
    private var snapshot: [String: Any] = [:]
    /// Per key: the time of the change this device has (its own or one it took from iCloud).
    private var stamps: [String: Double] = [:]
    private var started = false
    /// False on a device that has never synced, until iCloud's copy has had a chance to arrive:
    /// sending this device's values before that could replace the other device's.
    private var ready = false
    private var applying = false
    private var pushTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    var enabled: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    private var isDemo: Bool { ProcessInfo.processInfo.arguments.contains("-orkaDemoM3U") }

    func start() {
        guard !started, enabled, !isDemo else { return }
        started = true
        stamps = (defaults.dictionary(forKey: Self.stampsKey) as? [String: Double]) ?? [:]
        snapshot = syncedLocal()
        observers.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) { _ in
            MainActor.assumeIsolated { CloudSync.shared.localChanged() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: kvs, queue: .main) { note in
            let reason = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            MainActor.assumeIsolated { CloudSync.shared.remoteChanged(reason: reason) }
        })
        kvs.synchronize()
        ready = !stamps.isEmpty || kvs.dictionaryRepresentation.keys.contains {
            CloudMerge.isSynced($0) || $0 == Self.playlistsKey
        }
        if !ready {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(30))
                guard self.started, !self.ready else { return }
                self.ready = true
                self.reconcile()
            }
        }
        reconcile()
    }

    func stop() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        pushTask?.cancel()
        retryTask?.cancel()
        started = false
    }

    func setEnabled(_ on: Bool) {
        defaults.set(on, forKey: Self.enabledKey)
        if on { start() } else { stop() }
    }

    /// Back in the foreground: ask iCloud for news and take anything that arrived meanwhile.
    func appBecameActive() {
        guard started else { return }
        kvs.synchronize()
        reconcile()
    }

    // MARK: Local changes → iCloud

    private func syncedLocal() -> [String: Any] {
        defaults.dictionaryRepresentation().filter { CloudMerge.isSynced($0.key) }
    }

    private func localChanged() {
        guard started, !applying else { return }
        pushTask?.cancel()
        pushTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
            self.pushLocalChanges()
        }
    }

    private func pushLocalChanges() {
        guard ready else { return } // reconcile() sends them once ready
        let now = syncedLocal()
        let t = Date().timeIntervalSince1970
        var changed = false
        for (k, v) in now where !same(v, snapshot[k]) {
            kvs.set(["v": v, "t": t], forKey: k)
            stamps[k] = t
            changed = true
        }
        for k in snapshot.keys where now[k] == nil {
            kvs.set(["t": t, "gone": true], forKey: k)
            stamps[k] = t
            changed = true
        }
        snapshot = now
        if changed { saveStamps() }
    }

    /// The app saved its playlists (added, edited, removed).
    func playlistsSaved(_ list: [Playlist]) {
        guard started, ready else { return }
        pushPlaylists(list)
        saveStamps()
    }

    private func pushPlaylists(_ list: [Playlist]) {
        let data = Self.encode(list)
        Keychain.set(data, key: Self.keychainKey, synced: true)
        let t = Date().timeIntervalSince1970
        kvs.set(["t": t, "sig": Self.sig(data)], forKey: Self.playlistsKey)
        stamps[Self.playlistsKey] = t
    }

    // MARK: iCloud → this device

    private func remoteChanged(reason: Int?) {
        guard started else { return }
        // A different iCloud account: start over as if meeting it for the first time.
        if reason == NSUbiquitousKeyValueStoreAccountChange { stamps = [:] }
        ready = true
        reconcile()
    }

    /// Takes iCloud's newer values, and sends this device's values iCloud doesn't have yet.
    private func reconcile() {
        var changed = reconcilePlaylists()
        let remote = kvs.dictionaryRepresentation
        applying = true
        for (k, raw) in remote where CloudMerge.isSynced(k) {
            guard let e = raw as? [String: Any] else { continue }
            let t = (e["t"] as? NSNumber)?.doubleValue ?? 0
            guard t > (stamps[k] ?? -1) else { continue }
            if apply(k, e, t) { changed = true }
        }
        applying = false
        guard ready else {
            if changed { saveStamps(); onChange?() }
            return
        }
        // What's here and not in iCloud (or changed here while sync was off) goes up.
        let t = Date().timeIntervalSince1970
        for (k, v) in syncedLocal() {
            let e = kvs.dictionary(forKey: k)
            if e == nil || !same(e?["v"], v) {
                kvs.set(["v": v, "t": t], forKey: k)
                stamps[k] = t
            }
        }
        snapshot = syncedLocal()
        saveStamps()
        if changed { onChange?() }
    }

    /// Saves one value from iCloud here. True when it changed something.
    private func apply(_ k: String, _ e: [String: Any], _ t: Double) -> Bool {
        let local = defaults.object(forKey: k)
        let firstMeeting = stamps[k] == nil
        if e["gone"] as? Bool == true {
            // Removed on the other device. On a first meeting this device's value stays (and goes up).
            if firstMeeting && local != nil { return false }
            stamps[k] = t
            guard local != nil else { return false }
            defaults.removeObject(forKey: k)
            return true
        }
        guard let v = e["v"] else { return false }
        var value = v
        if firstMeeting, let local, !same(local, v) {
            value = CloudMerge.merge(key: k, local: local, remote: v)
        }
        stamps[k] = t
        if !same(value, v) {
            // Joined with this device's: the result goes back up.
            let now = Date().timeIntervalSince1970
            kvs.set(["v": value, "t": now], forKey: k)
            stamps[k] = now
        }
        guard !same(local, value) else { return false }
        defaults.set(value, forKey: k)
        return true
    }

    /// Playlists: the key-value store says which copy is newest, iCloud Keychain carries it.
    /// The Keychain copy can arrive after the fingerprint; then this tries again shortly.
    private func reconcilePlaylists() -> Bool {
        let local = store.playlists()
        let localData = Self.encode(local)
        let e = kvs.dictionary(forKey: Self.playlistsKey)
        let t = (e?["t"] as? NSNumber)?.doubleValue ?? 0
        let remoteSig = e?["sig"] as? String
        let stamp = stamps[Self.playlistsKey]

        guard e != nil, t > (stamp ?? -1) else {
            // iCloud has nothing newer. Send ours if it has nothing, or an older copy.
            if ready, (e == nil && !local.isEmpty) || (e != nil && remoteSig != Self.sig(localData)) { pushPlaylists(local) }
            return false
        }
        if remoteSig == Self.sig(localData) {
            stamps[Self.playlistsKey] = t
            return false
        }
        guard let data = Keychain.get(key: Self.keychainKey, synced: true), Self.sig(data) == remoteSig,
              let remote = try? JSONDecoder().decode([Playlist].self, from: data) else {
            retrySoon()
            return false
        }
        var list = remote
        if stamp == nil, !local.isEmpty {
            let merged = CloudMerge.mergePlaylists(local: local, remote: remote)
            list = merged.list
            for (old, new) in merged.renamed { movePlaylistSettings(from: old, to: new) }
        }
        store.savePlaylists(list)
        stamps[Self.playlistsKey] = t
        if list != remote, ready { pushPlaylists(list) }
        return list != local
    }

    /// A playlist this device had is the same login as one from iCloud: its favorites, recents and
    /// settings move to iCloud's id.
    private func movePlaylistSettings(from old: String, to new: String) {
        for prefix in CloudMerge.playlistPrefixes {
            if let v = defaults.object(forKey: prefix + old) {
                if defaults.object(forKey: prefix + new) == nil { defaults.set(v, forKey: prefix + new) }
                defaults.removeObject(forKey: prefix + old)
            }
        }
        for key in ["favorites", "recents"] {
            if let data = defaults.data(forKey: key) {
                defaults.set(CloudMerge.renamePlaylist(inChannels: data, from: old, to: new), forKey: key)
            }
        }
        if store.activeID == old { store.activeID = new }
    }

    private func retrySoon() {
        guard retryTask == nil else { return }
        retryTask = Task { @MainActor in
            for _ in 0..<8 {
                try? await Task.sleep(for: .seconds(15))
                if Task.isCancelled { break }
                if self.reconcilePlaylists() {
                    self.saveStamps()
                    self.onChange?()
                }
                let e = self.kvs.dictionary(forKey: Self.playlistsKey)
                let t = (e?["t"] as? NSNumber)?.doubleValue ?? 0
                if t <= (self.stamps[Self.playlistsKey] ?? -1) { break }
            }
            self.retryTask = nil
        }
    }

    // MARK: Helpers

    private func saveStamps() {
        applying = true
        defaults.set(stamps, forKey: Self.stampsKey)
        applying = false
    }

    private func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return (a as AnyObject).isEqual(b)
        default: return false
        }
    }

    /// Sorted keys, so the same playlists always give the same fingerprint on every device.
    private static func encode(_ list: [Playlist]) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(list)) ?? Data()
    }

    private static func sig(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
