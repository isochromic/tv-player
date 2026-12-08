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
        /// "xtream" or "m3u"
        public var kind: String
        /// Xtream server, or the playlist link for M3U.
        public var server: String
        public var username: String
        public var password: String
        public var epgUrl: String?
    }

    public struct Payload: Codable, Equatable, Sendable {
        public var v: Int
        public var from: String
        public var playlists: [Item]
    }

    public struct Result: Equatable, Sendable {
        public var added: Int
        public var updated: Int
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

    public static func payload(_ playlists: [Playlist], from device: String) -> Payload {
        Payload(v: 1, from: device, playlists: playlists.map { p in
            if let link = p.m3uURL {
                return Item(name: p.name, kind: "m3u", server: link, username: "", password: "", epgUrl: p.epgURL)
            }
            return Item(name: p.name, kind: "xtream", server: p.server, username: p.username, password: p.password, epgUrl: nil)
        })
    }

    public static func send(_ playlists: [Playlist], to target: Target, from device: String,
                            session: URLSession = .shared) async throws -> Result {
        guard let url = URL(string: "http://\(target.host)/import") else { throw TransferError.unreachable("bad address") }
        let body = try seal(try JSONEncoder().encode(payload(playlists, from: device)), code: target.code)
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
            return Result(added: json["added"] as? Int ?? 0, updated: json["updated"] as? Int ?? 0)
        case 403:
            throw (json["error"] as? String) == "too_many_tries" ? TransferError.tooManyTries : TransferError.wrongCode
        default:
            throw TransferError.badResponse
        }
    }
}
