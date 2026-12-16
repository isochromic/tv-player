package io.github.isochromic.tv.data

// The Movies/Shows grid view on a Jellyfin server: filters, order and poster marks.
// Port of ios/OrkaCore/.../JellyfinLibrary.swift (same rules: change both).

/** The grid's order. */
enum class JellyfinSort(val title: String) {
    ADDED("Recently added"),
    NAME("Name"),
    RELEASED("Release date"),
    RATING("Rating"),
    RUNTIME("Runtime"),
    LAST_WATCHED("Last watched"),
    RANDOM("Random");

    /** The server's SortBy value. Shows count as "added" when a new episode arrives. */
    fun sortBy(kind: VodKind): String = when (this) {
        ADDED -> if (kind == VodKind.SERIES) "DateLastContentAdded,SortName" else "DateCreated,SortName"
        NAME -> "SortName"
        RELEASED -> "PremiereDate,ProductionYear,SortName"
        RATING -> "CommunityRating,SortName"
        RUNTIME -> "Runtime,SortName"
        LAST_WATCHED -> "DatePlayed,SortName"
        RANDOM -> "Random"
    }

    /** Labels of the order choice: ascending, descending. */
    val orderTitles: Pair<String, String> get() = when (this) {
        NAME -> "A to Z" to "Z to A"
        RATING -> "Lowest first" to "Highest first"
        RUNTIME -> "Shortest first" to "Longest first"
        else -> "Oldest first" to "Newest first"
    }

    /** The order a sort starts in when picked. */
    val startsDescending: Boolean get() = this != NAME
}

/**
 * Filters and order of the grid. Genres, years and tags: a title matches when it has any of the
 * picked ones; the kinds combine (genre AND year AND tag).
 */
data class JellyfinLibraryQuery(
    val genres: List<String> = emptyList(),
    val years: List<Int> = emptyList(),
    val tags: List<String> = emptyList(),
    val sort: JellyfinSort = JellyfinSort.ADDED,
    val descending: Boolean = true,
    val unwatched: Boolean = false,
    val favorites: Boolean = false,
    val downloaded: Boolean = false,
) {
    val isDefault: Boolean get() = this == JellyfinLibraryQuery()
    val sortChanged: Boolean get() = sort != JellyfinSort.ADDED || !descending

    /** Query parameters for /Items (paging and user fields are added by the client). */
    fun parameters(kind: VodKind, downloadedIds: List<String>): Map<String, String> {
        val q = hashMapOf(
            "IncludeItemTypes" to if (kind == VodKind.SERIES) "Series" else "Movie",
            "SortBy" to sort.sortBy(kind),
            "SortOrder" to if (descending && sort != JellyfinSort.RANDOM) "Descending" else "Ascending",
        )
        if (genres.isNotEmpty()) q["Genres"] = genres.joinToString("|")
        if (years.isNotEmpty()) q["Years"] = years.joinToString(",")
        if (tags.isNotEmpty()) q["Tags"] = tags.joinToString("|")
        val filters = buildList {
            if (unwatched) add("IsUnplayed")
            if (favorites) add("IsFavorite")
        }
        if (filters.isNotEmpty()) q["Filters"] = filters.joinToString(",")
        if (downloaded) q["Ids"] = downloadedIds.joinToString(",")
        return q
    }
}

/** What the server offers to filter by. */
data class JellyfinFilterOptions(
    val genres: List<String> = emptyList(),
    val years: List<Int> = emptyList(),
    val tags: List<String> = emptyList(),
)

/** What a poster in the grid shows in its corner. */
sealed class JellyfinPosterMark {
    object None : JellyfinPosterMark()
    /** Not watched yet (movies). */
    object Unwatched : JellyfinPosterMark()
    /** Episodes left (shows). */
    data class EpisodesLeft(val count: Int) : JellyfinPosterMark()
    /** Every episode watched (shows). */
    object AllWatched : JellyfinPosterMark()

    companion object {
        fun of(e: JellyfinEntry): JellyfinPosterMark {
            val u = e.userData ?: return None
            if (e.item.kind == VodKind.SERIES) {
                val n = u.unplayedCount
                if (n != null && n > 0) return EpisodesLeft(n)
                return if (u.played) AllWatched else None
            }
            return if (u.played) None else Unwatched
        }

        /** 0..1 when partly watched, else null. */
        fun progress(e: JellyfinEntry): Float? {
            val u = e.userData ?: return null
            if (u.played) return null
            var share = u.playedPercentage?.div(100)
            if (share == null && u.position > 0) e.duration?.takeIf { it > 0 }?.let { share = u.position / it }
            val s = share ?: return null
            return if (s > 0.01 && s < 0.99) s.toFloat() else null
        }
    }
}
