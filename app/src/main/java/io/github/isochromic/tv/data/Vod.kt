package io.github.isochromic.tv.data

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.os.Process
import android.util.JsonReader
import android.util.JsonToken
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.FilterInputStream
import java.io.IOException
import java.io.InputStream
import java.io.InputStreamReader
import java.text.Normalizer
import java.text.SimpleDateFormat
import java.util.Locale
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.ensureActive

// Movies and Series ("VOD"). Nothing here runs at launch: only when the user asks (Settings for
// now, the Movies and Shows screens later). Same rules as the iPhone app's OrkaCore/VOD*.swift.

enum class VodKind(val key: String, val label: String, val noun: String) {
    MOVIES("movies", "Movies", "movies"),
    SERIES("series", "Shows", "shows");

    val categoriesAction get() = if (this == SERIES) "get_series_categories" else "get_vod_categories"
    val listAction get() = if (this == SERIES) "get_series" else "get_vod_streams"
}

/** One movie or show as listed in the catalog: only what lists and search need. */
data class VodItem(
    val kind: VodKind,
    /** stream_id for a movie, series_id for a show. */
    val itemId: String,
    val name: String,
    val categoryId: String,
    val poster: String?,
    val rating: Double?,
    val year: Int?,
    /** Seconds since 1970: when the provider added it (movies) or last changed it (shows). */
    val addedSec: Long?,
    /** File type of a movie ("mp4", "mkv"...). */
    val ext: String?,
) {
    /** Unique across movies and shows. */
    val key: String get() = "${kind.key}:$itemId"
}

/** What Settings (and later the progress strip) shows while the catalog downloads. */
data class VodProgress(
    val kind: VodKind,
    val step: Step,
    val categories: Int = 0,
    val bytes: Long = 0,
    val items: Int = 0,
    /** The count from the last sync; providers don't say the total in advance. */
    val expectedItems: Int? = null,
    val paused: Boolean = false,
) {
    enum class Step { CATEGORIES, DOWNLOADING, READING, SAVING, DONE }

    val fraction: Float?
        get() = when (step) {
            Step.READING -> expectedItems?.takeIf { it > 0 }?.let { (items.toFloat() / it).coerceAtMost(1f) }
            Step.SAVING, Step.DONE -> 1f
            else -> null
        }
}

data class VodSummary(val syncedAtMs: Long?, val count: Int)

/** Holds the background sync back while a stream starts. Each call extends the pause. */
class VodPauseGate {
    @Volatile private var untilMs = 0L
    fun pause(ms: Long) {
        val t = System.currentTimeMillis() + ms
        if (t > untilMs) untilMs = t
    }
    val isPaused get() = System.currentTimeMillis() < untilMs
}

object VodText {
    /** "Amélie (2001) - 4K" -> " amelie 2001 4k ": a space at each end so "% word%" finds word starts. */
    fun words(s: String): String {
        val folded = Normalizer.normalize(s, Normalizer.Form.NFD)
            .replace(Regex("\\p{M}+"), "")
            .lowercase()
        val sb = StringBuilder(" ")
        var lastSpace = true
        for (ch in folded) {
            if (ch.isLetterOrDigit()) {
                sb.append(ch); lastSpace = false
            } else if (!lastSpace) {
                sb.append(' '); lastSpace = true
            }
        }
        if (!lastSpace) sb.append(' ')
        return sb.toString()
    }

    fun queryWords(q: String): List<String> = words(q).split(' ').filter { it.isNotEmpty() }
}

// ---- Reading the catalog as it downloads ----------------------------------

object VodParser {

    /**
     * Reads a JSON array of catalog entries straight from the network stream, one entry at a time,
     * so a 50 MB list never sits in memory. Bad entries are skipped. Returns false if the answer
     * wasn't a list.
     */
    fun readItems(input: InputStream, kind: VodKind, onItem: (VodItem) -> Unit): Boolean {
        val r = JsonReader(InputStreamReader(input, Charsets.UTF_8))
        r.isLenient = true
        if (r.peek() != JsonToken.BEGIN_ARRAY) return false
        r.beginArray()
        while (r.hasNext()) {
            if (r.peek() != JsonToken.BEGIN_OBJECT) {
                r.skipValue(); continue
            }
            readItem(r, kind)?.let(onItem)
        }
        r.endArray()
        return true
    }

