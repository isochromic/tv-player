package io.github.isochromic.tv.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.TimeUnit

// Jellyfin servers. Same rules as the iPhone app's OrkaCore/Jellyfin.swift: a server is added like a
// playlist (Playlist.jellyfin is set) and fills Movies and Shows straight from the server. There is no
// catalog download and no combined view across sources.

/** What Kroma keeps after signing in. No password: the access token stands in for it. */
data class JellyfinLogin(
    val userId: String,
    val token: String,
    val serverName: String? = null,
    val serverId: String? = null,
) {
    fun toJson(): JSONObject = JSONObject().put("userId", userId).put("token", token)
        .putOpt("serverName", serverName).putOpt("serverId", serverId)

    companion object {
        fun fromJson(o: JSONObject?): JellyfinLogin? {
            o ?: return null
            val uid = o.str("userId") ?: return null
            val token = o.str("token") ?: return null
            return JellyfinLogin(uid, token, o.str("serverName"), o.str("serverId"))
        }
    }
}

class JellyfinException(val reason: Reason, message: String) : IOException(message) {
    enum class Reason { NOT_JELLYFIN, WRONG_LOGIN, SIGNED_OUT, NOT_FOUND }
}

/** Watch state the server keeps per title for the signed-in user. Seconds. */
data class JellyfinUserData(
    val position: Double,
    val played: Boolean,
    val favorite: Boolean,
    val lastPlayedMs: Long?,
    /** Shows: episodes not watched yet. */
    val unplayedCount: Int? = null,
    /** 0...100 while partly watched. */
    val playedPercentage: Double? = null,
)

/** One entry from the server, mapped onto Kroma's VOD types. */
data class JellyfinEntry(
    /** The movie or the show (for an episode: its show). */
    val item: VodItem,
    val episode: Episode?,
    val userData: JellyfinUserData?,
    /** Seconds. */
    val duration: Double?,
)

/** The file behind a movie or episode (for the Download picker). */
data class JellyfinMediaInfo(
    val size: Long?,
    val bitrate: Int?,
    val height: Int?,
    val container: String?,
    val duration: Double?,
)

data class JellyfinServerInfo(val address: String, val name: String, val id: String?, val version: String?)

/** A part of a movie or episode that can be skipped. Seconds. */
data class MediaSegment(val kind: Kind, val start: Double, val end: Double) {
    enum class Kind(val skipTitle: String) {
        INTRO("Skip intro"), RECAP("Skip recap"), OUTRO("Skip credits"), PREVIEW("Skip preview"), COMMERCIAL("Skip ad");

        companion object {
            fun fromServer(s: String?): Kind? = when (s?.lowercase()) {
                "intro" -> INTRO
                "recap" -> RECAP
                "outro" -> OUTRO
                "preview" -> PREVIEW
                "commercial" -> COMMERCIAL
                else -> null
            }
        }
    }

    companion object {
        /** The segment the player is in, if it's worth a Skip button (not in its last 2 seconds). */
        fun current(list: List<MediaSegment>, position: Double): MediaSegment? =
            list.firstOrNull { position >= it.start - 0.5 && position < it.end - 2 }
    }
}

class JellyfinClient(http: OkHttpClient, private val device: Device) {

    /** How this app introduces itself (shown in Jellyfin's Dashboard > Devices). */
    data class Device(val client: String = "Kroma", val name: String, val id: String, val version: String)

    private val http = http.newBuilder().connectTimeout(8, TimeUnit.SECONDS).build()

