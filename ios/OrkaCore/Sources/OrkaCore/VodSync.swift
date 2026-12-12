import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Xtream calls for Movies and Series

extension XtreamClient {

    static func categoriesAction(_ kind: ContentKind) -> String {
        kind == .series ? "get_series_categories" : "get_vod_categories"
    }

    static func listAction(_ kind: ContentKind) -> String {
        kind == .series ? "get_series" : "get_vod_streams"
    }

    /// The small category list (usually under a second).
    public func vodCategories(_ p: Playlist, kind: ContentKind) async throws -> [ChannelCategory] {
        try Self.parseCategories(try await get(try apiURL(p, action: Self.categoriesAction(kind))))
    }

    /// One category's titles: a shelf, loaded when it scrolls into view.
    public func vodItems(_ p: Playlist, kind: ContentKind, categoryId: String) async throws -> [VodItem] {
        let url = try apiURL(p, action: Self.listAction(kind), extra: [URLQueryItem(name: "category_id", value: categoryId)])
        return VodParser.parseItems(try await get(url), kind: kind)
    }

    public func movieInfo(_ p: Playlist, item: VodItem) async throws -> MovieInfo {
        let url = try apiURL(p, action: "get_vod_info", extra: [URLQueryItem(name: "vod_id", value: item.itemId)])
        guard let info = VodParser.parseMovieInfo(try await get(url), fallback: item) else { throw OrkaError.emptyResponse }
        return info
    }

    public func seriesInfo(_ p: Playlist, item: VodItem) async throws -> SeriesInfo {
        let url = try apiURL(p, action: "get_series_info", extra: [URLQueryItem(name: "series_id", value: item.itemId)])
        guard let info = VodParser.parseSeriesInfo(try await get(url), seriesId: item.itemId, fallback: item) else {
            throw OrkaError.emptyResponse
        }
        return info
    }

    /// `/movie/{user}/{pass}/{id}.{ext}`
    public static func movieURL(_ p: Playlist, streamId: String, ext: String?) -> URL? {
        vodURL(p, folder: "movie", id: streamId, ext: ext)
    }

    /// `/series/{user}/{pass}/{episode id}.{ext}`
    public static func episodeURL(_ p: Playlist, _ e: Episode) -> URL? {
        vodURL(p, folder: "series", id: e.id, ext: e.ext)
    }

    private static func vodURL(_ p: Playlist, folder: String, id: String, ext: String?) -> URL? {
        var segment = CharacterSet.urlPathAllowed
        segment.remove("/")
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: segment) ?? s }
        let e = (ext?.isEmpty == false ? ext! : "mp4")
        return URL(string: "\(p.server)/\(folder)/\(enc(p.username))/\(enc(p.password))/\(enc(id)).\(enc(e))")
    }

    /// Downloads the full list to a file, reporting bytes as they arrive (never held in memory).
    func downloadList(_ p: Playlist, kind: ContentKind, to file: URL,
                      progress: (_ bytes: Int64, _ total: Int64?) -> Void) async throws {
        var req = URLRequest(url: try apiURL(p, action: Self.listAction(kind)))
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 60
        let (bytes, resp) = try await session.bytes(for: req)
        let http = resp as? HTTPURLResponse
        if let http, !(200..<300).contains(http.statusCode) { throw OrkaError.http(http.statusCode) }
        // A compressed download's length isn't the length we count, so no percentage then.
        let compressed = http?.value(forHTTPHeaderField: "Content-Encoding").map { !$0.isEmpty && $0 != "identity" } ?? false
        let total: Int64? = (!compressed && resp.expectedContentLength > 0) ? resp.expectedContentLength : nil

        FileManager.default.createFile(atPath: file.path, contents: nil)
        let out = try FileHandle(forWritingTo: file)
        defer { try? out.close() }
        let chunk = 256 * 1024
        var buf: [UInt8] = []
        buf.reserveCapacity(chunk)
        var count: Int64 = 0
        progress(0, total)
        for try await b in bytes {
            buf.append(b)
            if buf.count >= chunk {
                out.write(Data(buf))
                count += Int64(buf.count)
                buf.removeAll(keepingCapacity: true)
                progress(count, total)
                try Task.checkCancellation()
            }
        }
        if !buf.isEmpty {
            out.write(Data(buf))
            count += Int64(buf.count)
        }
        progress(count, total)
    }
}

// MARK: - Background catalog sync

/// What the progress strip and panel show.
public struct VodSyncProgress: Sendable, Equatable {
    public enum Step: Int, Sendable, CaseIterable {
        case categories, downloading, reading, saving, done
    }

