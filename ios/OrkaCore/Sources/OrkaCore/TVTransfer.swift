import Foundation
import CryptoKit

/// "Send to TV": sends saved playlists to Kroma on an Android TV / Google TV / Fire TV box over the
/// home network. The TV shows a QR code (`kroma://import?host=IP:PORT&code=CODE`) and the same
/// address and code as text. What's sent is encrypted with a key made from the code
/// (AES-GCM, key = SHA-256 of the code), so the code never travels over the network and only
/// someone who can see the TV screen can send anything in.
///
/// Same rules as Android's `data/PhoneImport.kt`: change both together.
public enum TVTransfer {
    public struct Target: Equatable, Hashable, Identifiable, Sendable {
        public var id: String { host + "/" + code }
        /// "192.168.0.216:47823"
        public var host: String
        /// Normalized: "ABCDEFGHJK"
        public var code: String

        public init(host: String, code: String) {
            self.host = host
            self.code = code
        }
    }

    /// One playlist as it travels to the TV.
    public struct Item: Codable, Equatable, Sendable {
        public var name: String
        /// "xtream", "m3u" or "jellyfin"
        public var kind: String
        /// Xtream server, the playlist link for M3U, or the Jellyfin server's address.
        public var server: String
        public var username: String
        public var password: String
        public var epgUrl: String?
        /// Favorite channels' stream ids, in order. Nil = not sent.
        public var favorites: [String]? = nil
        /// Channel groups hidden in Settings › Channel groups. Nil = not sent.
        public var hiddenGroups: [String]? = nil
        /// Groups the Home "Live TV" slides come from. Nil = not sent.
        public var featuredGroups: [String]? = nil
        /// Jellyfin only: this device's sign-in. The TV uses it once to approve a Quick Connect
        /// sign-in of its own (so it gets its own token) and doesn't keep it. Older TVs skip the item.
        public var jellyfinUserId: String? = nil
        public var jellyfinToken: String? = nil
        public var jellyfinServerId: String? = nil
    }

    public struct Payload: Codable, Equatable, Sendable {
        public var v: Int
        public var from: String
        public var playlists: [Item]
        /// Favorite team keys ("NFL:6"). Nil = not sent.
        public var teams: [String]? = nil
        public var showScores: Bool? = nil
        /// Accent color preset name ("Kroma teal"); both apps use the same names.
        public var accent: String? = nil
    }

    /// What else goes along with the playlists. Keys of the dictionaries are the phone's playlist ids.
    public struct Extras: Sendable {
        public var favorites: [String: [String]] = [:]
        public var hiddenGroups: [String: [String]] = [:]
        public var featuredGroups: [String: [String]] = [:]
        public var teams: [String]? = nil
        public var showScores: Bool? = nil
        public var accent: String? = nil

        public init() {}
    }

    /// What changed on the TV.
    public struct Result: Equatable, Sendable {
        public var added = 0
        public var updated = 0
        public var favorites = 0
        public var teams = 0
        public var groups = 0
        public var settings = false
        /// What the TV couldn't bring over, one sentence each ("Home server: Quick Connect is off…").
        public var problems: [String] = []

        public init(added: Int = 0, updated: Int = 0, favorites: Int = 0, teams: Int = 0, groups: Int = 0, settings: Bool = false,
                    problems: [String] = []) {
            self.added = added
            self.updated = updated
            self.favorites = favorites
            self.teams = teams
            self.groups = groups
            self.settings = settings
            self.problems = problems
        }

        /// "1 new playlist, 12 new favorites and 3 new teams" (empty when nothing changed).
        public var summary: String {
            func n(_ count: Int, _ one: String) -> String { "\(count) \(one)" + (count == 1 ? "" : "s") }
            var parts: [String] = []
            if added > 0 { parts.append(n(added, "new playlist")) }
            if updated > 0 { parts.append(n(updated, "updated playlist")) }
            if favorites > 0 { parts.append(n(favorites, "new favorite")) }
            if teams > 0 { parts.append(n(teams, "new team")) }
            if groups > 0 { parts.append("channel groups for " + n(groups, "playlist")) }
            if settings { parts.append("settings") }
            switch parts.count {
            case 0: return ""
            case 1: return parts[0]
            default: return parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
            }
        }
    }

    public enum TransferError: LocalizedError, Equatable {
        case wrongCode, tooManyTries, unreachable(String), badResponse