    companion object {
        /** Jellyfin's run time unit: 10,000,000 ticks a second. */
        const val TICKS_PER_SECOND = 10_000_000.0
        /** Same name as the iPhone app's. */
        private const val SHUFFLE_KEY = "kromaShuffle"
        private val JSON = "application/json".toMediaType()

        /**
         * Addresses to try for what the user typed, best first. "192.168.0.5" -> http on 8096 and plain;
         * "media.example.com" -> https first. Strips "/web/..." pasted from the browser.
         */
        fun candidateAddresses(raw: String): List<String> {
            var s = raw.trim()
            s = s.substringBefore("#")
            val web = s.indexOf("/web/", ignoreCase = true)
            if (web >= 0) s = s.substring(0, web)
            if (s.lowercase().endsWith("/web")) s = s.dropLast(4)
            s = s.trimEnd('/')
            if (s.isEmpty()) return emptyList()
            val lower = s.lowercase()
            if (lower.startsWith("http://") || lower.startsWith("https://")) return listOf(s)
            val host = s.substringBefore("/")
            val hasPort = host.contains(":")
            val local = isLocalHost(host.substringBefore(":"))
            val out = ArrayList<String>()
            if (local) {
                if (!hasPort) out += "http://$s:8096"
                out += "http://$s"
                out += "https://$s"
            } else {
                out += "https://$s"
                out += "http://$s"
                if (!hasPort) out += "http://$s:8096"
            }
            return out
        }

        fun isLocalHost(host: String): Boolean {
            val h = host.lowercase()
            if (h == "localhost" || h.endsWith(".local") || h.endsWith(".lan") || h.endsWith(".home")) return true
            val parts = h.split(".").mapNotNull { it.toIntOrNull() }
            if (parts.size != 4) return !h.contains(".")
            return parts[0] == 10 || parts[0] == 127 || (parts[0] == 192 && parts[1] == 168) ||
                (parts[0] == 172 && parts[1] in 16..31) || (parts[0] == 100 && parts[1] in 64..127)
        }

        fun itemType(kind: VodKind) = if (kind == VodKind.SERIES) "Series" else "Movie"

        internal const val LIST_FIELDS = "DateCreated,PremiereDate,ProductionYear,Genres"

        // ---- Playing ----

        /**
         * The original file, as it is. ExoPlayer plays MKV, MP4, TS and the rest and seeks them over HTTP,
         * so the TV never needs the server to convert (unlike the iPhone).
         */
        fun streamUrl(p: Playlist, itemId: String, container: String?, playSessionId: String, deviceId: String): String? {
            val login = p.jellyfin ?: return null
            val ext = cleanExt(container)
            val path = if (ext.isEmpty()) "/Videos/$itemId/stream" else "/Videos/$itemId/stream.$ext"
            val base = (p.server + path).toHttpUrlOrNull() ?: return null
            return base.newBuilder()
                .addQueryParameter("MediaSourceId", itemId)
                .addQueryParameter("api_key", login.token)
                .addQueryParameter("DeviceId", deviceId)
                .addQueryParameter("PlaySessionId", playSessionId)
                .addQueryParameter("static", "true")
                .build().toString()
        }

        /** "mov,mp4,m4a,3gp,3g2,mj2" -> "mp4"; "mkv" -> "mkv". */
        fun cleanExt(container: String?): String {
            val raw = container?.lowercase() ?: return ""
            val first = raw.substringBefore(",")
            if (first == "mov" && raw.contains("mp4")) return "mp4"
            return first.filter { it.isLetterOrDigit() }
        }

        fun imageUrl(server: String, itemId: String, kind: String, tag: String?, maxWidth: Int): String {
            val index = if (kind == "Backdrop") "/0" else ""
            var s = "$server/Items/$itemId/Images/$kind$index?maxWidth=$maxWidth&quality=90"
            if (tag != null) s += "&tag=" + java.net.URLEncoder.encode(tag, "UTF-8")
            return s
        }

        // ---- Parsing ----

        fun parseList(raw: String): List<JSONObject> {
            val t = raw.trim()
            val arr: JSONArray? = when {
                t.startsWith("{") -> runCatching { JSONObject(t).optJSONArray("Items") }.getOrNull()
                t.startsWith("[") -> runCatching { JSONArray(t) }.getOrNull()
                else -> null
            }
            arr ?: return emptyList()
            return (0 until arr.length()).mapNotNull { arr.optJSONObject(it) }
        }

        fun parseTotal(raw: String): Int? = runCatching {
            (JSONObject(raw).opt("TotalRecordCount") as? Number)?.toInt()
        }.getOrNull()

        fun parseFilters(raw: String): JellyfinFilterOptions {
            val o = runCatching { JSONObject(raw) }.getOrNull() ?: return JellyfinFilterOptions()
            fun names(key: String): List<String> {
                val arr = o.optJSONArray(key) ?: return emptyList()
                val list = (0 until arr.length()).mapNotNull { i ->
                    when (val v = arr.opt(i)) {
                        is String -> v.trim().takeIf { it.isNotEmpty() }
                        is JSONObject -> v.str("Name")
                        else -> null
                    }
                }
                return list.distinct().sortedWith(String.CASE_INSENSITIVE_ORDER)
            }
            val yarr = o.optJSONArray("Years")
            val years = if (yarr == null) emptyList() else (0 until yarr.length()).mapNotNull { i ->
                when (val v = yarr.opt(i)) {
                    is Number -> v.toInt()
                    is String -> v.toIntOrNull()
                    else -> null
                }
            }
            return JellyfinFilterOptions(names("Genres"), years.distinct().sortedDescending(), names("Tags"))
        }

        fun parseEntries(raw: String, server: String): List<JellyfinEntry> = parseList(raw).mapNotNull { entry(it, server) }

        fun dateMs(s: String?): Long? {
            if (s == null || s.length < 19) return null
            val f = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", Locale.US)
            f.timeZone = TimeZone.getTimeZone("UTC")
            return runCatching { f.parse(s.substring(0, 19))?.time }.getOrNull()
        }

        fun isoNow(ms: Long): String {
            val f = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
            f.timeZone = TimeZone.getTimeZone("UTC")
            return f.format(java.util.Date(ms))
        }

        fun seconds(ticks: Any?): Double? {
            val n = (ticks as? Number)?.toDouble() ?: return null
            val s = n / TICKS_PER_SECOND
            return if (s > 0) s else null
        }

        fun userData(o: JSONObject): JellyfinUserData? {
            val u = o.optJSONObject("UserData") ?: return null
            return JellyfinUserData(
                position = seconds(u.opt("PlaybackPositionTicks")) ?: 0.0,
                played = u.optBoolean("Played", false),
                favorite = u.optBoolean("IsFavorite", false),
                lastPlayedMs = dateMs(u.str("LastPlayedDate")),
                unplayedCount = (u.opt("UnplayedItemCount") as? Number)?.toInt(),
                playedPercentage = (u.opt("PlayedPercentage") as? Number)?.toDouble(),
            )
        }

        internal fun primaryTag(o: JSONObject): String? = o.optJSONObject("ImageTags")?.str("Primary")

        fun container(o: JSONObject): String? {
            var c = o.str("Container")
            if (c == null) c = o.optJSONArray("MediaSources")?.optJSONObject(0)?.str("Container")
            return c?.lowercase()
        }

        private fun rating(o: JSONObject): Double? =
            (o.opt("CommunityRating") as? Number)?.toDouble()?.takeIf { it > 0 && it <= 10 }

        private fun int(o: JSONObject, k: String): Int? = (o.opt(k) as? Number)?.toInt()

        /** Movie, show or episode. Episodes come back as their show plus the episode. */
        fun entry(o: JSONObject, server: String): JellyfinEntry? {
            val id = o.str("Id") ?: return null
            val type = o.str("Type") ?: ""
            val name = o.str("Name") ?: "Untitled"
            val duration = seconds(o.opt("RunTimeTicks"))
            val ud = userData(o)
            return when (type) {
                "Episode" -> {
                    val seriesId = o.str("SeriesId") ?: return null
                    val show = VodItem(
                        kind = VodKind.SERIES, itemId = seriesId, name = o.str("SeriesName") ?: name, categoryId = "",
                        poster = imageUrl(server, seriesId, "Primary", o.str("SeriesPrimaryImageTag"), 400),
                        rating = null, year = null, addedSec = null, ext = null,
                    )
                    val ep = Episode(
                        id = id,
                        season = int(o, "ParentIndexNumber") ?: 1,
                        number = int(o, "IndexNumber") ?: 0,
                        title = name,
                        ext = container(o),
                        plot = o.str("Overview"),
                        durationSec = duration?.toInt(),
                        image = primaryTag(o)?.let { imageUrl(server, id, "Primary", it, 640) },
                        airDate = MediaLabels.date(o.str("PremiereDate")),
                    ).withStreams(o)
                    JellyfinEntry(show, ep, ud, duration)
                }
                "Movie", "Series", "Video", "MusicVideo", "" -> {
                    val kind = if (type == "Series") VodKind.SERIES else VodKind.MOVIES
                    val tag = primaryTag(o)
                    val item = VodItem(
                        kind = kind, itemId = id, name = name, categoryId = "",
                        poster = tag?.let { imageUrl(server, id, "Primary", it, 400) },
                        rating = rating(o), year = int(o, "ProductionYear"),
                        addedSec = dateMs(o.str("DateCreated"))?.let { it / 1000 },
                        ext = if (kind == VodKind.MOVIES) container(o) else null,
                    )
                    JellyfinEntry(item, null, ud, duration)
                }
                else -> null
            }
        }

        fun backdrop(o: JSONObject, server: String): String? {
            o.optJSONArray("BackdropImageTags")?.optString(0)?.takeIf { it.isNotEmpty() }?.let { tag ->
                o.str("Id")?.let { return imageUrl(server, it, "Backdrop", tag, 1280) }
            }
            o.optJSONArray("ParentBackdropImageTags")?.optString(0)?.takeIf { it.isNotEmpty() }?.let { tag ->
                o.str("ParentBackdropItemId")?.let { return imageUrl(server, it, "Backdrop", tag, 1280) }
            }
            return null
        }

        private fun streams(o: JSONObject): List<JSONObject> {
            val arr = o.optJSONArray("MediaSources")?.optJSONObject(0)?.optJSONArray("MediaStreams")
                ?: o.optJSONArray("MediaStreams") ?: return emptyList()
            return (0 until arr.length()).mapNotNull { arr.optJSONObject(it) }
        }

        /** Picture, sound and subtitle labels from the file's streams (only when the list asked for them). */
        private fun Episode.withStreams(o: JSONObject): Episode {
            val all = streams(o)
            if (all.isEmpty()) return this
            val video = all.firstOrNull { it.str("Type") == "Video" }
            val tags = video?.let { v ->
                listOfNotNull(
                    MediaLabels.resolution(int(v, "Width"), int(v, "Height")),
                    MediaLabels.videoCodec(v.str("Codec")),
                    when (v.str("VideoRangeType")?.uppercase()) {
                        null, "", "SDR", "UNKNOWN" -> if (v.str("VideoRange") == "HDR") "HDR" else null
                        "DOVI", "DOVIWITHHDR10", "DOVIWITHHLG", "DOVIWITHSDR" -> "Dolby Vision"
                        "HDR10PLUS" -> "HDR10+"
                        else -> "HDR"
                    },
                )
            }.orEmpty()
            val audios = all.filter { it.str("Type") == "Audio" }
            val a = audios.firstOrNull { it.optBoolean("IsDefault") } ?: audios.firstOrNull()
            val subs = all.filter { it.str("Type") == "Subtitle" }
            val sub = subs.firstOrNull { it.optBoolean("IsDefault") } ?: subs.firstOrNull()
            return copy(
                videoTags = tags,
                audio = a?.let { MediaLabels.audio(it.str("Language"), it.str("Codec"), it.str("Profile"), int(it, "Channels"), audios.size - 1) },
                subtitle = sub?.let { MediaLabels.subtitle(it.str("Language"), it.str("Codec"), subs.size - 1) },
            )
        }

        /** Cast with photos: actors first, then guest stars (show pages). */
        private fun peopleList(o: JSONObject, server: String): List<Person> {
            val list = o.optJSONArray("People") ?: return emptyList()
            val all = (0 until list.length()).mapNotNull { list.optJSONObject(it) }
            val order = listOf("Actor", "GuestStar")
            return all.filter { it.str("Type") in order }.sortedBy { order.indexOf(it.str("Type")) }.take(24)
                .mapNotNull { person(it, server) }
        }

        private fun person(p: JSONObject, server: String, job: String? = null): Person? {
            val name = p.str("Name") ?: return null
            val img = p.str("Id")?.let { id -> p.str("PrimaryImageTag")?.let { imageUrl(server, id, "Primary", it, 200) } }
            return Person(name, job ?: p.str("Role")?.takeIf { it.isNotBlank() }, img)
        }

        /** A movie's cast, then its directors and writers (named by their job), with photos. */
        private fun movieCastAndCrew(o: JSONObject, server: String): List<Person> {
            val list = o.optJSONArray("People") ?: return emptyList()
            val all = (0 until list.length()).mapNotNull { list.optJSONObject(it) }
            val crew = listOf("Director", "Writer").flatMap { job ->
                all.filter { it.str("Type") == job }.take(4).mapNotNull { person(it, server, job) }
            }
            return peopleList(o, server) + crew
        }

        private fun logo(o: JSONObject, server: String): String? =
            o.optJSONObject("ImageTags")?.str("Logo")?.let { tag -> o.str("Id")?.let { imageUrl(server, it, "Logo", tag, 600) } }

        private fun people(o: JSONObject, type: String): String? {
            val list = o.optJSONArray("People") ?: return null
            val names = (0 until list.length()).mapNotNull { list.optJSONObject(it) }
                .filter { it.str("Type") == type }.mapNotNull { it.str("Name") }.take(8)
            return names.takeIf { it.isNotEmpty() }?.joinToString(", ")
        }

        private fun genres(o: JSONObject): String? {
            val g = o.optJSONArray("Genres") ?: return null
            val list = (0 until g.length()).mapNotNull { g.optString(it).takeIf { s -> s.isNotEmpty() } }.take(4)
            return list.takeIf { it.isNotEmpty() }?.joinToString(", ")
        }

        fun movieInfo(o: JSONObject, server: String, fallback: VodItem): Pair<MovieInfo, JellyfinUserData?> {
            val info = MovieInfo(
                streamId = fallback.itemId,
                name = o.str("Name") ?: fallback.name,
                plot = o.str("Overview"),
                cast = people(o, "Actor"),
                director = people(o, "Director"),
                genre = genres(o),
                durationSec = seconds(o.opt("RunTimeTicks"))?.toInt(),
                rating = rating(o) ?: fallback.rating,
                backdrop = backdrop(o, server),
                ext = container(o) ?: fallback.ext,
                logo = logo(o, server),
                officialRating = o.str("OfficialRating"),
                people = movieCastAndCrew(o, server),
            )
            return info to userData(o)
        }

        fun seriesInfo(o: JSONObject, episodes: List<JellyfinEntry>, server: String, fallback: VodItem, seasonList: List<JSONObject> = emptyList()):
            Pair<SeriesInfo, Map<String, JellyfinUserData>> {
            val bySeason = HashMap<Int, MutableList<Episode>>()
            val states = HashMap<String, JellyfinUserData>()
            for (e in episodes) {
                val ep = e.episode ?: continue
                bySeason.getOrPut(ep.season) { ArrayList() } += ep
                e.userData?.let { states[ep.id] = it }
            }
            userData(o)?.let { states[fallback.itemId] = it }
            val info = SeriesInfo(
                seriesId = fallback.itemId,
                name = o.str("Name") ?: fallback.name,
                plot = o.str("Overview"),
                genre = genres(o),
                rating = rating(o) ?: fallback.rating,
                backdrop = backdrop(o, server),
                // Specials (season 0) go last.
                seasons = bySeason.keys.sortedBy { if (it == 0) Int.MAX_VALUE else it },
                episodes = bySeason.mapValues { (_, v) -> v.sortedBy { it.number } },
                logo = logo(o, server),
                years = int(o, "ProductionYear")?.let { start ->
                    val end = MediaLabels.date(o.str("EndDate"))?.takeLast(4)?.toIntOrNull()
                    when {
                        o.str("Status") == "Continuing" -> "$start - Present"
                        end != null && end != start -> "$start - $end"
                        else -> "$start"
                    }
                },
                officialRating = o.str("OfficialRating"),
                studio = o.optJSONArray("Studios")?.optJSONObject(0)?.str("Name"),
                runtimeMin = seconds(o.opt("RunTimeTicks"))?.let { (it / 60).toInt() }?.takeIf { it > 0 },
                people = peopleList(o, server),
                seasonInfo = seasonList.mapNotNull { s ->
                    val n = int(s, "IndexNumber") ?: return@mapNotNull null
                    val id = s.str("Id")
                    val poster = id?.let { sid -> primaryTag(s)?.let { imageUrl(server, sid, "Primary", it, 400) } }
                    n to SeasonInfo(n, s.str("Name"), poster)
                }.toMap(),
            )
            return info to states
        }

        fun mediaInfo(o: JSONObject): JellyfinMediaInfo {
            val src = o.optJSONArray("MediaSources")?.optJSONObject(0) ?: JSONObject()
            val streams = src.optJSONArray("MediaStreams") ?: o.optJSONArray("MediaStreams") ?: JSONArray()
            val video = (0 until streams.length()).mapNotNull { streams.optJSONObject(it) }.firstOrNull { it.str("Type") == "Video" }
            return JellyfinMediaInfo(
                size = (src.opt("Size") as? Number)?.toLong(),
                bitrate = (src.opt("Bitrate") as? Number)?.toInt() ?: (video?.opt("BitRate") as? Number)?.toInt(),
                height = (video?.opt("Height") as? Number)?.toInt(),
                container = src.str("Container") ?: o.str("Container"),
                duration = seconds(src.opt("RunTimeTicks") ?: o.opt("RunTimeTicks")),
            )
        }

        fun parseMediaSegments(raw: String): List<MediaSegment> {
            val items = runCatching { JSONObject(raw).optJSONArray("Items") }.getOrNull() ?: return emptyList()
            return (0 until items.length()).mapNotNull { items.optJSONObject(it) }.mapNotNull { i ->
                val kind = MediaSegment.Kind.fromServer(i.str("Type")) ?: return@mapNotNull null
                val s = (i.opt("StartTicks") as? Number)?.toDouble() ?: return@mapNotNull null
                val e = (i.opt("EndTicks") as? Number)?.toDouble() ?: return@mapNotNull null
                MediaSegment(kind, s / TICKS_PER_SECOND, e / TICKS_PER_SECOND)
            }.filter { it.end > it.start + 1 }.sortedBy { it.start }
        }

        /** Intro Skipper's own answers: {"Introduction": {...}, "Credits": {...}} or one {IntroStart, IntroEnd, Valid}. */
        fun parseIntroSkipper(raw: String): List<MediaSegment> {
            val o = runCatching { JSONObject(raw) }.getOrNull() ?: return emptyList()
            fun one(d: JSONObject, kind: MediaSegment.Kind): MediaSegment? {
                if (d.has("Valid") && !d.optBoolean("Valid")) return null
                val s = (d.opt("IntroStart") ?: d.opt("Start")) as? Number ?: return null
                val e = (d.opt("IntroEnd") ?: d.opt("End")) as? Number ?: return null
                if (e.toDouble() <= s.toDouble() + 1) return null
                return MediaSegment(kind, s.toDouble(), e.toDouble())
            }
            if (o.has("IntroStart") || o.has("Start")) return listOfNotNull(one(o, MediaSegment.Kind.INTRO))
            val names = listOf("Introduction" to MediaSegment.Kind.INTRO, "Recap" to MediaSegment.Kind.RECAP,
                "Credits" to MediaSegment.Kind.OUTRO, "Preview" to MediaSegment.Kind.PREVIEW)
            return names.mapNotNull { (k, kind) -> o.optJSONObject(k)?.let { one(it, kind) } }.sortedBy { it.start }
        }
    }