    public var kind: ContentKind
    public var step: Step
    public var categories: Int = 0
    public var bytes: Int64 = 0
    public var totalBytes: Int64?
    public var items: Int = 0
    /// The count from the last sync, if there was one (providers don't say the total in advance).
    public var expectedItems: Int?
    /// True while it waits for a stream to start, or for the remote to go quiet.
    public var paused = false

    public init(kind: ContentKind, step: Step) {
        self.kind = kind
        self.step = step
    }

    /// 0...1 for the bar, when it can be known.
    public var fraction: Double? {
        switch step {
        case .categories: return nil
        case .downloading:
            guard let t = totalBytes, t > 0 else { return nil }
            return min(1, Double(bytes) / Double(t))
        case .reading:
            guard let e = expectedItems, e > 0 else { return nil }
            return min(1, Double(items) / Double(e))
        case .saving, .done: return 1
        }
    }
}

/// Lets the app hold the background sync back: while a stream starts, or while the user is
/// pressing the remote or scrolling. Each call extends the pause; it then resumes by itself.
public actor VodPauseGate {
    private var until = Date.distantPast

    public init() {}

    public func pause(for seconds: Double) {
        let t = Date().addingTimeInterval(seconds)
        if t > until { until = t }
    }

    public func resume() { until = .distantPast }

    public var isPaused: Bool { Date() < until }

    func waitWhilePaused() async throws {
        while Date() < until {
            try await Task.sleep(nanoseconds: 250_000_000)
        }
    }
}

public enum VodSyncError: LocalizedError {
    case notAList

    public var errorDescription: String? {
        switch self {
        case .notAList: return "The provider didn't send a list of titles."
        }
    }
}

public enum VodSync {
    /// Titles decoded and saved per batch; small enough to keep each pause short.
    static let batchSize = 500

    /// Downloads the whole Movies (or Series) catalog and saves it, in the background.
    ///
    /// Run it in a low-priority task. Cancelling the task stops it and keeps the saved catalog
    /// as it was. Returns how many titles were saved.
    @discardableResult
    public static func run(client: XtreamClient, playlist p: Playlist, kind: ContentKind, store: VodStore,
                           gate: VodPauseGate? = nil,
                           progress: @escaping @Sendable (VodSyncProgress) -> Void) async throws -> Int {
        var prog = VodSyncProgress(kind: kind, step: .categories)
        if let last = store.summary(kind)?.count, last > 0 { prog.expectedItems = last }
        var lastReport = Date.distantPast
        func report(force: Bool = false) {
            let now = Date()
            // At most twice a second, so the strip never makes screens redraw constantly.
            if force || now.timeIntervalSince(lastReport) >= 0.5 {
                lastReport = now
                progress(prog)
            }
        }
        func breathe() async throws {
            try Task.checkCancellation()
            if let gate, await gate.isPaused {
                prog.paused = true
                report(force: true)
                try await gate.waitWhilePaused()
                prog.paused = false
                report(force: true)
            }
            await Task.yield()
        }

        report(force: true)
        let cats = try await client.vodCategories(p, kind: kind)
        try store.saveCategories(kind, cats)
        prog.categories = cats.count
        try await breathe()

        prog.step = .downloading
        report(force: true)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("kroma_\(kind.rawValue)_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try await client.downloadList(p, kind: kind, to: file) { bytes, total in
            prog.bytes = bytes
            prog.totalBytes = total
            report()
        }
        try await breathe()

        prog.step = .reading
        report(force: true)
        let replacement = try store.beginReplacement(kind)
        do {
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            var streamer = JSONArrayStreamer()
            var batch: [Data] = []
            var ready: [[Data]] = []
            while true {
                let chunk = try input.read(upToCount: 256 * 1024) ?? Data()
                if chunk.isEmpty { break }
                streamer.feed(chunk) { element in
                    batch.append(element)
                    if batch.count >= batchSize {
                        ready.append(batch)
                        batch = []
                    }
                }
                if streamer.notAnArray { throw VodSyncError.notAList }
                for b in ready {
                    try replacement.add(VodParser.parseItems(JSONArrayStreamer.array(of: b), kind: kind))
                    prog.items = replacement.count
                    report()
                    try await breathe()
                }
                ready.removeAll()
                if streamer.finished { break }
            }
            if !batch.isEmpty {
                try replacement.add(VodParser.parseItems(JSONArrayStreamer.array(of: batch), kind: kind))
                prog.items = replacement.count
            }
            if !streamer.finished && replacement.count == 0 { throw VodSyncError.notAList }

            prog.step = .saving
            report(force: true)
            try replacement.commit()
        } catch {
            replacement.cancel()
            throw error
        }
        prog.step = .done
        prog.expectedItems = prog.items
        report(force: true)
        return prog.items
    }
}
