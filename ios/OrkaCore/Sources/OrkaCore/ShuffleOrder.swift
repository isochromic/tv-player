import Foundation

// Shuffle that can be picked up again, on this device or another one. Android has the same rules in
// data/ShuffleOrder.kt; both must sort the same way, or a show would change order between devices.
//
// The order isn't saved as a list: each show keeps a short seed, and the episodes are sorted by a hash of
// seed + episode id. The same seed gives the same order everywhere, and an episode added to the server later
// just takes a place in it. Where you are in the order is simply the episode you're on.

/// Whether a show is being shuffled, and in which order.
public struct ShuffleMark: Codable, Equatable, Sendable {
    public var seed: String
    /// False once an episode was picked by hand (the show plays in its normal order again).
    public var on: Bool
    /// The newest mark wins between devices.
    public var updated: Date

    public init(seed: String, on: Bool, updated: Date = Date()) {
        self.seed = seed
        self.on = on
        self.updated = updated
    }

    public static func fresh(at now: Date = Date()) -> ShuffleMark {
        ShuffleMark(seed: String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)),
                    on: true, updated: now)
    }

    /// As kept on a Jellyfin server: "1|<seed>|<milliseconds since 1970>".
    public var encoded: String { "\(on ? 1 : 0)|\(seed)|\(ms)" }

    /// Whole milliseconds, so a mark compares the same after a trip through JSON or a server.
    private var ms: Int64 { Int64((updated.timeIntervalSince1970 * 1000).rounded()) }

    public static func == (a: ShuffleMark, b: ShuffleMark) -> Bool { a.encoded == b.encoded }

    public func isNewer(than other: ShuffleMark) -> Bool { ms > other.ms }

    public init?(encoded: String) {
        let parts = encoded.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "1" || parts[0] == "0", let ms = Int64(parts[2]) else { return nil }
        self.init(seed: String(parts[1]), on: parts[0] == "1", updated: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    /// Of this device's mark and another's: the newer one.
    public static func newer(_ a: ShuffleMark?, _ b: ShuffleMark?) -> ShuffleMark? {
        guard let a else { return b }
        guard let b else { return a }
        return b.isNewer(than: a) ? b : a
    }
}

public enum ShuffleOrder {
    /// FNV-1a over "<seed>:<id>", then mixed so ids that differ by one character land far apart.
    static func rank(_ id: String, seed: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "\(seed):\(id)".utf8 {
            h ^= UInt64(byte)
            h = h &* 0x0000_0100_0000_01b3
        }
        h ^= h >> 33
        h = h &* 0xff51_afd7_ed55_8ccd
        h ^= h >> 33
        h = h &* 0xc4ce_b9fe_1a85_ec53
        h ^= h >> 33
        return h
    }

    /// The episodes in this seed's order (repeated ids dropped).
    public static func sorted(_ episodes: [Episode], seed: String) -> [Episode] {
        var seen = Set<String>()
        return episodes.filter { seen.insert($0.id).inserted }
            .map { (rank($0.id, seed: seed), $0) }
            .sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.id < $1.1.id }
            .map { $0.1 }
    }
}
