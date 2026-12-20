package io.github.isochromic.tv.data

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/** Small settings store. Everything stays on the device. */
class Prefs(context: Context) {
    private val sp = context.getSharedPreferences("tvapp", Context.MODE_PRIVATE)

    fun playlists(): List<Playlist> {
        val raw = sp.getString(KEY_PLAYLISTS, null) ?: return emptyList()
        return runCatching {
            val arr = JSONArray(raw)
            (0 until arr.length()).mapNotNull { i ->
                val o = arr.optJSONObject(i) ?: return@mapNotNull null
                Playlist(
                    id = o.getString("id"),
                    name = o.optString("name"),
                    server = o.getString("server"),
                    username = o.getString("username"),
                    password = o.getString("password"),
                    kind = o.optString("kind", Playlist.KIND_XTREAM).ifEmpty { Playlist.KIND_XTREAM },
                    epgUrl = o.optString("epgUrl").takeIf { it.isNotEmpty() },
                    jellyfin = JellyfinLogin.fromJson(o.optJSONObject("jellyfin")),
                )
            }
        }.getOrDefault(emptyList())
    }

    fun savePlaylists(list: List<Playlist>) {
        val arr = JSONArray()
        list.forEach { p ->
            arr.put(
                JSONObject()
                    .put("id", p.id)
                    .put("name", p.name)
                    .put("server", p.server)
                    .put("username", p.username)
                    .put("password", p.password)
                    .put("kind", p.kind)
                    .put("epgUrl", p.epgUrl ?: "")
                    .putOpt("jellyfin", p.jellyfin?.toJson())
            )
        }
        sp.edit().putString(KEY_PLAYLISTS, arr.toString()).apply()
    }

    var activePlaylistId: String?
        get() = sp.getString(KEY_ACTIVE, null)
        set(v) = sp.edit().putString(KEY_ACTIVE, v).apply()

    /** The playlist or Jellyfin server that fills Movies and Shows (the source pill), per device. */
    var vodSourceId: String?
        get() = sp.getString("vod_source", null)
        set(v) = sp.edit().putString("vod_source", v).apply()

    /** A Jellyfin server's libraries other than Movies and Shows (saved so the side menu lists them at once). */
    fun otherLibraries(playlistId: String): List<JellyfinMediaLibrary> {
        val raw = sp.getString("jellyfin_libraries_$playlistId", null) ?: return emptyList()
        return runCatching {
            val a = JSONArray(raw)
            (0 until a.length()).mapNotNull { a.optJSONObject(it)?.let(JellyfinMediaLibrary::fromJson) }
        }.getOrDefault(emptyList())
    }

    fun setOtherLibraries(playlistId: String, list: List<JellyfinMediaLibrary>?) {
        if (list == null) { sp.edit().remove("jellyfin_libraries_$playlistId").apply(); return }
        val a = JSONArray()
        list.forEach { a.put(it.toJson()) }
        sp.edit().putString("jellyfin_libraries_$playlistId", a.toString()).apply()
    }

    /** Stable id this device gives Jellyfin servers (their Dashboard > Devices list). */
    val jellyfinDeviceId: String
        get() = sp.getString("jellyfin_device_id", null) ?: java.util.UUID.randomUUID().toString().replace("-", "").also {
            sp.edit().putString("jellyfin_device_id", it).apply()
        }

    /** Settings > Downloads. */
    var downloadWifiOnly: Boolean
        get() = sp.getBoolean("download_wifi_only", true)
        set(v) = sp.edit().putBoolean("download_wifi_only", v).apply()

    var deleteWatchedDownloads: Boolean
        get() = sp.getBoolean("download_delete_watched", false)
        set(v) = sp.edit().putBoolean("download_delete_watched", v).apply()

    /** Favorite channel keys, in the order they were added. */
    fun favorites(): List<String> {
        val raw = sp.getString(KEY_FAVORITES, null) ?: return emptyList()
        return runCatching {
            val arr = JSONArray(raw)
            (0 until arr.length()).map { arr.getString(it) }
        }.getOrDefault(emptyList())
    }

    fun saveFavorites(keys: List<String>) {
        val arr = JSONArray()
        keys.forEach { arr.put(it) }
        sp.edit().putString(KEY_FAVORITES, arr.toString()).apply()
    }

    /** "ts" or "m3u8" */
    var streamFormat: String
        get() = sp.getString(KEY_FORMAT, "ts") ?: "ts"
        set(v) = sp.edit().putString(KEY_FORMAT, v).apply()

    /**
     * Tablet menu (Alex, Dec 2026): the side menu stays open beside the screens, with bigger gaps between
     * items so a finger doesn't hit the neighbor. Null = never chosen (on for touch tablets, off on TVs).
     */
    var tabletMenu: Boolean?
        get() = if (sp.contains("tablet_menu")) sp.getBoolean("tablet_menu", false) else null
        set(v) = sp.edit().apply { if (v == null) remove("tablet_menu") else putBoolean("tablet_menu", v) }.apply()

    var invertChannelKeys: Boolean
        get() = sp.getBoolean(KEY_INVERT, false)
        set(v) = sp.edit().putBoolean(KEY_INVERT, v).apply()

    /** Audio track to start with: a two-letter code ("en" unless changed); "" = the file's own default. */
    var audioLanguage: String
        get() = sp.getString(AudioLanguage.SETTING_KEY, null) ?: AudioLanguage.DEFAULT_CODE
        set(v) = sp.edit().putString(AudioLanguage.SETTING_KEY, v).apply()

