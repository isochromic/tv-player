import Foundation
import Observation
import OrkaCore

/// Movies and Series state. Creating it does nothing: no disk, no network. The saved catalog is
/// opened only when Movies/Series or Settings > Library asks for it, and the full catalog sync
/// runs only when started from there, in a low-priority background task.
@MainActor
@Observable
final class VodModel {
    @ObservationIgnored private let client = XtreamClient()
    @ObservationIgnored private var store: VodStore?
    @ObservationIgnored private var storeFor: String?
    @ObservationIgnored private var tasks: [ContentKind: Task<Void, Never>] = [:]
    /// Holds the sync back while a stream starts.
    @ObservationIgnored let gate = VodPauseGate()

    private(set) var states: [ContentKind: SyncState] = [:]
    private(set) var progress: [ContentKind: VodSyncProgress] = [:]
    private(set) var summaries: [ContentKind: VodStore.Summary] = [:]

    static let kinds: [ContentKind] = [.movies, .series]

    func isSyncing(_ kind: ContentKind) -> Bool { states[kind] == .syncing }

    func hasFailed(_ kind: ContentKind) -> Bool {
        if case .failed = states[kind] { return true }
        return false
    }

    /// Opens the playlist's saved catalog (cheap) the first time something needs it.
    private func openStore(_ p: Playlist) -> VodStore? {
        if storeFor == p.id, let store { return store }
        store = try? VodStore(playlistId: p.id)
        storeFor = p.id
        return store
    }

    /// Reads how many titles are saved and when, for Settings > Library.
    func loadSummaries(for p: Playlist?) {
        guard let p, !p.isM3U, let store = openStore(p) else { summaries = [:]; return }
        let id = p.id
        Task.detached(priority: .utility) { [weak self] in
            var out: [ContentKind: VodStore.Summary] = [:]
            for k in [ContentKind.movies, .series] { out[k] = store.summary(k) }
            await self?.setSummaries(out, playlistId: id)
        }
    }

    private func setSummaries(_ s: [ContentKind: VodStore.Summary], playlistId: String) {
        guard storeFor == playlistId else { return }
        summaries = s
    }

    /// Downloads the full catalog in the background. Live TV and playback always come first.
    func sync(_ kind: ContentKind, playlist p: Playlist?) {
        guard let p, !p.isM3U, !isSyncing(kind), let store = openStore(p) else { return }
        states[kind] = .syncing
        progress[kind] = VodSyncProgress(kind: kind, step: .categories)
        let client = self.client
        let gate = self.gate
        let id = p.id
        tasks[kind] = Task.detached(priority: .utility) { [weak self] in
            do {
                let count = try await VodSync.run(client: client, playlist: p, kind: kind, store: store, gate: gate) { prog in
                    Task { @MainActor [weak self] in self?.update(prog, playlistId: id) }
                }
                await self?.finish(kind, playlistId: id, error: nil, count: count)
            } catch is CancellationError {
                await self?.finish(kind, playlistId: id, error: nil, count: nil)
            } catch {
                await self?.finish(kind, playlistId: id, error: error, count: nil)
            }
        }
    }

    func cancel(_ kind: ContentKind) {
        tasks[kind]?.cancel()
    }

    private func update(_ p: VodSyncProgress, playlistId: String) {
        guard storeFor == playlistId, states[p.kind] == .syncing else { return }
        progress[p.kind] = p
    }

    private func finish(_ kind: ContentKind, playlistId: String, error: Error?, count: Int?) {
        tasks[kind] = nil
        guard storeFor == playlistId else { return }
        progress[kind] = nil
        if let error {
            states[kind] = .failed(Self.friendly(error))
        } else {
            states[kind] = .idle
        }
        if let store {
            summaries[kind] = store.summary(kind)
        }
    }

    /// Call when playback starts: the sync waits a few seconds so the stream gets the bandwidth.
    func pauseForPlayback() {
        guard !tasks.isEmpty else { return }
        let gate = self.gate
        Task { await gate.pause(for: 12) }
    }

    /// The active playlist changed: stop any sync and forget the open catalog.
    func reset() {
        for t in tasks.values { t.cancel() }
        tasks.removeAll()
        states.removeAll()
        progress.removeAll()
        summaries.removeAll()
        store = nil
        storeFor = nil
    }

    func removePlaylist(_ id: String) {
        if storeFor == id { reset() }
        VodStore.remove(playlistId: id)
    }

    // MARK: Text

    /// One line for Settings > Library and the progress strip.
    func statusLine(_ kind: ContentKind) -> String {
        let noun = kind == .series ? "shows" : "movies"
        if let p = progress[kind] {
            if p.paused { return "Paused while your stream starts" }
            switch p.step {
            case .categories: return "Getting categories…"
            case .downloading:
                let mb = Double(p.bytes) / 1_048_576
                let size = mb < 10 ? String(format: "%.1f MB", mb) : "\(Int(mb)) MB"
                if let f = p.fraction { return "Downloading \(noun) list · \(size) (\(Int(f * 100))%)" }
                return "Downloading \(noun) list · \(size)"
            case .reading:
                let n = p.items.formatted()
                if let e = p.expectedItems { return "Reading titles · \(n) of about \(e.formatted())" }
                return "Reading titles · \(n) so far"
            case .saving: return "Saving for search…"
            case .done: return "Done"
            }
        }
        if case .failed(let message) = states[kind] { return message }
        if let s = summaries[kind], let at = s.syncedAt {
            return "\(s.count.formatted()) \(noun) · \(at.formatted(.relative(presentation: .named)))"
        }
        return "Not synced yet"
    }

    static func friendly(_ error: Error) -> String {
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet: return "You're offline."
            case .timedOut: return "The server took too long to respond."
            default: return "Couldn't reach the server."
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? "Something went wrong."
    }
}