        public var errorDescription: String? {
            switch self {
            case .wrongCode: return "The TV didn't accept that code. Check it against the TV screen."
            case .tooManyTries: return "The TV stopped after too many wrong codes. Press Try again on the TV for a new code."
            case .unreachable(let why): return "Couldn't reach the TV (\(why)). Check that your phone and the TV are on the same Wi‑Fi and the Import from phone screen is still open."
            case .badResponse: return "The TV answered in a way Kroma didn't expect. Update Kroma on the TV and try again."
            }
        }
    }

    // MARK: Codes and links

    /// "abcde-fghjk " → "ABCDEFGHJK"
    public static func normalizeCode(_ code: String) -> String {
        code.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Accepts "192.168.0.216:47823", with or without "http://" and a trailing slash.
    /// Only IPv4/hostnames with a port: nothing else ends up in the URL.
    public static func normalizeHost(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["http://", "kroma://"] where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
        while s.hasSuffix("/") { s.removeLast() }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty,
              let port = Int(parts[1]), (1...65535).contains(port),
              parts[0].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }),
              parts[0].allSatisfy(\.isASCII)
        else { return nil }
        return "\(parts[0]):\(port)"
    }

    /// Reads the TV's QR code: `kroma://import?host=192.168.0.216:47823&code=ABCDEFGHJK`.
    public static func target(link: String) -> Target? {
        guard let comps = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              comps.scheme?.lowercased() == "kroma", comps.host?.lowercased() == "import" else { return nil }
        let items = comps.queryItems ?? []
        guard let host = items.first(where: { $0.name == "host" })?.value,
              let code = items.first(where: { $0.name == "code" })?.value else { return nil }
        return target(address: host, code: code)
    }

    /// The address and code typed in by hand (Mac, or a phone without a camera).
    public static func target(address: String, code: String) -> Target? {
        let c = normalizeCode(code)
        guard let h = normalizeHost(address), c.count >= 6 else { return nil }
        return Target(host: h, code: c)
    }

    // MARK: Encryption

    static func key(_ code: String) -> SymmetricKey {
        SymmetricKey(data: SHA256.hash(data: Data(normalizeCode(code).utf8)))
    }

    /// 12-byte nonce + encrypted text + 16-byte tag (what Android's Cipher "AES/GCM/NoPadding" reads).
    public static func seal(_ data: Data, code: String) throws -> Data {
        let box = try AES.GCM.seal(data, using: key(code))
        guard let combined = box.combined else { throw TransferError.badResponse }
        return combined
    }

    public static func open(_ data: Data, code: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key(code))
    }

    // MARK: Sending

    public static func payload(_ playlists: [Playlist], from device: String, extras: Extras = Extras()) -> Payload {
        Payload(v: 2, from: device, playlists: playlists.map { p in
            var item: Item
            if let login = p.jellyfin {
                item = Item(name: p.name, kind: "jellyfin", server: p.server, username: p.username, password: "", epgUrl: nil)
                item.jellyfinUserId = login.userId
                item.jellyfinToken = login.token
                item.jellyfinServerId = login.serverId
                return item
            } else if let link = p.m3uURL {
                item = Item(name: p.name, kind: "m3u", server: link, username: "", password: "", epgUrl: p.epgURL)
            } else {
                item = Item(name: p.name, kind: "xtream", server: p.server, username: p.username, password: p.password, epgUrl: nil)
            }
            item.favorites = extras.favorites[p.id]
            item.hiddenGroups = extras.hiddenGroups[p.id]
            item.featuredGroups = extras.featuredGroups[p.id]
            return item
        }, teams: extras.teams, showScores: extras.showScores, accent: extras.accent)
    }

    public static func send(_ playlists: [Playlist], to target: Target, from device: String, extras: Extras = Extras(),
                            session: URLSession = .shared) async throws -> Result {
        guard let url = URL(string: "http://\(target.host)/import") else { throw TransferError.unreachable("bad address") }
        let body = try seal(try JSONEncoder().encode(payload(playlists, from: device, extras: extras)), code: target.code)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let e as URLError {
            throw TransferError.unreachable(e.code == .timedOut ? "no answer" : e.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw TransferError.badResponse }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        switch http.statusCode {
        case 200:
            return Result(added: json["added"] as? Int ?? 0, updated: json["updated"] as? Int ?? 0,
                          favorites: json["favorites"] as? Int ?? 0, teams: json["teams"] as? Int ?? 0,
                          groups: json["groups"] as? Int ?? 0, settings: json["settings"] as? Bool ?? false,
                          problems: json["problems"] as? [String] ?? [])
        case 403:
            throw (json["error"] as? String) == "too_many_tries" ? TransferError.tooManyTries : TransferError.wrongCode
        default:
            throw TransferError.badResponse
        }
    }
}