    /** Shows: the next episode starts by itself when one ends (Alex, Dec 2026; on by default). */
    var autoplayNext: Boolean
        get() = sp.getBoolean("autoplay_next", true)
        set(v) = sp.edit().putBoolean("autoplay_next", v).apply()

    /** Jellyfin: jump past intros (and recaps) without pressing Skip. Off by default. */
    var autoSkipIntros: Boolean
        get() = sp.getBoolean("auto_skip_intros", false)
        set(v) = sp.edit().putBoolean("auto_skip_intros", v).apply()

    /** Jellyfin: skip end credits without pressing Skip (next episode when there is one). Off by default. */
    var autoSkipCredits: Boolean
        get() = sp.getBoolean("auto_skip_credits", false)
        set(v) = sp.edit().putBoolean("auto_skip_credits", v).apply()

    /** Hidden countries in Channel groups also hide their Movies and Shows categories. */
    var vodFollowsGroups: Boolean
        get() = sp.getBoolean("vod_follow_groups", true)
        set(v) = sp.edit().putBoolean("vod_follow_groups", v).apply()

    var compactList: Boolean
        get() = sp.getBoolean(KEY_COMPACT, false)
        set(v) = sp.edit().putBoolean(KEY_COMPACT, v).apply()

    /** ARGB; 0 = not chosen yet. */
    var accentColor: Int
        get() = sp.getInt(KEY_ACCENT, 0)
        set(v) = sp.edit().putInt(KEY_ACCENT, v).apply()

    var guideListView: Boolean
        get() = sp.getBoolean(KEY_GUIDE_LIST, false)
        set(v) = sp.edit().putBoolean(KEY_GUIDE_LIST, v).apply()

    var showScores: Boolean
        get() = sp.getBoolean(KEY_SCORES, true)
        set(v) = sp.edit().putBoolean(KEY_SCORES, v).apply()

    fun favoriteTeams(): List<String> {
        val raw = sp.getString(KEY_TEAMS, null) ?: return emptyList()
        return runCatching {
            val arr = JSONArray(raw)
            (0 until arr.length()).map { arr.getString(it) }
        }.getOrDefault(emptyList())
    }

    /** Channel group ids hidden in Settings > Channel groups, per playlist. */
    fun hiddenGroups(playlistId: String): Set<String> {
        val raw = sp.getString("hidden_groups_$playlistId", null) ?: return emptySet()
        return runCatching {
            val arr = JSONArray(raw)
            (0 until arr.length()).map { arr.getString(it) }.toSet()
        }.getOrDefault(emptySet())
    }

    fun saveHiddenGroups(playlistId: String, ids: Set<String>) {
        val arr = JSONArray()
        ids.forEach { arr.put(it) }
        sp.edit().putString("hidden_groups_$playlistId", arr.toString()).apply()
    }

    /** Movie or show categories hidden by hand ("movies" / "series"), per playlist. */
    fun hiddenVod(kindKey: String, playlistId: String): Set<String> = stringList("hidden_vod_${kindKey}_$playlistId").toSet()

    fun saveHiddenVod(kindKey: String, playlistId: String, ids: Set<String>) =
        saveStringList("hidden_vod_${kindKey}_$playlistId", ids.toList())

    fun clearHiddenGroups(playlistId: String) {
        sp.edit().remove("hidden_groups_$playlistId").apply()
    }

    fun saveFavoriteTeams(keys: List<String>) {
        val arr = JSONArray()
        keys.forEach { arr.put(it) }
        sp.edit().putString(KEY_TEAMS, arr.toString()).apply()
    }

    /** Settings > Home > Featured (JSON, see FeaturedSettings). */
    var featuredSettings: String?
        get() = sp.getString(KEY_FEATURED, null)
        set(v) = sp.edit().putString(KEY_FEATURED, v).apply()

    /** Live TV groups the Home slider features, per playlist (none = Favorites). */
    fun featuredGroups(playlistId: String): List<String> = stringList("featured_groups_$playlistId")

    fun saveFeaturedGroups(playlistId: String, ids: List<String>) = saveStringList("featured_groups_$playlistId", ids)

    /** Recently watched channel keys, newest first. */
    fun recents(): List<String> = stringList(KEY_RECENTS)

    fun saveRecents(keys: List<String>) = saveStringList(KEY_RECENTS, keys)

    fun string(key: String): String? = sp.getString(key, null)

    fun putString(key: String, value: String?) {
        sp.edit().apply { if (value == null) remove(key) else putString(key, value) }.apply()
    }

    private fun stringList(key: String): List<String> {
        val raw = sp.getString(key, null) ?: return emptyList()
        return runCatching {
            val arr = JSONArray(raw)
            (0 until arr.length()).map { arr.getString(it) }
        }.getOrDefault(emptyList())
    }

    private fun saveStringList(key: String, list: List<String>) {
        val arr = JSONArray()
        list.forEach { arr.put(it) }
        sp.edit().putString(key, arr.toString()).apply()
    }

    private companion object {
        const val KEY_FEATURED = "featured_settings"
        const val KEY_RECENTS = "recent_channels"
        const val KEY_SCORES = "show_scores"
        const val KEY_ACCENT = "accent_color_v2" // v2: the Kroma teal became the default; older choices reset
        const val KEY_GUIDE_LIST = "guide_list_view"
        const val KEY_TEAMS = "favorite_teams"
        const val KEY_COMPACT = "compact_list"
        const val KEY_PLAYLISTS = "playlists"
        const val KEY_ACTIVE = "active_playlist"
        const val KEY_FAVORITES = "favorites"
        const val KEY_FORMAT = "stream_format"
        const val KEY_INVERT = "invert_channel_keys"
    }
}
