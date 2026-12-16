package io.github.isochromic.tv.data

import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import org.json.JSONArray
import org.json.JSONObject

// Offline downloads from a Jellyfin server (the kids' tablets in the car; works on the TV too).
// Plain rules, same as the iPhone app's OrkaCore/Downloads.swift: quality presets, the server address
// for each, file names, the saved record, and the queue of watch updates made while offline.

/** What the user picks in the Download picker. */
enum class DownloadQuality(
    val key: String,
    val title: String,
    val shortTitle: String,
    val maxWidth: Int?,
    val maxHeight: Int?,
    /** Video bits per second (null = original). */
    val videoBitrate: Int?,
) {
    /** The file exactly as it is on the server. */
    ORIGINAL("original", "Original", "Original", null, null, null),
    /** The server converts it: H.264 + AAC stereo in MP4, at most this size and bitrate. */
    HIGH("high", "High · 1080p", "1080p", 1920, 1080, 8_000_000),
    MEDIUM("medium", "Medium · 720p", "720p", 1280, 720, 4_000_000),
    SMALL("small", "Small · 480p", "480p", 854, 480, 1_500_000);

    val audioBitrate: Int get() = if (this == HIGH) 192_000 else 128_000

    /** About how big the file will be. The original's real size comes from the server instead. */
    fun estimatedBytes(durationSec: Double): Long? {
        val v = videoBitrate ?: return null
        if (durationSec <= 0) return null
        return ((v + audioBitrate).toDouble() * durationSec / 8).toLong()
    }

    companion object {
        fun of(key: String?) = values().firstOrNull { it.key == key } ?: ORIGINAL
    }
}

enum class DownloadState(val key: String) {
    QUEUED("queued"), DOWNLOADING("downloading"), PAUSED("paused"), FAILED("failed"), DONE("done");

    companion object {
        fun of(key: String?) = values().firstOrNull { it.key == key } ?: QUEUED
    }
}

/** One downloaded (or downloading) movie or episode. Saved as JSON in the app's files. */
data class DownloadRecord(
    val playlistId: String,
    /** The Jellyfin id of the movie or episode (what the file is). */
    val itemId: String,
    /** The movie, or the show an episode belongs to. */
    val item: VodItem,
    val episode: Episode?,
    val quality: DownloadQuality,
    /** The storage folder it was saved under (this device or the SD card); absolute path. */
    val root: String,
    /** Inside [root]: "<playlistId>/<file>". */
    val path: String,
    val state: DownloadState = DownloadState.QUEUED,
    val bytesWritten: Long = 0,
    /** The server's size (original) or an estimate (converted; the server can't know it ahead). */
    val bytesExpected: Long? = null,
    /** Seconds. */
    val duration: Double? = null,
    val wifiOnly: Boolean = true,
    val addedMs: Long = System.currentTimeMillis(),
    val finishedMs: Long? = null,
    val error: String? = null,
    /** Where to download from (holds the sign-in key; kept in the app's private files only). */
    val url: String = "",
) {
    val id: String get() = DownloadRules.recordId(playlistId, itemId)

    /** 0..1 when the size is known. */
    val fraction: Float?
        get() {
            val e = bytesExpected ?: return null
            if (e <= 0) return null
            return (bytesWritten.toFloat() / e).coerceAtMost(1f)
        }

    /** The player's stream id for this file (same as when streaming, so resume points are shared). */
    val streamId: String get() = if (episode != null) "vod.e.${episode.id}" else "vod.m.${item.itemId}"

    /** "Puffin Rock · S2 E6" or the movie's name. */
    val displayName: String get() = episode?.let { "${item.name} · S${it.season} E${it.number}" } ?: item.name

    val file: java.io.File get() = java.io.File(root, path)

    fun toJson(): JSONObject = JSONObject()
        .put("playlistId", playlistId).put("itemId", itemId)
        .put("item", VodJson.item(item)).putOpt("episode", episode?.let { VodJson.episode(it) })
        .put("quality", quality.key).put("root", root).put("path", path).put("state", state.key)
        .put("written", bytesWritten).putOpt("expected", bytesExpected).putOpt("duration", duration)
        .put("wifiOnly", wifiOnly).put("added", addedMs).putOpt("finished", finishedMs)
        .putOpt("error", error).put("url", url)

    companion object {
        fun fromJson(o: JSONObject): DownloadRecord? {
            val item = o.optJSONObject("item")?.let { VodJson.item(it) } ?: return null
            return DownloadRecord(
                playlistId = o.str("playlistId") ?: return null,
                itemId = o.str("itemId") ?: return null,
                item = item,
                episode = o.optJSONObject("episode")?.let { VodJson.episode(it) },
                quality = DownloadQuality.of(o.str("quality")),
                root = o.str("root") ?: return null,
                path = o.str("path") ?: return null,
                state = DownloadState.of(o.str("state")),
                bytesWritten = o.optLong("written"),
                bytesExpected = if (o.has("expected")) o.optLong("expected") else null,
                duration = if (o.has("duration")) o.optDouble("duration") else null,
                wifiOnly = o.optBoolean("wifiOnly", true),
                addedMs = o.optLong("added"),
                finishedMs = if (o.has("finished")) o.optLong("finished") else null,
                error = o.str("error"),
                url = o.optString("url"),
            )
        }

        fun listToJson(list: List<DownloadRecord>): String = JSONArray().apply { list.forEach { put(it.toJson()) } }.toString()

        fun listFromJson(raw: String?): List<DownloadRecord> {
            val arr = runCatching { JSONArray(raw ?: "[]") }.getOrNull() ?: return emptyList()
            return (0 until arr.length()).mapNotNull { arr.optJSONObject(it)?.let(::fromJson) }
        }
    }
}

