package io.github.isochromic.tv.data

import org.json.JSONObject

// Jellyfin libraries that aren't Movies or Shows (home videos, music videos, mixed folders...). Same rules as
// the iPhone app's OrkaCore/JellyfinMedia.swift (change both). Movies and Shows ask the server for every movie /
// every show, whatever library it's in, so those libraries need nothing here. The others each get a side menu
// item (between Shows and Downloads) and a page of their own: Continue watching, folders, videos.

/** One of a server's other libraries. */
data class JellyfinMediaLibrary(
    val id: String,
    val name: String,
    /** Jellyfin's CollectionType ("homevideos", "musicvideos", "music", "photos"...); null = mixed content. */
    val collectionType: String?,
    val image: String? = null,
) {
    /** Music and photo libraries are listed, but Kroma has no music player or photo viewer yet. */
    val playsHere: Boolean get() = collectionType != "music" && collectionType != "photos"

    val unsupportedText: String? get() = when (collectionType) {
        "music" -> "Kroma can't play music yet. Videos in this library show here."
        "photos" -> "Kroma can't show photos yet. Videos in this library show here."
        else -> null
    }

    fun toJson(): JSONObject = JSONObject().put("id", id).put("name", name)
        .put("type", collectionType ?: JSONObject.NULL).put("image", image ?: JSONObject.NULL)

    companion object {
        fun fromJson(o: JSONObject): JellyfinMediaLibrary? {
            val id = o.str("id") ?: return null
            return JellyfinMediaLibrary(id, o.str("name") ?: id, o.str("type"), o.str("image"))
        }
    }
}

/** A folder inside a library. */
data class JellyfinFolder(val id: String, val name: String, val image: String?, val childCount: Int?)

/** One page of a folder (or of "All videos"): folders, then playable titles. */
data class JellyfinFolderPage(
    val folders: List<JellyfinFolder>,
    val videos: List<JellyfinEntry>,
    /** Everything the server has there (folders, videos and things Kroma skips), for paging. */
    val total: Int,
    /** How many items the server sent on this page (skipped ones too), for the next start index. */
    val received: Int,
)

enum class JellyfinFolderSort(val title: String, val parameters: Map<String, String>) {
    NAME("A–Z", mapOf("SortBy" to "SortName", "SortOrder" to "Ascending")),
    NEWEST("Newest first", mapOf("SortBy" to "DateCreated,SortName", "SortOrder" to "Descending")),
}

object JellyfinMedia {
    /** Library types that are NOT listed: Movies and Shows have their own screens; the rest aren't video libraries. */
    val SKIPPED_LIBRARY_TYPES = setOf("movies", "tvshows", "livetv", "playlists", "boxsets", "books", "trailers")

    /** Item types that play (or, for a show, open its page). Anything else that isn't a folder is skipped. */
    val TITLE_TYPES = setOf("Movie", "Video", "MusicVideo", "Series", "Episode")

    /** What "All videos" lists (recursive). */
    const val VIDEO_ITEM_TYPES = "Movie,Video,MusicVideo"

    /** Movies and Shows libraries are listed too when the server has two or more of that type (a "Random" next to
     *  "Movies"): the menu items mix them, so each also gets its own page. A lone one is left out. */
    val SPLIT_WHEN_SEVERAL = setOf("movies", "tvshows")

    fun parseOtherLibraries(raw: String, server: String): List<JellyfinMediaLibrary> {
        val list = JellyfinClient.parseList(raw)
        val counts = list.mapNotNull { it.str("CollectionType")?.lowercase() }.groupingBy { it }.eachCount()
        return list.mapNotNull { o ->
            val id = o.str("Id") ?: return@mapNotNull null
            val name = o.str("Name") ?: return@mapNotNull null
            val type = o.str("CollectionType")?.lowercase()
            if (type != null && type in SKIPPED_LIBRARY_TYPES && !(type in SPLIT_WHEN_SEVERAL && (counts[type] ?: 0) > 1)) return@mapNotNull null
            val image = JellyfinClient.primaryTag(o)?.let { JellyfinClient.imageUrl(server, id, "Primary", it, 600) }
            JellyfinMediaLibrary(id, name, if (type == "folders") null else type, image)
        }
    }

    fun parseFolderPage(raw: String, server: String): JellyfinFolderPage {
        val list = JellyfinClient.parseList(raw)
        val folders = ArrayList<JellyfinFolder>()
        val videos = ArrayList<JellyfinEntry>()
        for (o in list) {
            val type = o.str("Type") ?: ""
            if (type in TITLE_TYPES) {
                JellyfinClient.entry(o, server)?.let { videos.add(it) }
            } else if (o.optBoolean("IsFolder", false)) {
                val id = o.str("Id") ?: continue
                val image = JellyfinClient.primaryTag(o)?.let { JellyfinClient.imageUrl(server, id, "Primary", it, 600) }
                folders.add(JellyfinFolder(id, o.str("Name") ?: "Folder", image, (o.opt("ChildCount") as? Number)?.toInt()))
            }
        }
        return JellyfinFolderPage(folders, videos, JellyfinClient.parseTotal(raw) ?: list.size, list.size)
    }
}
