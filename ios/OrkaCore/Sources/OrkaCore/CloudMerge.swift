import Foundation

/// What follows the user between iPhone and Mac through iCloud, and how two devices' settings are
/// combined the first time they meet (the app's `CloudSync` does the moving; this is the rules).
///
/// After that first meeting the newest change wins, key by key.
public enum CloudMerge {
    /// UserDefaults keys that sync as they are.
    public static let keys: Set<String> = [
        "favorites", "recents", "favorite_teams", "featured_settings", "show_scores",
        "accent_name", "tab_layout", "vod_follow_groups",
        "autoplay_next", "auto_skip_intros", "auto_skip_credits", "audio_language",
    ]
    /// Per-playlist UserDefaults keys (`<prefix><playlistId>`) that sync.
    public static let playlistPrefixes = ["hidden_groups_", "featured_groups_", "hidden_vod_movies_",
                                          "hidden_vod_series_", "vod_resume_", "vod_shuffle_"]

    public static func isSynced(_ key: String) -> Bool {
        keys.contains(key) || playlistPrefixes.contains { key.hasPrefix($0) && key.count > $0.count }
    }

    /// Combines this device's value with iCloud's when both exist and this device has never synced
    /// the key. Lists are joined (this device's items first, no duplicates; Recently watched keeps 20),
    /// Continue watching keeps the newer resume point per title (and shuffle the newer mark per show), anything else takes iCloud's value.
    public static func merge(key: String, local: Any, remote: Any) -> Any {
        guard let l = local as? Data, let r = remote as? Data,
              let lj = try? JSONSerialization.jsonObject(with: l),
              let rj = try? JSONSerialization.jsonObject(with: r) else { return remote }
        let out: Any
        if let la = lj as? [Any], let ra = rj as? [Any] {
            out = joinLists(la, ra, limit: key == "recents" ? 20 : nil)
        } else if key.hasPrefix("vod_resume_") || key.hasPrefix("vod_shuffle_"), let ld = lj as? [String: Any], let rd = rj as? [String: Any] {
            out = newerEntries(ld, rd)
        } else {
            return remote
        }
        return (try? JSONSerialization.data(withJSONObject: out)) ?? remote
    }

    static func identity(_ item: Any) -> String {
        if let s = item as? String { return "s:" + s }
        if let d = item as? [String: Any] {
            if let id = d["id"] as? String { return "id:" + id }
            if let p = d["playlistId"] as? String, let s = d["streamId"] as? String { return "ch:\(p):\(s)" }
        }
        if let data = try? JSONSerialization.data(withJSONObject: [item], options: .sortedKeys),
           let s = String(data: data, encoding: .utf8) { return "j:" + s }
        return "x:\(item)"
    }

    static func joinLists(_ local: [Any], _ remote: [Any], limit: Int?) -> [Any] {
        var seen = Set<String>()
        var out: [Any] = []
        for item in local + remote where seen.insert(identity(item)).inserted { out.append(item) }
        if let limit, out.count > limit { out.removeLast(out.count - limit) }
        return out
    }

    static func newerEntries(_ local: [String: Any], _ remote: [String: Any]) -> [String: Any] {
        var out = remote
        for (k, l) in local {
            guard let r = remote[k] else { out[k] = l; continue }
            let lt = ((l as? [String: Any])?["updated"] as? NSNumber)?.doubleValue ?? 0
            let rt = ((r as? [String: Any])?["updated"] as? NSNumber)?.doubleValue ?? 0
            if lt > rt { out[k] = l }
        }
        return out
    }

    // MARK: Playlists

    /// Same source: the same M3U link, or the same Xtream server and username.
    public static func sameSource(_ a: Playlist, _ b: Playlist) -> Bool {
        func norm(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while t.hasSuffix("/") { t.removeLast() }
            return t
        }
        return a.isM3U == b.isM3U && a.isJellyfin == b.isJellyfin && norm(a.server) == norm(b.server)
            && a.username.trimmingCharacters(in: .whitespaces) == b.username.trimmingCharacters(in: .whitespaces)
    }

    /// Joins this device's playlists with iCloud's the first time they meet. iCloud's copy wins for a
    /// playlist both have; a playlist added on both devices separately (same login, different ids)
    /// keeps iCloud's id, and `renamed` maps this device's old id to it so favorites and settings can follow.
    public static func mergePlaylists(local: [Playlist], remote: [Playlist]) -> (list: [Playlist], renamed: [String: String]) {
        var list = remote
        var renamed: [String: String] = [:]
        for p in local {
            if remote.contains(where: { $0.id == p.id }) { continue }
            if let twin = remote.first(where: { sameSource($0, p) }) {
                renamed[p.id] = twin.id
                continue
            }
            list.append(p)
        }
        return (list, renamed)
    }

    /// Points saved channels (favorites, recents: JSON lists of channels) from one playlist id to another.
    public static func renamePlaylist(inChannels data: Data, from old: String, to new: String) -> Data {
        guard var list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return data }
        var changed = false
        for i in list.indices where list[i]["playlistId"] as? String == old {
            list[i]["playlistId"] = new
            changed = true
        }
        guard changed else { return data }
        // Two channels can now be the same one; keep the first.
        let joined = joinLists(list, [], limit: nil)
        return (try? JSONSerialization.data(withJSONObject: joined)) ?? data
    }
}