object DownloadRules {
    fun recordId(playlistId: String, itemId: String) = "$playlistId:$itemId"

    /** The file's extension: the original keeps its own (mkv, mp4...), converted copies are MP4. */
    fun fileExtension(quality: DownloadQuality, container: String?): String {
        if (quality != DownloadQuality.ORIGINAL) return "mp4"
        return JellyfinClient.cleanExt(container).ifEmpty { "mp4" }
    }

    /** "<itemId>-<quality>.<ext>": the id keeps it unique; the quality and type show what it is. */
    fun fileName(itemId: String, quality: DownloadQuality, container: String?): String {
        val safe = itemId.filter { it.isLetterOrDigit() || it == '-' || it == '_' }.ifEmpty { "item" }
        return "$safe-${quality.key}.${fileExtension(quality, container)}"
    }

    /**
     * Where to download from. Original = the file as is (`static=true`); the rest = the server converts
     * it while sending (progressive MP4, H.264 + AAC stereo), so its size isn't known ahead.
     */
    fun url(p: Playlist, itemId: String, container: String?, quality: DownloadQuality, deviceId: String): String? {
        val login = p.jellyfin ?: return null
        val q = sortedMapOf("MediaSourceId" to itemId, "api_key" to login.token, "DeviceId" to deviceId)
        val path: String
        if (quality == DownloadQuality.ORIGINAL) {
            q["static"] = "true"
            path = "/Videos/$itemId/stream.${fileExtension(quality, container)}"
        } else {
            q["static"] = "false"
            q["Container"] = "mp4"
            q["VideoCodec"] = "h264"
            q["AudioCodec"] = "aac"
            q["MaxAudioChannels"] = "2"
            q["AudioBitRate"] = "${quality.audioBitrate}"
            quality.videoBitrate?.let { q["VideoBitRate"] = "$it" }
            quality.maxWidth?.let { q["MaxWidth"] = "$it" }
            quality.maxHeight?.let { q["MaxHeight"] = "$it" }
            path = "/Videos/$itemId/stream.mp4"
        }
        val base = (p.server + path).toHttpUrlOrNull() ?: return null
        return base.newBuilder().apply { q.forEach { (k, v) -> addQueryParameter(k, v) } }.build().toString()
    }

    /**
     * Converted copies are only offered when they're smaller than the original (a 720p file can't be
     * made better by converting it to "1080p").
     */
    fun offered(originalHeight: Int?, originalBitrate: Int?): List<DownloadQuality> = DownloadQuality.values().filter { q ->
        val h = q.maxHeight ?: return@filter true
        if (originalHeight != null && originalHeight > 0 && originalHeight < h && q != DownloadQuality.SMALL) return@filter false
        val v = q.videoBitrate
        if (originalBitrate != null && originalBitrate > 0 && v != null && originalBitrate <= v && q != DownloadQuality.SMALL) return@filter false
        true
    }
}

/**
 * "Download season": every episode of a season at one quality (Alex, Dec 2026; the kids' tablets in the
 * car). Same rules as the iPhone's `SeasonDownload` in OrkaCore/Downloads.swift.
 */
