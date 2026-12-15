package io.github.isochromic.tv.data

import android.graphics.Bitmap
import android.graphics.Color
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * "Import from phone": a tiny receiver on the home network that the Kroma iPhone/Mac app sends
 * saved playlists to. Nothing goes through the internet.
 *
 * How it stays private: the TV shows a one-time code (in the QR code and as text). The phone
 * encrypts what it sends with a key made from that code (AES-GCM, key = SHA-256 of the code), so
 * the code itself never travels over the network and only someone who can see the TV screen can
 * send anything in. After [MAX_BAD_TRIES] wrong codes the receiver stops.
 *
 * Same rules as `ios/OrkaCore/.../TVTransfer.swift`: change both together.
 */
object PhoneImport {
    const val PREFERRED_PORT = 47823
    const val MAX_BAD_TRIES = 5
    // No 0/O/1/I, so the code is easy to read off a TV and type on a Mac.
    private const val ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"

    fun newCode(): String {
        val rnd = SecureRandom()
        return buildString { repeat(10) { append(ALPHABET[rnd.nextInt(ALPHABET.length)]) } }
    }

    /** "abcde-fghjk " → "ABCDEFGHJK" */
    fun normalizeCode(code: String): String = code.uppercase().filter { it in 'A'..'Z' || it in '0'..'9' }

    /** How the code is shown on screen: ABCDE-FGHJK */
    fun displayCode(code: String): String = if (code.length == 10) code.take(5) + "-" + code.drop(5) else code

    fun link(address: String, code: String): String = "kroma://import?host=$address&code=$code"

    /** Opens what the phone sent: 12-byte nonce, then the encrypted text and its 16-byte tag. */
    fun open(sealed: ByteArray, code: String): ByteArray? = runCatching {
        if (sealed.size < 12 + 16) return null
        val key = MessageDigest.getInstance("SHA-256").digest(normalizeCode(code).toByteArray(Charsets.UTF_8))
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, sealed, 0, 12))
        cipher.doFinal(sealed, 12, sealed.size - 12)
    }.getOrNull()

    /** The TV's address on the home network (Wi-Fi or Ethernet), or null when it isn't connected. */
    fun localAddress(): String? = runCatching {
        val candidates = NetworkInterface.getNetworkInterfaces().toList()
            .filter { it.isUp && !it.isLoopback && !it.isVirtual }
            .flatMap { nic -> nic.inetAddresses.toList().filterIsInstance<Inet4Address>().map { nic.name to it } }
            .filter { (_, a) -> a.isSiteLocalAddress && !a.isLoopbackAddress }
        // Prefer Ethernet / Wi-Fi over anything else (VPNs, hotspots).
        val best = candidates.firstOrNull { (n, _) -> n.startsWith("eth") }
            ?: candidates.firstOrNull { (n, _) -> n.startsWith("wlan") }
            ?: candidates.firstOrNull()
        best?.second?.hostAddress
    }.getOrNull()

    /** A QR code as a small black-on-white bitmap (one pixel per square; scale it up without smoothing). */
    fun qrBitmap(text: String): Bitmap {
        val hints = mapOf(EncodeHintType.MARGIN to 2, EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M)
        val m = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0, hints)
        val pixels = IntArray(m.width * m.height) { i -> if (m.get(i % m.width, i / m.width)) Color.BLACK else Color.WHITE }
        return Bitmap.createBitmap(pixels, m.width, m.height, Bitmap.Config.ARGB_8888)
    }

    /** Reads what the phone sent. Everything besides the playlists is optional (older phones send only those). */
    fun parse(json: String): Incoming {
        val o = JSONObject(json)
        val from = o.optString("from").ifBlank { "your phone" }
        val arr = o.optJSONArray("playlists") ?: JSONArray()
        val list = (0 until arr.length()).mapNotNull { i ->
            val p = arr.optJSONObject(i) ?: return@mapNotNull null
            val kind = when (p.optString("kind")) {
                Playlist.KIND_M3U -> Playlist.KIND_M3U
                Playlist.KIND_JELLYFIN -> Playlist.KIND_JELLYFIN
                else -> Playlist.KIND_XTREAM
            }
            val server = p.optString("server").trim().trimEnd('/')
            if (server.isEmpty()) return@mapNotNull null
            if (kind == Playlist.KIND_JELLYFIN) {
                // The phone's own sign-in, used once to approve a Quick Connect sign-in for this TV, never saved.
                val uid = p.optString("jellyfinUserId").trim()
                val token = p.optString("jellyfinToken").trim()
                if (uid.isEmpty() || token.isEmpty()) return@mapNotNull null
                return@mapNotNull IncomingPlaylist(
                    playlist = Playlist(id = "", name = p.optString("name").trim(), server = server,
                        username = p.optString("username").trim(), password = "", kind = kind),
                    favorites = null, hiddenGroups = null, featuredGroups = null,
                    phoneLogin = JellyfinLogin(uid, token, null, p.optString("jellyfinServerId").trim().ifEmpty { null }),
                )
            }
            if (kind == Playlist.KIND_XTREAM && (p.optString("username").isBlank() || p.optString("password").isBlank())) {
                return@mapNotNull null
            }
            IncomingPlaylist(
                playlist = Playlist(
                    id = "",
                    name = p.optString("name").trim(),
                    server = server,
                    username = if (kind == Playlist.KIND_M3U) "" else p.optString("username").trim(),
                    password = if (kind == Playlist.KIND_M3U) "" else p.optString("password").trim(),
                    kind = kind,
                    epgUrl = p.optString("epgUrl").trim().takeIf { it.isNotEmpty() },
                ),
                favorites = p.stringsOrNull("favorites"),
                hiddenGroups = p.stringsOrNull("hiddenGroups"),
                featuredGroups = p.stringsOrNull("featuredGroups"),
            )
        }
        return Incoming(
            from = from,
            playlists = list,
            teams = o.stringsOrNull("teams"),
            showScores = if (o.has("showScores") && !o.isNull("showScores")) o.optBoolean("showScores") else null,
            accent = o.optString("accent").takeIf { it.isNotBlank() && !o.isNull("accent") },
        )
    }

    private fun JSONObject.stringsOrNull(key: String): List<String>? {
        if (!has(key) || isNull(key)) return null
        val a = optJSONArray(key) ?: return null
        return (0 until a.length()).mapNotNull { i -> a.optString(i).takeIf { it.isNotEmpty() } }
    }
}

