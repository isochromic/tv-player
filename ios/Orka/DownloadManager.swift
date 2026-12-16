import Foundation
import Observation
import OrkaCore

/// Offline downloads from Jellyfin servers. Files download in a background URLSession (they keep going
/// when Kroma is closed), into Library/KromaDownloads/<playlistId>/ (not backed up to iCloud).
/// The list is `downloads.json` in that folder; watch updates made offline wait in `pending.json`.
/// Rules (qualities, addresses, file names, the offline queue) are in OrkaCore/Downloads.swift.
@MainActor
@Observable
final class DownloadManager {
    private(set) var records: [DownloadRecord] = []
    private(set) var pending: [PendingWatchUpdate] = []
    /// Settings > Downloads.
    var wifiOnly: Bool = UserDefaults.standard.object(forKey: "downloads_wifi_only") as? Bool ?? true {
        didSet { UserDefaults.standard.set(wifiOnly, forKey: "downloads_wifi_only") }
    }
    var deleteWatched: Bool = UserDefaults.standard.bool(forKey: "downloads_delete_watched") {
        didSet { UserDefaults.standard.set(deleteWatched, forKey: "downloads_delete_watched") }
    }

    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var lastProgress: [String: Date] = [:]
    @ObservationIgnored private var flushing = false

    nonisolated static let sessionId = "io.github.isochromic.tv.downloads"

    // MARK: Files

    nonisolated static var folder: URL {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        var dir = lib.appendingPathComponent("KromaDownloads", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        return dir
    }

    nonisolated static func safe(_ id: String) -> String {
        String(id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
    }

    /// Where a finished download is moved first (from the session's queue, before the main actor).
    nonisolated static func incomingURL(_ id: String) -> URL {
        folder.appendingPathComponent("incoming-\(safe(id))")
    }

    nonisolated static func resumeDataURL(_ id: String) -> URL {
        folder.appendingPathComponent("\(safe(id)).resume")
    }

    func fileURL(_ r: DownloadRecord) -> URL { Self.folder.appendingPathComponent(r.path) }

    private var listURL: URL { Self.folder.appendingPathComponent("downloads.json") }
    private var pendingURL: URL { Self.folder.appendingPathComponent("pending.json") }

    /// Reads the saved list (small JSON) and reconnects to downloads still running. Called a few seconds
    /// after launch, and by anything that needs downloads.
    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let dec = JSONDecoder()
        if let d = try? Data(contentsOf: listURL), let list = try? dec.decode([DownloadRecord].self, from: d) {
            records = list
        }
        if let d = try? Data(contentsOf: pendingURL), let list = try? dec.decode([PendingWatchUpdate].self, from: d) {
            pending = list
        }
        // A finished file whose record didn't get saved (Kroma was closed at that moment).
        for i in records.indices where records[i].state != .done {
            let incoming = Self.incomingURL(records[i].id)
            if FileManager.default.fileExists(atPath: incoming.path) { finishFile(records[i].id) }
        }
        if records.contains(where: { $0.state == .queued || $0.state == .downloading }) { reconnect() }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(records) { try? d.write(to: listURL, options: .atomic) }
    }

    private func savePending() {
        if let d = try? JSONEncoder().encode(pending) { try? d.write(to: pendingURL, options: .atomic) }
    }

    private func makeSession() -> URLSession {
        if let session { return session }
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionId)
        config.isDiscretionary = false
        // A whole season is handed to the system at once; it runs two at a time (the server converts each
        // smaller copy while sending, so don't ask it for twelve at once) and starts the rest as they finish,
        // even while Kroma is closed.
        config.httpMaximumConnectionsPerHost = 2
        #if os(iOS)
        config.sessionSendsLaunchEvents = true
        #endif
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let s = URLSession(configuration: config, delegate: DownloadSessionDelegate(owner: self), delegateQueue: queue)
        session = s
        return s
    }

    /// Picks up the session's tasks after a relaunch; downloads it lost restart (or resume).
    private func reconnect() {
        let s = makeSession()
        s.getAllTasks { [weak self] all in
            let running = all.compactMap { $0 as? URLSessionDownloadTask }
                .compactMap { t in t.taskDescription.map { ($0, t) } }
            Task { @MainActor in
                guard let self else { return }
                for (id, t) in running { self.tasks[id] = t }
                for r in self.records where (r.state == .queued || r.state == .downloading) && self.tasks[r.id] == nil {
                    self.begin(r.id)
                }
            }
        }
    }

    // MARK: Asking

    func record(playlistId: String, itemId: String) -> DownloadRecord? {
        loadIfNeeded()
        return records.first { $0.playlistId == playlistId && $0.itemId == itemId }
    }