    fun authorization(token: String?): String {
        fun clean(s: String) = s.replace("\"", "").replace(",", " ")
        var h = "MediaBrowser Client=\"${clean(device.client)}\", Device=\"${clean(device.name)}\", " +
            "DeviceId=\"${clean(device.id)}\", Version=\"${clean(device.version)}\""
        if (token != null) h += ", Token=\"${clean(token)}\""
        return h
    }

    // ---- Requests ----

    private fun url(server: String, path: String, query: Map<String, String>): HttpUrl {
        val base = (server + path).toHttpUrlOrNull() ?: throw IOException("The server address doesn't look right")
        return base.newBuilder().apply { query.toSortedMap().forEach { (k, v) -> addQueryParameter(k, v) } }.build()
    }

    private suspend fun send(
        server: String, path: String, query: Map<String, String> = emptyMap(), method: String = "GET",
        body: JSONObject? = null, token: String?, timeoutSec: Long = 30, authOverride: String? = null,
    ): String = withContext(Dispatchers.IO) {
        val auth = authOverride ?: authorization(token)
        val rb = when {
            body != null -> body.toString().toRequestBody(JSON)
            method == "GET" || method == "DELETE" -> null
            else -> ByteArray(0).toRequestBody(null)
        }
        val req = Request.Builder().url(url(server, path, query))
            .header("Authorization", auth)
            .header("X-Emby-Authorization", auth) // servers older than 10.8 only read this one
            .header("Accept", "application/json")
            .header("User-Agent", USER_AGENT)
            .method(method, rb)
            .build()
        val call = http.newBuilder().readTimeout(timeoutSec, TimeUnit.SECONDS).build().newCall(req)
        call.execute().use { resp ->
            if (!resp.isSuccessful) {
                when (resp.code) {
                    401 -> throw if (token == null) JellyfinException(JellyfinException.Reason.WRONG_LOGIN, "The username or password is wrong.")
                    else JellyfinException(JellyfinException.Reason.SIGNED_OUT, "The server signed Kroma out. Edit the server in Settings and sign in again.")
                    404 -> throw JellyfinException(JellyfinException.Reason.NOT_FOUND, "The server doesn't have that anymore.")
                    else -> throw IOException("Server returned HTTP ${resp.code}")
                }
            }
            resp.body?.string() ?: ""
        }
    }