    private fun readItem(r: JsonReader, kind: VodKind): VodItem? {
        val f = HashMap<String, String>(16)
        r.beginObject()
        while (r.hasNext()) {
            val name = r.nextName()
            when (r.peek()) {
                JsonToken.STRING, JsonToken.NUMBER -> f[name] = r.nextString()
                JsonToken.BOOLEAN -> f[name] = if (r.nextBoolean()) "1" else "0"
                else -> r.skipValue()
            }
        }
        r.endObject()
        fun s(k: String) = f[k]?.trim()?.takeIf { it.isNotEmpty() && it != "null" }
        val id = (if (kind == VodKind.SERIES) s("series_id") else s("stream_id")) ?: return null
        val name = s("name") ?: s("title") ?: "Untitled"
        val image = if (kind == VodKind.SERIES) s("cover") ?: s("stream_icon") else s("stream_icon") ?: s("cover")
        val stamp = if (kind == VodKind.SERIES) s("last_modified") ?: s("added") else s("added") ?: s("last_modified")
        return VodItem(
            kind = kind,
            itemId = id,
            name = name,
            categoryId = s("category_id") ?: "",
            poster = image?.takeIf { it.startsWith("http") },
            rating = s("rating")?.toDoubleOrNull()?.takeIf { it > 0 && it <= 10 },
            year = year(s("year"), s("releaseDate") ?: s("release_date"), name),
            addedSec = stamp?.toDoubleOrNull()?.toLong()?.takeIf { it > 0 },
            ext = if (kind == VodKind.MOVIES) s("container_extension")?.lowercase() else null,
        )
    }

    /** From a year field, else a release date ("2024-03-01"), else "(2024)" in the name. */
    fun year(field: String?, release: String?, name: String): Int? {
        fun valid(y: Int?) = y?.takeIf { it in 1900..2100 }
        valid(field?.take(4)?.toIntOrNull())?.let { return it }
        valid(release?.take(4)?.toIntOrNull())?.let { return it }
        val open = name.lastIndexOf('(')
        if (open >= 0) {
            val digits = name.substring(open + 1).take(4)
            if (digits.length == 4) valid(digits.toIntOrNull())?.let { return it }
        }
        return null
    }
}

data class MovieInfo(
    val streamId: String,
    val name: String,
    val plot: String?,
    val cast: String?,
    val director: String?,
    val genre: String?,
    val durationSec: Int?,
    val rating: Double?,
    val backdrop: String?,
    val ext: String?,
    /** The movie's title art (Jellyfin "Logo"), drawn in place of the name. */
    val logo: String? = null,
    /** "PG-13". */
    val officialRating: String? = null,
    /** Cast, then directors and writers (their job as the role). */
    val people: List<Person> = emptyList(),
)

data class Episode(
    val id: String,
    val season: Int,
    val number: Int,
    val title: String,
    val ext: String?,
    val plot: String?,
    val durationSec: Int?,
    val image: String?,
    /** "Dec 7, 2021". */
    val airDate: String? = null,
    /** The file's picture: "1080p", "AV1", "HDR". */
    val videoTags: List<String> = emptyList(),
    /** "English DD+ 5.1 (+1)". */
    val audio: String? = null,
    /** "English SRT (+21)". */
    val subtitle: String? = null,
)

/** Someone in a show's cast (photo from the server when there is one). */
data class Person(val name: String, val role: String?, val image: String?)

/** A season's own poster and name, when the source has them. */
data class SeasonInfo(val number: Int, val name: String?, val poster: String?)

data class SeriesInfo(
    val seriesId: String,
    val name: String,
    val plot: String?,
    val genre: String?,
    val rating: Double?,
    val backdrop: String?,
    val seasons: List<Int>,
    val episodes: Map<Int, List<Episode>>,
    /** The show's title art (Jellyfin "Logo"), drawn in place of the name. */
    val logo: String? = null,
    /** "2021 - Present". */
    val years: String? = null,
    /** "TV-PG". */
    val officialRating: String? = null,
    /** Network: "ABC (US)". */
    val studio: String? = null,
    val runtimeMin: Int? = null,
    val people: List<Person> = emptyList(),
    val seasonInfo: Map<Int, SeasonInfo> = emptyMap(),
)

