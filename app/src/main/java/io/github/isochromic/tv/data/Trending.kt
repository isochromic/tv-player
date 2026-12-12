package io.github.isochromic.tv.data

import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate
import java.time.ZoneOffset
import java.time.temporal.IsoFields
import java.util.Random

// "Top this week" for Home's Movies and Shows slides. The provider only knows one fixed rating per
// title and when it was added, so what's popular this week comes from TMDB's trending list, kept to
// the titles the playlist actually has. Without a TMDB key (or offline) the slides use the playlist's
// highest-rated titles, reshuffled once a week. Same rules as iOS OrkaCore/Trending.swift.

data class TrendingTitle(
    val title: String,
    val originalTitle: String?,
    val year: Int?,
    /** TMDB's 0..10 average. */
    val rating: Double?,
    /** 0 = most trending. */
    val rank: Int,
    /** Wide picture (image.tmdb.org, 1280 wide) that fills the Spotlight. */
    val backdrop: String? = null,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("title", title); put("original", originalTitle ?: JSONObject.NULL)
        put("year", year ?: JSONObject.NULL); put("rating", rating ?: JSONObject.NULL); put("rank", rank)
        put("backdrop", backdrop ?: JSONObject.NULL)
    }

    companion object {
        fun fromJson(o: JSONObject) = TrendingTitle(
            o.optString("title"),
            o.optString("original").takeIf { !o.isNull("original") && it.isNotEmpty() },
            if (o.isNull("year")) null else o.optInt("year"),
            if (o.isNull("rating")) null else o.optDouble("rating"),
            o.optInt("rank"),
            o.optString("backdrop").takeIf { !o.isNull("backdrop") && it.isNotEmpty() },
        )
    }
}

object Tmdb {
    const val PAGES = 3
    const val IMAGE_BASE = "https://image.tmdb.org/t/p/w1280"

    /** Reads TMDB's weekly trending list (3 pages of 20). A v4 token goes in a header, a v3 key in the address. */
    fun fetchTrending(http: OkHttpClient, kind: VodKind, key: String): List<TrendingTitle> {
        val path = if (kind == VodKind.SERIES) "tv" else "movie"
        val bearer = key.startsWith("eyJ")
        val out = mutableListOf<TrendingTitle>()
        for (page in 1..PAGES) {
            val url = "https://api.themoviedb.org/3/trending/$path/week?page=$page" + if (bearer) "" else "&api_key=$key"
            val req = Request.Builder().url(url).header("Accept", "application/json")
                .apply { if (bearer) header("Authorization", "Bearer $key") }.build()
            http.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) {
                    if (page == 1) error("TMDB HTTP ${resp.code}")
                    return out
                }
                out += parseTrending(resp.body?.string().orEmpty(), kind, out.size)
            }
        }
        return out
    }

    fun parseTrending(json: String, kind: VodKind, startRank: Int = 0): List<TrendingTitle> {
        val results = runCatching { JSONObject(json).optJSONArray("results") }.getOrNull() ?: return emptyList()
        val tv = kind == VodKind.SERIES
        val out = mutableListOf<TrendingTitle>()
        for (i in 0 until results.length()) {
            val r = results.optJSONObject(i) ?: continue
            val title = r.optString(if (tv) "name" else "title")
            if (title.isEmpty()) continue
            val original = r.optString(if (tv) "original_name" else "original_title").takeIf { it.isNotEmpty() && it != title }
            val date = r.optString(if (tv) "first_air_date" else "release_date")
            val rating = if (r.has("vote_average") && !r.isNull("vote_average")) r.optDouble("vote_average") else null
            val backdrop = r.optString("backdrop_path").takeIf { it.startsWith("/") }?.let { IMAGE_BASE + it }
            out += TrendingTitle(title, original, date.take(4).toIntOrNull(), rating, startRank + out.size, backdrop)
        }
        return out
    }

    fun toJson(titles: List<TrendingTitle>): String = JSONArray().apply { titles.forEach { put(it.toJson()) } }.toString()

    fun fromJson(s: String?): List<TrendingTitle> = runCatching {
        val arr = JSONArray(s ?: return emptyList())
        (0 until arr.length()).map { TrendingTitle.fromJson(arr.getJSONObject(it)) }
    }.getOrDefault(emptyList())
}