    private fun isNotFound(e: Exception) = e is JellyfinException && e.reason == JellyfinException.Reason.NOT_FOUND

    /** Signed-in request. [paths] = the current route first, then the older one (servers before 10.9). */
    private suspend fun get(p: Playlist, paths: List<String>, query: Map<String, String> = emptyMap()): String {
        val login = p.jellyfin ?: throw JellyfinException(JellyfinException.Reason.SIGNED_OUT, "Sign in to the server again.")
        var last: Exception = JellyfinException(JellyfinException.Reason.NOT_FOUND, "The server doesn't have that anymore.")
        for (path in paths) {
            try {
                return send(p.server, path, query, token = login.token)
            } catch (e: JellyfinException) {
                if (!isNotFound(e)) throw e
                last = e
            }
        }
        throw last
    }

    private suspend fun post(p: Playlist, paths: List<String>, query: Map<String, String> = emptyMap(), method: String = "POST", json: JSONObject? = null) {
        val login = p.jellyfin ?: throw JellyfinException(JellyfinException.Reason.SIGNED_OUT, "Sign in to the server again.")
        paths.forEachIndexed { i, path ->
            try {
                send(p.server, path, query, method, json, login.token, 15)
                return
            } catch (e: JellyfinException) {
                if (!isNotFound(e) || i == paths.size - 1) throw e
            }
        }
    }