/** Short labels for a file's picture, sound and subtitles (show pages). Same words for every source. */
object MediaLabels {
    private val out = SimpleDateFormat("MMM d, yyyy", Locale.US)

    /** "2021-12-07..." -> "Dec 7, 2021". */
    fun date(s: String?): String? {
        if (s == null || s.length < 10) return null
        return runCatching {
            val d = SimpleDateFormat("yyyy-MM-dd", Locale.US).parse(s.substring(0, 10)) ?: return null
            synchronized(out) { out.format(d) }
        }.getOrNull()
    }

    fun resolution(width: Int?, height: Int?): String? {
        val w = width ?: 0
        val h = height ?: 0
        return when {
            w >= 3200 || h >= 2000 -> "4K"
            w >= 1800 || h >= 1000 -> "1080p"
            w >= 1200 || h >= 700 -> "720p"
            h > 0 -> "${h}p"
            w > 0 -> "SD"
            else -> null
        }
    }

    fun videoCodec(c: String?): String? = when (val k = c?.lowercase()) {
        null, "" -> null
        "hevc", "h265" -> "HEVC"
        "h264", "avc" -> "H.264"
        "mpeg2video" -> "MPEG-2"
        "mpeg4" -> "MPEG-4"
        else -> k.uppercase()
    }

    fun language(code: String?): String? {
        val c = code?.trim()?.lowercase()
        if (c.isNullOrEmpty() || c == "und" || c == "unknown") return null
        val name = runCatching { Locale(c).getDisplayLanguage(Locale.US) }.getOrNull()
        return if (name.isNullOrEmpty() || name.equals(c, ignoreCase = true)) c.uppercase() else name
    }

    private fun audioCodec(c: String?, profile: String?): String? = when (c?.lowercase()) {
        null, "" -> null
        "eac3" -> if (profile?.contains("Atmos", true) == true) "DD+ Atmos" else "DD+"
        "ac3" -> "DD"
        "truehd" -> if (profile?.contains("Atmos", true) == true) "TrueHD Atmos" else "TrueHD"
        "dts" -> if (profile?.contains("MA", false) == true || profile?.contains("HD", false) == true) "DTS-HD" else "DTS"
        "aac" -> "AAC"
        "opus" -> "Opus"
        "flac" -> "FLAC"
        "mp3" -> "MP3"
        "vorbis" -> "Vorbis"
        else -> c.uppercase()
    }

    private fun channels(n: Int?): String? = when (n) {
        null, 0 -> null
        1 -> "Mono"
        2 -> "Stereo"
        6 -> "5.1"
        8 -> "7.1"
        else -> "${n}ch"
    }

    /** "English DD+ 5.1 (+1)": the default track, plus how many others there are. */
    fun audio(lang: String?, codec: String?, profile: String?, channels: Int?, others: Int): String? {
        val parts = listOfNotNull(language(lang), audioCodec(codec, profile), channels(channels))
        if (parts.isEmpty()) return null
        return parts.joinToString(" ") + if (others > 0) " (+$others)" else ""
    }

    fun subtitle(lang: String?, codec: String?, others: Int): String? {
        val kind = when (codec?.lowercase()) {
            null, "" -> null
            "subrip", "srt" -> "SRT"
            "ass", "ssa" -> "ASS"
            "pgssub", "hdmv_pgs_subtitle" -> "PGS"
            "dvdsub", "dvd_subtitle" -> "VobSub"
            "webvtt", "vtt" -> "VTT"
            "mov_text" -> "Text"
            else -> codec.uppercase()
        }
        val parts = listOfNotNull(language(lang) ?: "Unknown", kind)
        return parts.joinToString(" ") + if (others > 0) " (+$others)" else ""
    }
}

