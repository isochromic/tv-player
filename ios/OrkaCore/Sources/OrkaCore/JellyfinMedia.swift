import Foundation

// Jellyfin libraries that aren't Movies or Shows (home videos, music videos, mixed folders...).
// Movies and Shows ask the server for every movie / every show, whatever library it sits in, so those
// libraries need nothing here. The others get their own entry (iPhone: Home ⌄ menu, "More from <server>";
// Mac and TV: the side menu) and a page of their own: Continue watching, folders, videos.
// Port: app/.../data/JellyfinMedia.kt (same rules; change both).

/// One of a server's other libraries.
public struct JellyfinMediaLibrary: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Jellyfin's CollectionType ("homevideos", "musicvideos", "music", "photos"...); nil = mixed content.
    public var collectionType: String?
    public var image: String?

    public init(id: String, name: String, collectionType: String?, image: String? = nil) {
        self.id = id
        self.name = name
        self.collectionType = collectionType
        self.image = image
    }

    /// Music and photo libraries are listed, but Kroma has no music player or photo viewer yet.
    public var playsHere: Bool {
        switch collectionType {
        case "music", "photos": return false
        default: return true
        }
    }

    /// What the page says when there's nothing Kroma can show.
    public var unsupportedText: String? {
        switch collectionType {
        case "music": return "Kroma can't play music yet. Videos in this library show here."
        case "photos": return "Kroma can't show photos yet. Videos in this library show here."
        default: return nil
        }
    }
}

/// A folder inside a library.
public struct JellyfinFolder: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var image: String?
    /// How many things are in it (when the server says).
    public var childCount: Int?

    public init(id: String, name: String, image: String? = nil, childCount: Int? = nil) {
        self.id = id
        self.name = name
        self.image = image
        self.childCount = childCount
    }
}

/// One page of a folder (or of "All videos"): folders first, then playable titles.
public struct JellyfinFolderPage: Sendable {
    public var folders: [JellyfinFolder]
    public var videos: [JellyfinEntry]
    /// Everything the server has in the folder (folders, videos and things Kroma skips), for paging.
    public var total: Int
    /// How many items the server sent on this page (including skipped ones), for the next start index.
    public var received: Int

    public init(folders: [JellyfinFolder] = [], videos: [JellyfinEntry] = [], total: Int = 0, received: Int = 0) {
        self.folders = folders
        self.videos = videos
        self.total = total
        self.received = received
    }
}

public enum JellyfinFolderSort: String, Codable, CaseIterable, Sendable {
    case name, newest

    public var title: String { self == .name ? "A–Z" : "Newest first" }

    var parameters: [String: String] {
        switch self {
        case .name: return ["SortBy": "SortName", "SortOrder": "Ascending"]
        case .newest: return ["SortBy": "DateCreated,SortName", "SortOrder": "Descending"]
        }
    }
}

extension JellyfinClient {
    /// Library types that are NOT listed: Movies and Shows have their own screens; the rest aren't libraries of videos.
    static let skippedLibraryTypes: Set<String> = ["movies", "tvshows", "livetv", "playlists", "boxsets", "books", "trailers"]

    /// Item types that play (or, for a show, open its page). Everything else that isn't a folder is skipped.
    static let titleTypes: Set<String> = ["Movie", "Video", "MusicVideo", "Series", "Episode"]

    /// The videos a library page lists under "All videos" (recursive).
    static let videoItemTypes = "Movie,Video,MusicVideo"

    /// The signed-in user's libraries other than Movies and Shows, in the server's order.
    public func otherLibraries(_ p: Playlist) async throws -> [JellyfinMediaLibrary] {
        let uid = p.jellyfin?.userId ?? ""
        let data = try await get(p, ["/UserViews", "/Users/\(uid)/Views"], query: ["userId": uid])
        return Self.parseOtherLibraries(data, server: p.server)
    }