    /// The downloaded file to play instead of streaming, when there is one.
    func localURL(playlistId: String, itemId: String) -> URL? {
        guard let r = record(playlistId: playlistId, itemId: itemId), r.state == .done else { return nil }
        let url = fileURL(r)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var active: [DownloadRecord] { records.filter { $0.state != .done }.sorted { $0.added < $1.added } }
    var finished: [DownloadRecord] { records.filter { $0.state == .done }.sorted { ($0.finished ?? $0.added) > ($1.finished ?? $1.added) } }

    var usedBytes: Int64 {
        records.reduce(0) { $0 + ($1.state == .done ? max($1.bytesWritten, $1.bytesExpected ?? 0) : $1.bytesWritten) }
    }

    var freeBytes: Int64? {
        let values = try? Self.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    // MARK: Doing

    func start(item: VodItem, episode: Episode?, quality: DownloadQuality, info: JellyfinMediaInfo?, playlist p: Playlist) {
        loadIfNeeded()
        let itemId = episode?.id ?? item.itemId
        if let old = record(playlistId: p.id, itemId: itemId) { delete(old.id) }
        let container = info?.container.map { JellyfinClient.containerTag + $0 } ?? episode?.ext ?? item.ext
        let duration = info?.duration ?? episode?.duration.map { Double($0) }
        let expected = SeasonDownload.bytes(quality, info: info, duration: episode?.duration)
        var r = DownloadRecord(playlistId: p.id, item: item, episode: episode, quality: quality, container: container,
                               bytesExpected: expected, duration: duration, wifiOnly: wifiOnly)
        r.state = .queued
        records.append(r)
        save()
        try? FileManager.default.createDirectory(at: Self.folder.appendingPathComponent(p.id, isDirectory: true),
                                                 withIntermediateDirectories: true)
        begin(r.id)
    }

    /// Download season: queues every episode given (skipping ones already here) at one quality.
    func startSeason(item: VodItem, episodes: [Episode], quality: DownloadQuality, infos: [String: JellyfinMediaInfo],
                     playlist p: Playlist) {
        loadIfNeeded()
        for e in episodes where record(playlistId: p.id, itemId: e.id) == nil {
            start(item: item, episode: e, quality: quality, info: infos[e.id], playlist: p)
        }
    }

    /// Starts (or resumes) the transfer for a record.
    private func begin(_ id: String) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        let r = records[i]
        guard let p = playlist?(r.playlistId) else {
            records[i].state = .failed
            records[i].error = "The server isn't in Settings anymore."
            save()
            return
        }
        let s = makeSession()
        let task: URLSessionDownloadTask
        let resumeURL = Self.resumeDataURL(id)
        if let data = try? Data(contentsOf: resumeURL) {
            try? FileManager.default.removeItem(at: resumeURL)
            task = s.downloadTask(withResumeData: data)
        } else {
            let container = r.quality == .original ? containerTag(of: r) : nil
            guard let url = DownloadRules.url(p, itemId: r.itemId, container: container, quality: r.quality,
                                              deviceId: JellyfinDevice.current.id) else { return }
            var req = URLRequest(url: url)
            req.allowsCellularAccess = !r.wifiOnly
            req.allowsExpensiveNetworkAccess = !r.wifiOnly
            records[i].bytesWritten = 0
            task = s.downloadTask(with: req)
        }
        task.taskDescription = id
        if let e = r.bytesExpected, e > 0 { task.countOfBytesClientExpectsToReceive = e }
        tasks[id] = task
        // "Waiting" until bytes arrive (the session may hold it behind other downloads).
        records[i].state = .queued
        records[i].error = nil
        save()
        task.resume()
    }

    /// The extension recorded in the file name is the container the download asked for.
    private func containerTag(of r: DownloadRecord) -> String? {
        let ext = (r.path as NSString).pathExtension
        return ext.isEmpty ? nil : JellyfinClient.containerTag + ext
    }

    func pause(_ id: String) {
        guard let t = tasks[id] else { return }
        tasks[id] = nil
        if let i = records.firstIndex(where: { $0.id == id }) { records[i].state = .paused }
        save()
        t.cancel(byProducingResumeData: { data in
            if let data { try? data.write(to: Self.resumeDataURL(id)) }
        })
    }

    func resume(_ id: String) {
        guard let i = records.firstIndex(where: { $0.id == id }), records[i].state != .done else { return }
        begin(id)
    }

    func delete(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        if let r = records.first(where: { $0.id == id }) { try? FileManager.default.removeItem(at: fileURL(r)) }
        try? FileManager.default.removeItem(at: Self.resumeDataURL(id))
        try? FileManager.default.removeItem(at: Self.incomingURL(id))
        records.removeAll { $0.id == id }
        save()
    }

    /// Settings > Downloads > Delete all, or a server removed from Settings.
    func deleteAll(playlistId: String? = nil) {
        loadIfNeeded()
        for r in records where playlistId == nil || r.playlistId == playlistId { delete(r.id) }
    }

    // MARK: Session events (on the main actor)

    fileprivate func progressed(_ id: String, written: Int64, expected: Int64) {
        let now = Date()
        if let last = lastProgress[id], now.timeIntervalSince(last) < 0.5 { return }
        lastProgress[id] = now
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        records[i].bytesWritten = written
        if expected > 0 { records[i].bytesExpected = expected }
        if records[i].state != .downloading { records[i].state = .downloading }
    }

    /// The file is in `incomingURL`: move it to its place and mark the record done.
    fileprivate func finishFile(_ id: String) {
        tasks[id] = nil
        let incoming = Self.incomingURL(id)
        guard let i = records.firstIndex(where: { $0.id == id }) else {
            try? FileManager.default.removeItem(at: incoming)
            return
        }
        let dest = fileURL(records[i])
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.moveItem(at: incoming, to: dest)
            let size = Int64((try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0)
            records[i].bytesWritten = size
            records[i].bytesExpected = size
            records[i].state = .done
            records[i].finished = Date()
            records[i].error = nil
        } catch {
            records[i].state = .failed
            records[i].error = "Couldn't save the file."
        }
        save()
    }

    fileprivate func failed(_ id: String, message: String) {
        tasks[id] = nil
        guard let i = records.firstIndex(where: { $0.id == id }), records[i].state != .paused else { return }
        records[i].state = .failed
        records[i].error = message
        save()
    }

    // MARK: Watch updates made offline

    /// Finds a playlist by id (set by AppModel).
    @ObservationIgnored var playlist: ((String) -> Playlist?)?

    func queue(_ u: PendingWatchUpdate) {
        loadIfNeeded()
        pending = PendingWatchUpdate.merge(pending, u)
        savePending()
    }

    func pendingCount(_ playlistId: String) -> Int { pending.filter { $0.playlistId == playlistId }.count }

    /// Sends what was watched offline. Stops at the first sign the server still can't be reached.
    func flush(_ p: Playlist, client: JellyfinClient) async {
        loadIfNeeded()
        guard p.isJellyfin, !flushing else { return }
        let mine = pending.filter { $0.playlistId == p.id }
        guard !mine.isEmpty else { return }
        flushing = true
        defer { flushing = false }
        for u in mine {
            do {
                try await client.sendWatchUpdate(p, u)
            } catch {
                if Self.isOffline(error) { break }
                // Gone from the server, or refused: nothing more to do with it.
            }
            pending.removeAll { $0.playlistId == u.playlistId && $0.itemId == u.itemId && $0.at <= u.at }
            savePending()
        }
    }

    nonisolated static func isOffline(_ error: Error) -> Bool {
        guard let u = error as? URLError else { return false }
        switch u.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .timedOut,
             .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed, .secureConnectionFailed:
            return true
        default:
            return false
        }
    }
}