/** Movie and show pages (fetched when opened, never in bulk). Same rules as the iPhone app. */
internal fun VodParser.parseMovieInfo(raw: String, item: VodItem): MovieInfo? {
    val root = runCatching { org.json.JSONObject(raw) }.getOrNull() ?: return null
    val info = root.optJSONObject("info")
    val data = root.optJSONObject("movie_data")
    return MovieInfo(
        streamId = data?.str("stream_id") ?: item.itemId,
        name = data?.str("name") ?: item.name,
        plot = info?.str("plot") ?: info?.str("description"),
        cast = info?.str("cast") ?: info?.str("actors"),
        director = info?.str("director"),
        genre = info?.str("genre"),
        durationSec = info?.str("duration_secs")?.toIntOrNull(),
        rating = info?.str("rating")?.toDoubleOrNull()?.takeIf { it > 0 && it <= 10 },
        backdrop = info?.optJSONArray("backdrop_path")?.optString(0)?.takeIf { it.startsWith("http") },
        ext = data?.str("container_extension")?.lowercase() ?: item.ext,
        officialRating = info?.str("mpaa_rating"),
        people = names(info?.str("cast") ?: info?.str("actors"), 20).map { Person(it, null, null) } +
            names(info?.str("director"), 4).map { Person(it, "Director", null) },
    )
}

/** "Name One, Name Two" as a list. */
private fun names(list: String?, max: Int): List<String> =
    list?.split(",")?.map { it.trim() }?.filter { it.isNotEmpty() }?.take(max).orEmpty()

internal fun VodParser.parseSeriesInfo(raw: String, item: VodItem): SeriesInfo? {
    val root = runCatching { org.json.JSONObject(raw) }.getOrNull() ?: return null
    val info = root.optJSONObject("info")
    val lists = ArrayList<Pair<Int?, org.json.JSONArray>>()
    when (val eps = root.opt("episodes")) {
        is org.json.JSONObject -> eps.keys().forEach { k -> eps.optJSONArray(k)?.let { lists += k.toIntOrNull() to it } }
        is org.json.JSONArray -> for (i in 0 until eps.length()) eps.optJSONArray(i)?.let { lists += null to it }
    }
    val bySeason = HashMap<Int, MutableList<Episode>>()
    for ((key, arr) in lists) {
        for (i in 0 until arr.length()) {
            val e = arr.optJSONObject(i) ?: continue
            val id = e.str("id") ?: continue
            val season = e.str("season")?.toIntOrNull() ?: key ?: 1
            val ei = e.optJSONObject("info")
            bySeason.getOrPut(season) { ArrayList() } += Episode(
                id = id,
                season = season,
                number = e.str("episode_num")?.toIntOrNull() ?: (i + 1),
                title = e.str("title") ?: "Episode ${i + 1}",
                ext = e.str("container_extension")?.lowercase(),
                plot = ei?.str("plot"),
                durationSec = ei?.str("duration_secs")?.toIntOrNull(),
                image = ei?.str("movie_image")?.takeIf { it.startsWith("http") },
                airDate = MediaLabels.date(ei?.str("releasedate") ?: ei?.str("air_date")),
                videoTags = ei?.optJSONObject("video")?.let { v ->
                    listOfNotNull(
                        MediaLabels.resolution(v.str("width")?.toIntOrNull(), v.str("height")?.toIntOrNull()),
                        MediaLabels.videoCodec(v.str("codec_name")),
                    )
                }.orEmpty(),
                audio = ei?.optJSONObject("audio")?.let { a ->
                    MediaLabels.audio(a.optJSONObject("tags")?.str("language"), a.str("codec_name"), a.str("profile"), a.str("channels")?.toIntOrNull(), 0)
                },
            )
        }
    }
    val seasonInfo = HashMap<Int, SeasonInfo>()
    root.optJSONArray("seasons")?.let { arr ->
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val n = o.str("season_number")?.toIntOrNull() ?: continue
            val cover = (o.str("cover_big") ?: o.str("cover"))?.takeIf { it.startsWith("http") }
            seasonInfo[n] = SeasonInfo(n, o.str("name"), cover)
        }
    }
    return SeriesInfo(
        seriesId = item.itemId,
        name = info?.str("name") ?: item.name,
        plot = info?.str("plot"),
        genre = info?.str("genre"),
        rating = info?.str("rating")?.toDoubleOrNull()?.takeIf { it > 0 && it <= 10 },
        backdrop = info?.optJSONArray("backdrop_path")?.optString(0)?.takeIf { it.startsWith("http") },
        seasons = bySeason.keys.sorted(),
        episodes = bySeason.mapValues { (_, v) -> v.sortedBy { it.number } },
        years = (info?.str("releaseDate") ?: info?.str("releasedate"))?.take(4)?.takeIf { y -> y.all { it.isDigit() } },
        runtimeMin = info?.str("episode_run_time")?.toIntOrNull()?.takeIf { it > 0 },
        people = names(info?.str("cast"), 20).map { Person(it, null, null) },
        seasonInfo = seasonInfo,
    )
}