    /// Movies and Shows libraries are listed too when the server has two or more of that type (Alex's "Random"
    /// next to "Movies"): the tabs mix them, so each one also gets its own page. A lone one is left out.
    static let splitWhenSeveral: Set<String> = ["movies", "tvshows"]

    static func parseOtherLibraries(_ data: Data, server: String) -> [JellyfinMediaLibrary] {
        let list = parseList(data)
        var counts: [String: Int] = [:]
        for o in list { if let t = o.str("CollectionType")?.lowercased() { counts[t, default: 0] += 1 } }
        return list.compactMap { o in
            guard let id = o.str("Id"), let name = o.str("Name") else { return nil }
            let type = o.str("CollectionType")?.lowercased()
            if let type, skippedLibraryTypes.contains(type),
               !(splitWhenSeveral.contains(type) && (counts[type] ?? 0) > 1) { return nil }
            let image = primaryTag(o).map { imageURL(server, itemId: id, kind: .primary, tag: $0, maxWidth: 600) }
            return JellyfinMediaLibrary(id: id, name: name, collectionType: type == "folders" ? nil : type, image: image)
        }
    }

    /// What's directly inside a library or folder.
    public func folderPage(_ p: Playlist, parentId: String, sort: JellyfinFolderSort,
                           start: Int = 0, limit: Int = 200) async throws -> JellyfinFolderPage {
        var q = itemsQuery(p, [
            "ParentId": parentId, "Recursive": "false",
            "StartIndex": String(start), "Limit": String(limit),
            "EnableTotalRecordCount": "true", "EnableUserData": "true",
            "Fields": Self.listFields + ",ChildCount",
        ])
        q.merge(sort.parameters) { $1 }
        let uid = p.jellyfin?.userId ?? ""
        let data = try await get(p, ["/Items", "/Users/\(uid)/Items"], query: q)
        return Self.parseFolderPage(data, server: p.server)
    }

    /// Every video anywhere in a library (or folder).
    public func libraryVideos(_ p: Playlist, parentId: String, sort: JellyfinFolderSort,
                              start: Int = 0, limit: Int = 120) async throws -> JellyfinFolderPage {
        var q = itemsQuery(p, [
            "ParentId": parentId, "IncludeItemTypes": Self.videoItemTypes,
            "StartIndex": String(start), "Limit": String(limit),
            "EnableTotalRecordCount": "true", "EnableUserData": "true",
        ])
        q.merge(sort.parameters) { $1 }
        let uid = p.jellyfin?.userId ?? ""
        let data = try await get(p, ["/Items", "/Users/\(uid)/Items"], query: q)
        return Self.parseFolderPage(data, server: p.server)
    }

    /// Started, not finished, in this library: latest first.
    public func resumeEntries(_ p: Playlist, parentId: String, limit: Int = 20) async throws -> [JellyfinEntry] {
        try await items(p, [
            "ParentId": parentId, "IncludeItemTypes": Self.videoItemTypes + ",Episode", "Filters": "IsResumable",
            "SortBy": "DatePlayed", "SortOrder": "Descending", "Limit": String(limit),
        ])
    }

    static func parseFolderPage(_ data: Data, server: String) -> JellyfinFolderPage {
        let list = parseList(data)
        var page = JellyfinFolderPage(received: list.count)
        for o in list {
            let type = o.str("Type") ?? ""
            if titleTypes.contains(type) {
                if let e = entry(o, server: server) { page.videos.append(e) }
            } else if (o["IsFolder"] as? Bool) == true, let id = o.str("Id") {
                let image = primaryTag(o).map { imageURL(server, itemId: id, kind: .primary, tag: $0, maxWidth: 600) }
                page.folders.append(JellyfinFolder(id: id, name: o.str("Name") ?? "Folder", image: image,
                                                   childCount: (o["ChildCount"] as? NSNumber)?.intValue))
            }
        }
        page.total = parseTotal(data) ?? list.count
        return page
    }
}