/** A playlist from the phone, with its favorites (stream ids, in order) and channel group choices. */
data class IncomingPlaylist(
    val playlist: Playlist,
    val favorites: List<String>?,
    val hiddenGroups: List<String>?,
    val featuredGroups: List<String>?,
    /** Jellyfin only: the phone's sign-in, to approve the TV's own (see JellyfinClient.signInWithPhone). */
    val phoneLogin: JellyfinLogin? = null,
)

/** Everything one send carries. Null = the phone didn't send it (leave the TV's own as it is). */
data class Incoming(
    val from: String,
    val playlists: List<IncomingPlaylist>,
    val teams: List<String>?,
    val showScores: Boolean?,
    val accent: String?,
)

/** What changed on the TV, shown on both screens. */
data class ImportResult(
    val added: Int = 0,
    val updated: Int = 0,
    val favorites: Int = 0,
    val teams: Int = 0,
    val groups: Int = 0,
    val settings: Boolean = false,
    /** Things that couldn't be brought over, one sentence each ("Home server: Quick Connect is off…"). */
    val problems: List<String> = emptyList(),
) {
    fun summary(): String {
        fun n(count: Int, one: String) = "$count $one" + if (count == 1) "" else "s"
        val parts = buildList {
            if (added > 0) add(n(added, "new playlist"))
            if (updated > 0) add(n(updated, "updated playlist"))
            if (favorites > 0) add(n(favorites, "new favorite"))
            if (teams > 0) add(n(teams, "new team"))
            if (groups > 0) add("channel groups for " + n(groups, "playlist"))
            if (settings) add("settings")
        }
        return when (parts.size) {
            0 -> ""
            1 -> parts[0]
            else -> parts.dropLast(1).joinToString(", ") + " and " + parts.last()
        }
    }

    fun toJson(): JSONObject = JSONObject().put("ok", true).put("added", added).put("updated", updated)
        .put("favorites", favorites).put("teams", teams).put("groups", groups).put("settings", settings)
        .put("problems", org.json.JSONArray(problems))
}

/**
 * The receiver itself: a minimal HTTP server with one endpoint, `POST /import`.
 * [onImport] runs for each good delivery and says what changed.
 */