/** Saving what you were watching (Prefs `vod_resume_<playlistId>`). */
object VodJson {
    fun item(i: VodItem): org.json.JSONObject = org.json.JSONObject()
        .put("kind", i.kind.key).put("id", i.itemId).put("name", i.name).put("cat", i.categoryId)
        .putOpt("poster", i.poster).putOpt("rating", i.rating).putOpt("year", i.year)
        .putOpt("added", i.addedSec).putOpt("ext", i.ext)

    fun item(o: org.json.JSONObject): VodItem? {
        val kind = VodKind.values().firstOrNull { it.key == o.optString("kind") } ?: return null
        return VodItem(
            kind = kind,
            itemId = o.optString("id").ifEmpty { return null },
            name = o.optString("name"),
            categoryId = o.optString("cat"),
            poster = o.str("poster"),
            rating = if (o.has("rating")) o.optDouble("rating") else null,
            year = if (o.has("year")) o.optInt("year") else null,
            addedSec = if (o.has("added")) o.optLong("added") else null,
            ext = o.str("ext"),
        )
    }

    fun episode(e: Episode): org.json.JSONObject = org.json.JSONObject()
        .put("id", e.id).put("season", e.season).put("num", e.number).put("title", e.title)
        .putOpt("ext", e.ext).putOpt("plot", e.plot).putOpt("dur", e.durationSec).putOpt("img", e.image)

    fun episode(o: org.json.JSONObject): Episode? = Episode(
        id = o.optString("id").ifEmpty { return null },
        season = o.optInt("season", 1),
        number = o.optInt("num", 1),
        title = o.optString("title"),
        ext = o.str("ext"),
        plot = o.str("plot"),
        durationSec = if (o.has("dur")) o.optInt("dur") else null,
        image = o.str("img"),
    )
}

/** Counts bytes as they pass, for "Downloading · 18 MB". */
private class CountingStream(input: InputStream, val onBytes: (Long) -> Unit) : FilterInputStream(input) {
    var count = 0L
    override fun read(): Int = super.read().also { if (it >= 0) { count++; onBytes(count) } }
    override fun read(b: ByteArray, off: Int, len: Int): Int =
        super.read(b, off, len).also { if (it > 0) { count += it; onBytes(count) } }
}

// ---- The saved catalog ------------------------------------------------------

/**
 * One playlist's Movies and Series catalog in SQLite. Opened only when needed, never at launch.
 * Write-ahead logging lets screens read the old catalog while a sync writes the new one in a
 * single transaction, so the new list appears all at once and a cancelled sync changes nothing.
 */