object SeasonDownload {
    /**
     * The episodes still to download, in order: ones already downloaded or downloading are left out, and
     * with [unwatchedOnly] so are watched ones.
     */
    fun pick(episodes: List<Episode>, alreadyIds: Set<String>, watchedIds: Set<String>, unwatchedOnly: Boolean): List<Episode> =
        episodes.distinctBy { it.id }
            .filter { it.id !in alreadyIds && !(unwatchedOnly && it.id in watchedIds) }
            .sortedBy { it.number }

    /** The qualities to offer: judged by the season's best file, so a mixed season still gets 1080p. */
    fun offered(infos: List<JellyfinMediaInfo?>): List<DownloadQuality> =
        DownloadRules.offered(infos.mapNotNull { it?.height }.maxOrNull(), infos.mapNotNull { it?.bitrate }.maxOrNull())

    /** One episode's size at [quality]: the real size for the original; a converted copy is never bigger than the file. */
    fun bytes(quality: DownloadQuality, info: JellyfinMediaInfo?, durationSec: Int?): Long? {
        if (quality == DownloadQuality.ORIGINAL) return info?.size
        val d = info?.duration ?: durationSec?.toDouble() ?: return null
        val est = quality.estimatedBytes(d) ?: return null
        val orig = info?.size
        return if (orig != null && orig > 0) minOf(est, orig) else est
    }

    /** All of them together, and whether some sizes were unknown (then it's "at least"). */
    fun total(quality: DownloadQuality, eps: List<Episode>, infos: Map<String, JellyfinMediaInfo?>): Pair<Long, Boolean> {
        var sum = 0L
        var unknown = false
        eps.forEach { e ->
            val b = bytes(quality, infos[e.id], e.durationSec)
            if (b == null) unknown = true else sum += b
        }
        return sum to unknown
    }
}

/**
 * A watch update (where a downloaded title was left, or that it was finished) that couldn't reach the
 * server; sent the next time the server answers. One per title: the newest wins.
 */
data class PendingWatchUpdate(
    val playlistId: String,
    val itemId: String,
    /** Seconds. */
    val position: Double,
    val played: Boolean,
    val atMs: Long = System.currentTimeMillis(),
) {
    /** Whether the server saw the title played later (on another device): then this update is dropped. */
    fun isOlderThanServer(lastPlayedMs: Long?): Boolean = lastPlayedMs != null && lastPlayedMs > atMs

    fun toJson(): JSONObject = JSONObject().put("playlistId", playlistId).put("itemId", itemId)
        .put("position", position).put("played", played).put("at", atMs)

    companion object {
        /** Adds one update to the queue, replacing an older one for the same title. */
        fun merge(list: List<PendingWatchUpdate>, new: PendingWatchUpdate): List<PendingWatchUpdate> {
            val old = list.firstOrNull { it.playlistId == new.playlistId && it.itemId == new.itemId }
            val out = list.filterNot { it.playlistId == new.playlistId && it.itemId == new.itemId }.toMutableList()
            out += if (old != null && old.atMs > new.atMs) old else new
            return out.sortedBy { it.atMs }
        }

        fun listToJson(list: List<PendingWatchUpdate>): String = JSONArray().apply { list.forEach { put(it.toJson()) } }.toString()

        fun listFromJson(raw: String?): List<PendingWatchUpdate> {
            val arr = runCatching { JSONArray(raw ?: "[]") }.getOrNull() ?: return emptyList()
            return (0 until arr.length()).mapNotNull { i ->
                val o = arr.optJSONObject(i) ?: return@mapNotNull null
                PendingWatchUpdate(
                    playlistId = o.str("playlistId") ?: return@mapNotNull null,
                    itemId = o.str("itemId") ?: return@mapNotNull null,
                    position = o.optDouble("position", 0.0),
                    played = o.optBoolean("played"),
                    atMs = o.optLong("at"),
                )
            }
        }
    }
}

/** Sizes for the Downloads screen ("18.4 GB", "730 MB"). */
object ByteText {
    fun string(bytes: Long): String {
        val gb = bytes / 1_000_000_000.0
        if (gb >= 1) return if (gb >= 10) "%.0f GB".format(gb) else "%.1f GB".format(gb)
        val mb = bytes / 1_000_000.0
        return if (mb >= 10) "${mb.toInt()} MB" else "%.1f MB".format(maxOf(0.0, mb))
    }
}