/// The background session's delegate: runs on the session's own queue and hands events to the manager.
final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var owner: DownloadManager?

    init(owner: DownloadManager) { self.owner = owner }

    private func send(_ work: @escaping @MainActor (DownloadManager) -> Void) {
        guard let o = owner else { return }
        Task { @MainActor in work(o) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription else { return }
        send { $0.progressed(id, written: totalBytesWritten, expected: totalBytesExpectedToWrite) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let code = http.statusCode
            send { $0.failed(id, message: code == 401 ? "The server signed Kroma out. Sign in again in Settings."
                                                      : "The server refused the download (error \(code)).") }
            return
        }
        // The temporary file is deleted when this returns, so move it now.
        let incoming = DownloadManager.incomingURL(id)
        try? FileManager.default.removeItem(at: incoming)
        do {
            try FileManager.default.moveItem(at: location, to: incoming)
            send { $0.finishFile(id) }
        } catch {
            send { $0.failed(id, message: "Couldn't save the file.") }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = task.taskDescription else { return }
        let ns = error as NSError
        if let data = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            try? data.write(to: DownloadManager.resumeDataURL(id))
        }
        if (error as? URLError)?.code == .cancelled { return }
        let message = DownloadManager.isOffline(error)
            ? "Stopped: the connection dropped. Tap to try again."
            : "The download stopped. Tap to try again."
        send { $0.failed(id, message: message) }
    }
}