object TitleMatch {
    private val noise = setOf(
        "4k", "uhd", "fhd", "hd", "sd", "hdr", "hevc", "h264", "h265", "x264", "x265", "1080p", "720p", "2160p",
        "multi", "sub", "subs", "dub", "dubbed", "vostfr", "vo", "vf", "nf", "amzn", "web", "webrip", "bluray",
    )
    private val brackets = Regex("[(\\[{][^)\\]}]*[)\\]}]")
    private val pipeTag = Regex("^\\s*\\|[^|]{1,8}\\|\\s*")
    private val shortTag = Regex("^\\s*[A-Z0-9]{1,4}([-|][A-Z0-9]{1,4})?\\s*[-:|]\\s+")
    private val yearRe = Regex("(19|20)\\d{2}")

    /** "EN - The Batman (2022) [4K]" -> "the batman". */
    fun key(raw: String): String {
        var s = raw.replace(brackets, " ")
        s = s.replace(pipeTag, "")
        s = s.replace(shortTag, "")
        val words = VodText.queryWords(s).filter { it !in noise }.toMutableList()
        val last = words.lastOrNull()
        if (last != null && last.length == 4 && words.size > 1 && (last.toIntOrNull() ?: 0) in 1900..2100) words.removeAt(words.lastIndex)
        return words.joinToString(" ")
    }

    fun yearInName(name: String): Int? = yearRe.findAll(name).lastOrNull()?.value?.toIntOrNull()

    fun matches(item: VodItem, t: TrendingTitle): Boolean {
        val k = key(item.name)
        if (k.isEmpty()) return false
        val hit = k == key(t.title) || (t.originalTitle?.let { k == key(it) } ?: false)
        if (!hit) return false
        val a = item.year ?: yearInName(item.name)
        val b = t.year
        return if (a != null && b != null) kotlin.math.abs(a - b) <= 1 else true
    }

    fun searchQuery(t: TrendingTitle): String = key(t.title).split(' ').filter { it.isNotEmpty() }.take(4).joinToString(" ")
}

object FeaturedPicker {
    /** The playlist's own titles that are trending, best rated first (TMDB's rating, then trending order). */
    fun trending(titles: List<TrendingTitle>, lookup: (String) -> List<VodItem>): List<VodItem> =
        trendingMatches(titles, lookup).map { it.first }

    /** Same, with the TMDB entry each title matched (for its backdrop and trending position). */
    fun trendingMatches(titles: List<TrendingTitle>, lookup: (String) -> List<VodItem>): List<Pair<VodItem, TrendingTitle>> {
        val picked = mutableListOf<Pair<VodItem, TrendingTitle>>()
        val seen = HashSet<String>()
        for (t in titles) {
            val q = TitleMatch.searchQuery(t)
            if (q.isEmpty()) continue
            val hits = lookup(q).filter { TitleMatch.matches(it, t) && it.key !in seen }
            val best = hits.firstOrNull { it.poster != null } ?: hits.firstOrNull() ?: continue
            seen += best.key
            picked += best to t
        }
        return picked.sortedWith(
            compareByDescending<Pair<VodItem, TrendingTitle>> { it.second.rating ?: it.first.rating ?: 0.0 }
                .thenBy { it.second.rank }
        )
    }

    /** The fallback order: the same all week, different next week. */
    fun weeklyShuffle(items: List<VodItem>, today: LocalDate = LocalDate.now(ZoneOffset.UTC)): List<VodItem> {
        val seed = today.get(IsoFields.WEEK_BASED_YEAR) * 100L + today.get(IsoFields.WEEK_OF_WEEK_BASED_YEAR)
        return items.shuffled(Random(seed))
    }
}