class PhoneImportReceiver(
    private val scope: CoroutineScope,
    private val onImport: suspend (Incoming) -> ImportResult,
    private val onEvent: (Event) -> Unit,
) {
    sealed class Event {
        data class Received(val from: String, val result: ImportResult) : Event()
        object WrongCode : Event()
        object Stopped : Event()
    }

    val code: String = PhoneImport.newCode()
    var port: Int = 0
        private set
    private var server: ServerSocket? = null
    private var job: Job? = null
    private var badTries = 0

    /** Starts listening; returns false if no port could be opened. */
    fun start(): Boolean {
        val s = runCatching { ServerSocket().apply { reuseAddress = true; bind(InetSocketAddress(PhoneImport.PREFERRED_PORT)) } }
            .recoverCatching { ServerSocket(0) }
            .getOrNull() ?: return false
        server = s
        port = s.localPort
        job = scope.launch(Dispatchers.IO) {
            while (isActive && !s.isClosed) {
                val socket = runCatching { s.accept() }.getOrNull() ?: break
                launch { runCatching { socket.use { handle(it) } } }
            }
        }
        return true
    }

    fun stop() {
        runCatching { server?.close() }
        server = null
        job?.cancel()
        job = null
    }

    private suspend fun handle(socket: Socket) {
        socket.soTimeout = 15_000
        val input = BufferedInputStream(socket.getInputStream())
        val requestLine = readLine(input) ?: return
        var length = 0
        while (true) {
            val h = readLine(input) ?: return
            if (h.isEmpty()) break
            val i = h.indexOf(':')
            if (i > 0 && h.substring(0, i).trim().equals("Content-Length", ignoreCase = true)) {
                length = h.substring(i + 1).trim().toIntOrNull() ?: 0
            }
        }
        val parts = requestLine.split(' ')
        val method = parts.getOrNull(0) ?: ""
        val path = parts.getOrNull(1)?.substringBefore('?') ?: ""
        when {
            method == "GET" && path == "/kroma" -> respond(socket, 200, """{"app":"kroma","v":1}""")
            method == "POST" && path == "/import" -> {
                if (length <= 0 || length > MAX_BODY_SIZE) return respond(socket, 413, """{"error":"too_big"}""")
                val body = ByteArray(length)
                var read = 0
                while (read < length) {
                    val n = input.read(body, read, length - read)
                    if (n < 0) return
                    read += n
                }
                val plain = PhoneImport.open(body, code)
                if (plain == null) {
                    badTries++
                    onEvent(Event.WrongCode)
                    if (badTries >= PhoneImport.MAX_BAD_TRIES) {
                        respond(socket, 403, """{"error":"too_many_tries"}""")
                        stop()
                        onEvent(Event.Stopped)
                    } else {
                        respond(socket, 403, """{"error":"wrong_code"}""")
                    }
                    return
                }
                val incoming = runCatching { PhoneImport.parse(String(plain, Charsets.UTF_8)) }
                    .getOrElse { return respond(socket, 400, """{"error":"bad_data"}""") }
                val result = onImport(incoming)
                onEvent(Event.Received(incoming.from, result))
                respond(socket, 200, result.toJson().toString())
            }
            else -> respond(socket, 404, """{"error":"not_found"}""")
        }
    }

    private fun respond(socket: Socket, status: Int, json: String) {
        val body = json.toByteArray(Charsets.UTF_8)
        val reason = when (status) { 200 -> "OK"; 400 -> "Bad Request"; 403 -> "Forbidden"; 413 -> "Too Large"; else -> "Not Found" }
        val head = "HTTP/1.1 $status $reason\r\nContent-Type: application/json\r\nContent-Length: ${body.size}\r\nConnection: close\r\n\r\n"
        val out = socket.getOutputStream()
        out.write(head.toByteArray(Charsets.US_ASCII))
        out.write(body)
        out.flush()
    }

    /** Reads one header line (up to CRLF). Null at end of stream or if a line is absurdly long. */
    private fun readLine(input: InputStream): String? {
        val buf = ByteArrayOutputStream()
        while (true) {
            val b = input.read()
            if (b < 0) return if (buf.size() == 0) null else buf.toString("US-ASCII")
            if (b == '\n'.code) return buf.toString("US-ASCII").trimEnd('\r')
            if (buf.size() > 8192) return null
            buf.write(b)
        }
    }

    private companion object {
        const val MAX_BODY_SIZE = 512 * 1024
    }
}
