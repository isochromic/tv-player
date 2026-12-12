package io.github.isochromic.tv.data

import org.json.JSONArray
import org.json.JSONObject

/** What the slider at the top of Home shows (Settings > Home > Featured). Same options as the iPhone app. */
enum class FeaturedKind(val title: String, val note: String) {
    SPORTS("Sports", "Live and upcoming games"),
    LIVE("Live TV", "What's on now in your groups"),
    SERIES("Shows", "Recently added, once Shows has been opened"),
    MOVIES("Movies", "Recently added, once Movies has been opened");

    /** Movies and Shows come from the saved catalog (downloaded when Movies/Shows is first opened). */
    val isAvailable: Boolean get() = true

    val vodKind: VodKind?
        get() = when (this) {
            MOVIES -> VodKind.MOVIES
            SERIES -> VodKind.SERIES
            else -> null
        }
}

enum class FeaturedStyle(val title: String, val note: String) {
    /** Big, full width, behind the "Home" title. */
    SPOTLIGHT("Spotlight", "Big, full width, behind the title"),
    /** Smaller cards with the next one peeking in. */
    COMPACT("Compact", "Smaller cards, more Home"),
}

data class FeaturedSettings(
    val enabled: Boolean = true,
    /** What the slides show; several kinds take turns. Saved by older builds as one "kind". */
    val kinds: List<FeaturedKind> = listOf(FeaturedKind.SPORTS),
    val style: FeaturedStyle = FeaturedStyle.SPOTLIGHT,
    val slides: Int = 6,
    val autoAdvance: Boolean = true,
    /** League names; null = every league. */
    val leagues: Set<League>? = null,
    val includeUpcoming: Boolean = true,
    val onlyWithChannel: Boolean = true,
    val favoritesFirst: Boolean = true,
    val onlyWithGuide: Boolean = true,
) {
    fun toJson(): String = JSONObject()
        .put("enabled", enabled)
        .put("kinds", JSONArray().also { a -> kinds.forEach { a.put(it.name.lowercase()) } })
        .put("kind", kinds.first().name.lowercase())
        .put("style", style.name.lowercase())
        .put("slides", slides)
        .put("autoAdvance", autoAdvance)
        .put("leagues", leagues?.let { set -> JSONArray().also { a -> set.forEach { a.put(it.name) } } } ?: JSONObject.NULL)
        .put("includeUpcoming", includeUpcoming)
        .put("onlyWithChannel", onlyWithChannel)
        .put("favoritesFirst", favoritesFirst)
        .put("onlyWithGuide", onlyWithGuide)
        .toString()

    companion object {
        val SLIDE_RANGE = 3..10
        const val ADVANCE_MS = 8_000L

        /** Missing keys keep their defaults, so settings saved by an older build still load. */
        fun fromJson(raw: String?): FeaturedSettings {
            if (raw.isNullOrBlank()) return FeaturedSettings()
            val o = runCatching { JSONObject(raw) }.getOrNull() ?: return FeaturedSettings()
            val d = FeaturedSettings()
            val leagues = o.optJSONArray("leagues")?.let { a ->
                (0 until a.length()).mapNotNull { i -> runCatching { League.valueOf(a.getString(i)) }.getOrNull() }.toSet()
            }
            return FeaturedSettings(
                enabled = o.optBoolean("enabled", d.enabled),
                kinds = o.optJSONArray("kinds")
                    ?.let { a -> (0 until a.length()).mapNotNull { i -> runCatching { FeaturedKind.valueOf(a.getString(i).uppercase()) }.getOrNull() } }
                    ?.takeIf { it.isNotEmpty() }
                    ?: runCatching { listOf(FeaturedKind.valueOf(o.optString("kind").uppercase())) }.getOrDefault(d.kinds),
                style = runCatching { FeaturedStyle.valueOf(o.optString("style").uppercase()) }.getOrDefault(d.style),
                slides = o.optInt("slides", d.slides).coerceIn(SLIDE_RANGE),
                autoAdvance = o.optBoolean("autoAdvance", d.autoAdvance),
                leagues = leagues,
                includeUpcoming = o.optBoolean("includeUpcoming", d.includeUpcoming),
                onlyWithChannel = o.optBoolean("onlyWithChannel", d.onlyWithChannel),
                favoritesFirst = o.optBoolean("favoritesFirst", d.favoritesFirst),
                onlyWithGuide = o.optBoolean("onlyWithGuide", d.onlyWithGuide),
            )
        }
    }
}

/** One slide: a game or a channel. */
sealed class FeaturedItem {
    abstract val id: String
    data class GameSlide(val game: Game) : FeaturedItem() {
        override val id get() = "g-" + game.league.name + game.id
    }
    data class ChannelSlide(val channel: Channel) : FeaturedItem() {
        override val id get() = "c-" + channel.key
    }
    data class VodSlide(val item: VodItem) : FeaturedItem() {
        override val id get() = "v-" + item.key
    }
}