    // ---- Signing in ----

    /** Finds the server behind what the user typed. */
    suspend fun findServer(typed: String): JellyfinServerInfo {
        val candidates = candidateAddresses(typed)
        if (candidates.isEmpty()) throw IOException("Please enter the server address.")
        var first: Exception? = null
        for (address in candidates) {
            try {
                val raw = send(address, "/System/Info/Public", token = null, timeoutSec = 8)
                val o = runCatching { JSONObject(raw) }.getOrNull()
                if (o != null && (o.has("Id") || o.has("ServerName") || o.has("Version"))) {
                    return JellyfinServerInfo(address, o.str("ServerName") ?: "Jellyfin", o.str("Id"), o.str("Version"))
                }
                if (first == null) first = JellyfinException(JellyfinException.Reason.NOT_JELLYFIN, "That address didn't answer like a Jellyfin server.")
            } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                if (first == null) first = e
            }
        }
        if (first is JellyfinException || first == null) throw JellyfinException(JellyfinException.Reason.NOT_JELLYFIN, "That address didn't answer like a Jellyfin server.")
        throw first!!
    }

    suspend fun signIn(server: JellyfinServerInfo, username: String, password: String): JellyfinLogin {
        val raw = send(server.address, "/Users/AuthenticateByName", method = "POST",
            body = JSONObject().put("Username", username).put("Pw", password), token = null)
        val o = runCatching { JSONObject(raw) }.getOrNull()
        val token = o?.str("AccessToken")
        val uid = o?.optJSONObject("User")?.str("Id")
        if (token == null || uid == null) throw JellyfinException(JellyfinException.Reason.NOT_JELLYFIN, "That address didn't answer like a Jellyfin server.")
        return JellyfinLogin(uid, token, server.name, o.str("ServerId") ?: server.id)
    }

    /**
     * Signs this TV in with the phone's help ("Import from phone"), so the TV gets its OWN token and
     * the phone's is never kept here. Jellyfin's Quick Connect does it: the TV asks for a code, the
     * phone's token approves that code (one request, sent with only the token so the server doesn't
     * mistake the TV for the phone and rename the phone's device), and the TV then signs in with it.
     * Fails with a clear message when Quick Connect is turned off on the server.
     */
    suspend fun signInWithPhone(address: String, phoneUserId: String, phoneToken: String): JellyfinLogin {
        val info = runCatching {
            val o = JSONObject(send(address, "/System/Info/Public", token = null, timeoutSec = 8))
            JellyfinServerInfo(address, o.str("ServerName") ?: "Jellyfin", o.str("Id"), o.str("Version"))
        }.getOrElse { findServer(address) }

        val off = JellyfinException(JellyfinException.Reason.WRONG_LOGIN,
            "Quick Connect is off on this Jellyfin server. Turn it on (Dashboard > General), or add the server on the TV with your password.")
        // POST on 10.9 and later, GET on 10.8.
        val started = try {
            send(info.address, "/QuickConnect/Initiate", method = "POST", token = null, timeoutSec = 10)
        } catch (e: JellyfinException) {
            if (e.reason == JellyfinException.Reason.WRONG_LOGIN) throw off
            send(info.address, "/QuickConnect/Initiate", token = null, timeoutSec = 10)
        } catch (e: IOException) {
            runCatching { send(info.address, "/QuickConnect/Initiate", token = null, timeoutSec = 10) }
                .getOrElse { throw off }
        }
        val req = runCatching { JSONObject(started) }.getOrNull()
        val secret = req?.str("Secret")
        val code = req?.str("Code")
        if (secret == null || code == null) throw off

        val phoneAuth = "MediaBrowser Token=\"${phoneToken.replace("\"", "")}\""
        try {
            send(info.address, "/QuickConnect/Authorize", mapOf("code" to code, "userId" to phoneUserId), method = "POST",
                token = null, timeoutSec = 10, authOverride = phoneAuth)
        } catch (e: JellyfinException) {
            if (e.reason == JellyfinException.Reason.WRONG_LOGIN) {
                throw JellyfinException(JellyfinException.Reason.SIGNED_OUT, "The phone's sign-in to this server has ended. Sign in again on the phone, then send again.")
            }
            throw e
        }
        val raw = send(info.address, "/Users/AuthenticateWithQuickConnect", method = "POST",
            body = JSONObject().put("Secret", secret), token = null)
        val o = runCatching { JSONObject(raw) }.getOrNull()
        val token = o?.str("AccessToken")
        val uid = o?.optJSONObject("User")?.str("Id")
        if (token == null || uid == null) throw off
        return JellyfinLogin(uid, token, info.name, o.str("ServerId") ?: info.id)
    }

    /** Tells the server this device signed out (the token stops working). Best effort. */
    suspend fun signOut(p: Playlist) {
        runCatching { post(p, listOf("/Sessions/Logout")) }
    }

    // ---- Browsing ----

    private suspend fun items(p: Playlist, extra: Map<String, String>): List<JellyfinEntry> {
        val uid = p.jellyfin?.userId ?: ""
        val q = HashMap(mapOf("userId" to uid, "Recursive" to "true", "Fields" to LIST_FIELDS,
            "EnableImageTypes" to "Primary,Backdrop,Thumb", "ImageTypeLimit" to "1"))
        q.putAll(extra)
        val raw = get(p, listOf("/Items", "/Users/$uid/Items"), q)
        return withContext(Dispatchers.Default) { parseEntries(raw, p.server) }
    }

    // ---- Other libraries (home videos, music videos, mixed folders; rules in JellyfinMedia.kt) ----

    /** The signed-in user's libraries other than Movies and Shows, in the server's order. */
    suspend fun otherLibraries(p: Playlist): List<JellyfinMediaLibrary> {
        val uid = p.jellyfin?.userId ?: ""
        val raw = get(p, listOf("/UserViews", "/Users/$uid/Views"), mapOf("userId" to uid))
        return withContext(Dispatchers.Default) { JellyfinMedia.parseOtherLibraries(raw, p.server) }
    }

    /** What's directly inside a library or folder (`all` = false), or every video anywhere in it (`all` = true). */
    suspend fun folderPage(p: Playlist, parentId: String, all: Boolean, sort: JellyfinFolderSort, start: Int = 0, limit: Int = 120): JellyfinFolderPage {
        val uid = p.jellyfin?.userId ?: ""
        val q = HashMap(mapOf("userId" to uid, "ParentId" to parentId, "Recursive" to if (all) "true" else "false",
            "Fields" to "$LIST_FIELDS,ChildCount", "EnableImageTypes" to "Primary,Backdrop,Thumb", "ImageTypeLimit" to "1",
            "StartIndex" to "$start", "Limit" to "$limit", "EnableTotalRecordCount" to "true", "EnableUserData" to "true"))
        if (all) q["IncludeItemTypes"] = JellyfinMedia.VIDEO_ITEM_TYPES
        q.putAll(sort.parameters)
        val raw = get(p, listOf("/Items", "/Users/$uid/Items"), q)
        return withContext(Dispatchers.Default) { JellyfinMedia.parseFolderPage(raw, p.server) }
    }

    /** Started, not finished, in this library: latest first. */
    suspend fun resumeEntries(p: Playlist, parentId: String, limit: Int = 20): List<JellyfinEntry> = items(p, mapOf(
        "ParentId" to parentId, "IncludeItemTypes" to JellyfinMedia.VIDEO_ITEM_TYPES + ",Episode", "Filters" to "IsResumable",
        "SortBy" to "DatePlayed", "SortOrder" to "Descending", "Limit" to "$limit",
    ))

    /** One page of the grid view: the titles and how many there are in all. */
    suspend fun libraryPage(
        p: Playlist, kind: VodKind, query: JellyfinLibraryQuery, downloadedIds: List<String>, start: Int, limit: Int,
    ): Pair<List<JellyfinEntry>, Int> {
        if (query.downloaded && downloadedIds.isEmpty()) return emptyList<JellyfinEntry>() to 0
        val uid = p.jellyfin?.userId ?: ""
        val q = HashMap(mapOf("userId" to uid, "Recursive" to "true", "Fields" to LIST_FIELDS,
            "EnableImageTypes" to "Primary,Backdrop,Thumb", "ImageTypeLimit" to "1"))
        q.putAll(query.parameters(kind, downloadedIds))
        q["StartIndex"] = "$start"
        q["Limit"] = "$limit"
        q["EnableTotalRecordCount"] = "true"
        q["EnableUserData"] = "true"
        val raw = get(p, listOf("/Items", "/Users/$uid/Items"), q)
        return withContext(Dispatchers.Default) {
            val entries = parseEntries(raw, p.server)
            entries to (parseTotal(raw) ?: (start + entries.size))
        }
    }

    /** The genres, years and tags that movies (or shows) on this server have, for the grid's filters. */
    suspend fun filterOptions(p: Playlist, kind: VodKind): JellyfinFilterOptions {
        val raw = get(p, listOf("/Items/Filters"), mapOf("userId" to (p.jellyfin?.userId ?: ""),
            "IncludeItemTypes" to itemType(kind), "Recursive" to "true"))
        return parseFilters(raw)
    }

    /** The genres that have movies (or shows): Kroma's categories for a Jellyfin server. */
    suspend fun genres(p: Playlist, kind: VodKind): List<Category> {
        val raw = get(p, listOf("/Genres"), mapOf("userId" to (p.jellyfin?.userId ?: ""),
            "IncludeItemTypes" to itemType(kind), "Recursive" to "true", "SortBy" to "SortName"))
        return parseList(raw).mapNotNull { o ->
            val id = o.str("Id") ?: return@mapNotNull null
            Category(id, o.str("Name") ?: return@mapNotNull null)
        }
    }

    /** One genre's titles, A to Z. [genreId] null or "" = everything. */
    suspend fun titles(p: Playlist, kind: VodKind, genreId: String?, limit: Int = 300): List<VodItem> {
        val q = hashMapOf("IncludeItemTypes" to itemType(kind), "SortBy" to "SortName", "SortOrder" to "Ascending", "Limit" to "$limit")
        if (!genreId.isNullOrEmpty()) q["GenreIds"] = genreId
        return items(p, q).map { it.item }
    }

    suspend fun recentlyAdded(p: Playlist, kind: VodKind, limit: Int = 30): List<VodItem> = items(p, mapOf(
        "IncludeItemTypes" to itemType(kind),
        "SortBy" to if (kind == VodKind.SERIES) "DateLastContentAdded,DateCreated" else "DateCreated",
        "SortOrder" to "Descending", "Limit" to "$limit",
    )).map { it.item }

    suspend fun favorites(p: Playlist, kind: VodKind, limit: Int = 60): List<VodItem> = items(p, mapOf(
        "IncludeItemTypes" to itemType(kind), "Filters" to "IsFavorite", "SortBy" to "SortName", "Limit" to "$limit",
    )).map { it.item }

    /** Episodes marked favorite (their own mark, not the show's), by show then season and number. */
    suspend fun favoriteEpisodes(p: Playlist, limit: Int = 100): List<JellyfinEntry> = items(p, mapOf(
        "IncludeItemTypes" to "Episode", "Filters" to "IsFavorite",
        "SortBy" to "SeriesSortName,ParentIndexNumber,IndexNumber", "Limit" to "$limit",
    ))

    suspend fun topRated(p: Playlist, kind: VodKind, limit: Int = 40): List<VodItem> = items(p, mapOf(
        "IncludeItemTypes" to itemType(kind), "SortBy" to "CommunityRating,SortName", "SortOrder" to "Descending", "Limit" to "$limit",
    )).map { it.item }

    suspend fun search(p: Playlist, kind: VodKind, query: String, limit: Int = 60): List<VodItem> = items(p, mapOf(
        "IncludeItemTypes" to itemType(kind), "searchTerm" to query, "Limit" to "$limit",
    )).map { it.item }

    /** Movies and episodes started but not finished, latest first (the server's Continue watching). */
    suspend fun resumeEntries(p: Playlist, limit: Int = 40): List<JellyfinEntry> = items(p, mapOf(
        "IncludeItemTypes" to "Movie,Episode", "Filters" to "IsResumable", "MediaTypes" to "Video",
        "SortBy" to "DatePlayed", "SortOrder" to "Descending", "Limit" to "$limit", "Fields" to "$LIST_FIELDS,Overview",
    ))

    private suspend fun fetchItem(p: Playlist, id: String): JSONObject {
        val uid = p.jellyfin?.userId ?: ""
        val raw = get(p, listOf("/Items/$id", "/Users/$uid/Items/$id"), mapOf("userId" to uid))
        return runCatching { JSONObject(raw) }.getOrNull()
            ?: throw JellyfinException(JellyfinException.Reason.NOT_FOUND, "The server doesn't have that anymore.")
    }

    suspend fun movieInfo(p: Playlist, item: VodItem): Pair<MovieInfo, JellyfinUserData?> =
        movieInfo(fetchItem(p, item.itemId), p.server, item)

    /** A show's page: details plus every episode (one request), and each episode's watch state. */
    suspend fun seriesInfo(p: Playlist, item: VodItem): Pair<SeriesInfo, Map<String, JellyfinUserData>> = coroutineScope {
        val eps = async {
            get(p, listOf("/Shows/${item.itemId}/Episodes"), mapOf("userId" to (p.jellyfin?.userId ?: ""),
                "Fields" to "Overview,MediaSources,MediaStreams", "EnableImageTypes" to "Primary,Thumb", "ImageTypeLimit" to "1"))
        }
        // Season posters (optional: an older server or a failure just shows the show's poster).
        val seasons = async {
            runCatching {
                parseList(get(p, listOf("/Shows/${item.itemId}/Seasons"), mapOf("userId" to (p.jellyfin?.userId ?: ""),
                    "EnableImageTypes" to "Primary", "ImageTypeLimit" to "1")))
            }.getOrDefault(emptyList())
        }
        val o = fetchItem(p, item.itemId)
        seriesInfo(o, parseEntries(eps.await(), p.server), p.server, item, seasons.await())
    }

    /** "More like this" under a show or movie. */
    suspend fun similar(p: Playlist, item: VodItem, limit: Int = 16): List<VodItem> {
        val raw = get(p, listOf("/Items/${item.itemId}/Similar"), mapOf("userId" to (p.jellyfin?.userId ?: ""),
            "Limit" to "$limit", "Fields" to LIST_FIELDS, "EnableImageTypes" to "Primary", "ImageTypeLimit" to "1"))
        return parseEntries(raw, p.server).filter { it.episode == null && it.item.kind == item.kind }.map { it.item }
    }

    suspend fun userState(p: Playlist, itemId: String): JellyfinUserData? = userData(fetchItem(p, itemId))

    suspend fun mediaInfo(p: Playlist, itemId: String): JellyfinMediaInfo = mediaInfo(fetchItem(p, itemId))

    // ---- Watch state ----

    suspend fun setPlayed(p: Playlist, itemId: String, played: Boolean) {
        val uid = p.jellyfin?.userId ?: ""
        post(p, listOf("/UserPlayedItems/$itemId", "/Users/$uid/PlayedItems/$itemId"), mapOf("userId" to uid), if (played) "POST" else "DELETE")
    }

    suspend fun setFavorite(p: Playlist, itemId: String, favorite: Boolean) {
        val uid = p.jellyfin?.userId ?: ""
        post(p, listOf("/UserFavoriteItems/$itemId", "/Users/$uid/FavoriteItems/$itemId"), mapOf("userId" to uid), if (favorite) "POST" else "DELETE")
    }

    /** Takes a title out of the server's Continue watching (its spot goes back to the start). */
    suspend fun clearPosition(p: Playlist, itemId: String) {
        val uid = p.jellyfin?.userId ?: ""
        post(p, listOf("/UserItems/$itemId/UserData", "/Users/$uid/Items/$itemId/UserData"), mapOf("userId" to uid),
            json = JSONObject().put("PlaybackPositionTicks", 0))
    }

    // ---- Shuffle ----
    // Kept in this user's own display preferences on the server (what other Jellyfin apps use for their view
    // settings), one entry per show under Kroma's name, so every Kroma signed in as the same user can pick it up.

    private fun shufflePath(showId: String) = "/DisplayPreferences/kroma-shuffle-$showId"
    private fun shuffleQuery(p: Playlist) = mapOf("userId" to (p.jellyfin?.userId ?: ""), "client" to "Kroma")

    private suspend fun shufflePrefs(p: Playlist, showId: String): JSONObject =
        JSONObject(get(p, listOf(shufflePath(showId)), shuffleQuery(p)))

    private fun shuffleMark(prefs: JSONObject): ShuffleMark? =
        ShuffleMark.decode(prefs.optJSONObject("CustomPrefs")?.str(SHUFFLE_KEY))

    suspend fun shuffleMark(p: Playlist, showId: String): ShuffleMark? = shuffleMark(shufflePrefs(p, showId))

    /** Keeps the show's shuffle on the server, unless the server has a newer one (another device). */
    suspend fun saveShuffleMark(p: Playlist, showId: String, mark: ShuffleMark) {
        val prefs = shufflePrefs(p, showId)
        val there = shuffleMark(prefs)
        if (there != null && there.updatedMs >= mark.updatedMs) return
        if (there?.on != true && !mark.on) return // nothing to turn off
        // The server replaces the whole entry, so everything it sent goes back with it.
        val custom = prefs.optJSONObject("CustomPrefs") ?: JSONObject()
        prefs.put("CustomPrefs", custom.put(SHUFFLE_KEY, mark.encoded))
        post(p, listOf(shufflePath(showId)), shuffleQuery(p), json = prefs)
    }

    enum class PlaybackEvent { START, PROGRESS, STOPPED }

    /**
     * Tells the server what's playing, so its Continue watching and watched marks stay right. The server
     * marks a title watched when it stops near the end. Throws when the server can't be reached.
     */
    suspend fun sendReport(p: Playlist, event: PlaybackEvent, itemId: String, playSessionId: String, position: Double, paused: Boolean = false) {
        val path = when (event) {
            PlaybackEvent.START -> "/Sessions/Playing"
            PlaybackEvent.PROGRESS -> "/Sessions/Playing/Progress"
            PlaybackEvent.STOPPED -> "/Sessions/Playing/Stopped"
        }
        val body = JSONObject()
            .put("ItemId", itemId).put("MediaSourceId", itemId).put("PlaySessionId", playSessionId)
            .put("PositionTicks", (maxOf(0.0, position) * TICKS_PER_SECOND).toLong())
            .put("CanSeek", true).put("IsPaused", paused).put("PlayMethod", "DirectPlay")
        if (event == PlaybackEvent.PROGRESS) body.put("EventName", if (paused) "Pause" else "TimeUpdate")
        post(p, listOf(path), json = body)
    }

    /**
     * Sends a watch update saved while offline: where the title was left, or that it was finished.
     * Skipped when the server saw the title played more recently (on another device).
     */
    suspend fun sendWatchUpdate(p: Playlist, u: PendingWatchUpdate) {
        val o = fetchItem(p, u.itemId)
        if (u.isOlderThanServer(userData(o)?.lastPlayedMs)) return
        val uid = p.jellyfin?.userId ?: ""
        post(p, listOf("/UserItems/${u.itemId}/UserData", "/Users/$uid/Items/${u.itemId}/UserData"), mapOf("userId" to uid),
            json = JSONObject()
                .put("PlaybackPositionTicks", if (u.played) 0 else (maxOf(0.0, u.position) * TICKS_PER_SECOND).toLong())
                .put("Played", u.played).put("LastPlayedDate", isoNow(u.atMs)))
        if (u.played) setPlayed(p, u.itemId, true)
    }

    // ---- Skipping intros ----

    /**
     * Intro, recap and credits times. Jellyfin 10.10+ serves them at /MediaSegments (the Intro Skipper plugin
     * fills them in); older Intro Skipper versions have their own routes. Empty when the server has none.
     */
    suspend fun segments(p: Playlist, itemId: String): List<MediaSegment> {
        runCatching { get(p, listOf("/MediaSegments/$itemId")) }.getOrNull()?.let { raw ->
            parseMediaSegments(raw).takeIf { it.isNotEmpty() }?.let { return it }
        }
        runCatching { get(p, listOf("/Episode/$itemId/IntroSkipperSegments")) }.getOrNull()?.let { raw ->
            parseIntroSkipper(raw).takeIf { it.isNotEmpty() }?.let { return it }
        }
        runCatching { get(p, listOf("/Episode/$itemId/IntroTimestamps/v1", "/Episode/$itemId/IntroTimestamps")) }.getOrNull()?.let { raw ->
            return parseIntroSkipper(raw)
        }
        return emptyList()
    }
}