class VodStore(context: Context, playlistId: String) :
    SQLiteOpenHelper(context, dbName(playlistId), null, 1) {

    init {
        setWriteAheadLoggingEnabled(true)
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            "CREATE TABLE items(kind TEXT NOT NULL, id TEXT NOT NULL, name TEXT NOT NULL, words TEXT NOT NULL, " +
                "category TEXT NOT NULL, poster TEXT, rating REAL, year INTEGER, added INTEGER, ext TEXT, " +
                "PRIMARY KEY(kind, id))"
        )
        db.execSQL("CREATE INDEX items_cat ON items(kind, category)")
        db.execSQL("CREATE INDEX items_added ON items(kind, added)")
        db.execSQL("CREATE TABLE categories(kind TEXT NOT NULL, id TEXT NOT NULL, name TEXT NOT NULL, pos INTEGER NOT NULL, PRIMARY KEY(kind, id))")
        db.execSQL("CREATE TABLE meta(kind TEXT PRIMARY KEY, synced_at INTEGER, count INTEGER)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {}

    fun summary(kind: VodKind): VodSummary? =
        readableDatabase.rawQuery("SELECT synced_at, count FROM meta WHERE kind = ?", arrayOf(kind.key)).use { c ->
            if (c.moveToFirst()) VodSummary(if (c.isNull(0)) null else c.getLong(0), c.getInt(1)) else null
        }

    fun categories(kind: VodKind): List<Category> =
        readableDatabase.rawQuery("SELECT id, name FROM categories WHERE kind = ? ORDER BY pos", arrayOf(kind.key)).use { c ->
            buildList { while (c.moveToNext()) add(Category(c.getString(0), c.getString(1))) }
        }

    fun items(kind: VodKind, category: String, limit: Int = 200, offset: Int = 0): List<VodItem> =
        query(kind, "category = ? ORDER BY added DESC, name LIMIT $limit OFFSET $offset", arrayOf(category))

    fun recentlyAdded(kind: VodKind, limit: Int = 40): List<VodItem> =
        query(kind, "added IS NOT NULL ORDER BY added DESC LIMIT $limit", emptyArray())

    /** Best-rated titles with a poster, for Home's slides when TMDB isn't available. */
    fun topRated(kind: VodKind, limit: Int = 60): List<VodItem> =
        query(kind, "rating IS NOT NULL AND rating <= 10 AND poster IS NOT NULL AND poster != '' ORDER BY rating DESC, added DESC LIMIT $limit", emptyArray())

    /** Whole-word search: every word typed must start a word of the title. */
    fun search(kind: VodKind, q: String, limit: Int = 100): List<VodItem> {
        val words = VodText.queryWords(q)
        if (words.isEmpty()) return emptyList()
        val where = words.joinToString(" AND ") { "words LIKE ?" } + " ORDER BY added DESC LIMIT $limit"
        return query(kind, where, words.map { "% $it%" }.toTypedArray())
    }

    private fun query(kind: VodKind, where: String, args: Array<String>): List<VodItem> =
        readableDatabase.rawQuery(
            "SELECT id, name, category, poster, rating, year, added, ext FROM items WHERE kind = ? AND $where",
            arrayOf(kind.key, *args),
        ).use { c ->
            buildList {
                while (c.moveToNext()) add(
                    VodItem(
                        kind, c.getString(0), c.getString(1), c.getString(2),
                        if (c.isNull(3)) null else c.getString(3),
                        if (c.isNull(4)) null else c.getDouble(4),
                        if (c.isNull(5)) null else c.getInt(5),
                        if (c.isNull(6)) null else c.getLong(6),
                        if (c.isNull(7)) null else c.getString(7),
                    )
                )
            }
        }

    fun saveCategories(kind: VodKind, cats: List<Category>) {
        val db = writableDatabase
        db.beginTransaction()
        try {
            db.delete("categories", "kind = ?", arrayOf(kind.key))
            cats.forEachIndexed { i, c ->
                db.insertWithOnConflict("categories", null, ContentValues().apply {
                    put("kind", kind.key); put("id", c.id); put("name", c.name); put("pos", i)
                }, SQLiteDatabase.CONFLICT_REPLACE)
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    /**
     * Replaces the whole catalog of [kind] inside one transaction. Must run on one thread from
     * start to end (SQLite transactions belong to the thread that opened them).
     */
    fun replaceAll(kind: VodKind, fill: (add: (VodItem) -> Unit) -> Unit): Int {
        val db = writableDatabase
        val stmt = db.compileStatement(
            "INSERT OR REPLACE INTO items(kind, id, name, words, category, poster, rating, year, added, ext) VALUES(?,?,?,?,?,?,?,?,?,?)"
        )
        var count = 0
        db.beginTransaction()
        try {
            db.delete("items", "kind = ?", arrayOf(kind.key))
            fill { item ->
                stmt.clearBindings()
                stmt.bindString(1, kind.key)
                stmt.bindString(2, item.itemId)
                stmt.bindString(3, item.name)
                stmt.bindString(4, VodText.words(item.name))
                stmt.bindString(5, item.categoryId)
                item.poster?.let { v -> stmt.bindString(6, v) } ?: stmt.bindNull(6)
                item.rating?.let { v -> stmt.bindDouble(7, v) } ?: stmt.bindNull(7)
                item.year?.let { v -> stmt.bindLong(8, v.toLong()) } ?: stmt.bindNull(8)
                item.addedSec?.let { v -> stmt.bindLong(9, v) } ?: stmt.bindNull(9)
                item.ext?.let { v -> stmt.bindString(10, v) } ?: stmt.bindNull(10)
                stmt.executeInsert()
                count++
            }
            db.insertWithOnConflict("meta", null, ContentValues().apply {
                put("kind", kind.key); put("synced_at", System.currentTimeMillis()); put("count", count)
            }, SQLiteDatabase.CONFLICT_REPLACE)
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
            stmt.close()
        }
        return count
    }

    companion object {
        fun dbName(playlistId: String) = "vod_$playlistId.db"

        fun delete(context: Context, playlistId: String) {
            context.deleteDatabase(dbName(playlistId))
        }
    }
}

// ---- The background sync ----------------------------------------------------

object VodSync {
    private const val BATCH = 500

    /**
     * Downloads the whole Movies (or Series) catalog and saves it. Blocking: call it from
     * Dispatchers.IO. It runs at background thread priority, reads the list as it arrives, stops
     * when [context] is cancelled (keeping the saved catalog as it was), and waits while [gate] is
     * paused. [progress] is called at most twice a second, plus at each new step.
     */
    fun run(
        context: CoroutineContext,
        http: OkHttpClient,
        client: XtreamClient,
        p: Playlist,
        kind: VodKind,
        store: VodStore,
        gate: VodPauseGate,
        progress: (VodProgress) -> Unit,
    ): Int {
        val oldPriority = Process.getThreadPriority(Process.myTid())
        Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
        try {
            var prog = VodProgress(kind, VodProgress.Step.CATEGORIES, expectedItems = store.summary(kind)?.count?.takeIf { it > 0 })
            var lastReport = 0L
            fun report(force: Boolean = false) {
                val now = System.currentTimeMillis()
                if (force || now - lastReport >= 500) {
                    lastReport = now
                    progress(prog)
                }
            }
            fun breathe() {
                context.ensureActive()
                if (gate.isPaused) {
                    prog = prog.copy(paused = true); report(true)
                    while (gate.isPaused) {
                        context.ensureActive()
                        Thread.sleep(250)
                    }
                    prog = prog.copy(paused = false); report(true)
                }
            }

            report(true)
            val cats = client.parseCategories(client.getBlocking(client.apiUrlFor(p, kind.categoriesAction)))
            store.saveCategories(kind, cats)
            prog = prog.copy(categories = cats.size, step = VodProgress.Step.DOWNLOADING)
            report(true)
            breathe()

            val req = Request.Builder().url(client.apiUrlFor(p, kind.listAction)).header("User-Agent", USER_AGENT).build()
            val count = http.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) throw IOException("Server returned HTTP ${resp.code}")
                val body = resp.body ?: throw IOException("Empty response from server")
                val input = CountingStream(body.byteStream()) { n ->
                    if (prog.step == VodProgress.Step.DOWNLOADING || prog.step == VodProgress.Step.READING) {
                        prog = prog.copy(bytes = n); report()
                    }
                }
                var ok = true
                val saved = store.replaceAll(kind) { add ->
                    var n = 0
                    ok = VodParser.readItems(input, kind) { item ->
                        add(item)
                        n++
                        if (n == 1) { prog = prog.copy(step = VodProgress.Step.READING); report(true) }
                        if (n % BATCH == 0) {
                            prog = prog.copy(items = n); report()
                            breathe()
                            Thread.yield()
                        }
                    }
                    if (!ok) throw IOException("The provider didn't send a list of titles")
                    prog = prog.copy(items = n, step = VodProgress.Step.SAVING); report(true)
                    context.ensureActive()
                }
                saved
            }
            prog = prog.copy(items = count, expectedItems = count, step = VodProgress.Step.DONE)
            report(true)
            return count
        } finally {
            Process.setThreadPriority(oldPriority)
        }
    }
}
