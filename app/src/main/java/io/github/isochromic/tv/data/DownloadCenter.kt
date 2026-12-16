package io.github.isochromic.tv.data

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Environment
import android.os.IBinder
import android.os.Process
import android.os.StatFs
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.TimeUnit

/**
 * Keeps the list of downloads and runs them one at a time in [DownloadService] (a foreground service,
 * so they carry on when Kroma is in the background on a tablet). Files go in the app's own folder on
 * this device or on the SD card (Settings > Downloads), under "KromaDownloads/<playlistId>/".
 * The list is saved in the app's private files (downloads.json), and so is the queue of watch updates
 * made while offline (pending.json).
 */
object DownloadCenter {
    private const val FOLDER = "KromaDownloads"
    private val lock = Any()
    private lateinit var appContext: Context

    var records by mutableStateOf<List<DownloadRecord>>(emptyList())
        private set
    var pending by mutableStateOf<List<PendingWatchUpdate>>(emptyList())
        private set

    private var loaded = false

    fun load(context: Context) {
        synchronized(lock) {
            if (loaded) return
            appContext = context.applicationContext
            val list = DownloadRecord.listFromJson(file("downloads.json").takeIf { it.exists() }?.readText())
            // A download that was running when the app stopped starts again.
            records = list.map { if (it.state == DownloadState.DOWNLOADING) it.copy(state = DownloadState.QUEUED) else it }
            pending = PendingWatchUpdate.listFromJson(file("pending.json").takeIf { it.exists() }?.readText())
            loaded = true
        }
    }

    private fun file(name: String) = File(appContext.filesDir, name)

    private fun write(name: String, text: String) {
        val f = file(name)
        val tmp = File(f.path + ".tmp")
        tmp.writeText(text)
        tmp.renameTo(f)
    }

    // Nothing is written before the saved list was read (it would wipe it).
    private fun saveRecords() { if (loaded) runCatching { write("downloads.json", DownloadRecord.listToJson(records)) } }
    private fun savePending() { if (loaded) runCatching { write("pending.json", PendingWatchUpdate.listToJson(pending)) } }

    // ---- Storage ----

    data class Storage(val label: String, val root: File, val freeBytes: Long, val removable: Boolean)

    /** This device, plus the SD card when one is in. */
    fun storages(context: Context): List<Storage> =
        context.getExternalFilesDirs(null).filterNotNull().mapIndexedNotNull { i, dir ->
            val removable = runCatching { Environment.isExternalStorageRemovable(dir) }.getOrDefault(i > 0)
            val root = File(dir, FOLDER)
            val free = runCatching { StatFs(dir.path).availableBytes }.getOrDefault(0L)
            Storage(if (removable) "SD card" else "This device", root, free, removable)
        }.ifEmpty { listOf(Storage("This device", File(context.filesDir, FOLDER), 0L, false)) }

    /** Where new downloads go: the saved choice if that storage is still there, else this device. */
    fun currentStorage(context: Context, prefs: Prefs): Storage {
        val all = storages(context)
        val want = prefs.string("download_root")
        return all.firstOrNull { it.root.path == want } ?: all.first()
    }

    fun usedBytes(): Long = records.sumOf { if (it.state == DownloadState.DONE) it.file.length() else it.bytesWritten }

    // ---- The list ----

    fun record(playlistId: String, itemId: String): DownloadRecord? =
        records.firstOrNull { it.playlistId == playlistId && it.itemId == itemId }

    /** The finished file for a movie or episode, if it's here. */
    fun localFile(playlistId: String, itemId: String): File? {
        val r = record(playlistId, itemId) ?: return null
        if (r.state != DownloadState.DONE) return null
        return r.file.takeIf { it.exists() }
    }

    fun update(id: String, f: (DownloadRecord) -> DownloadRecord, save: Boolean = true) {
        synchronized(lock) {
            records = records.map { if (it.id == id) f(it) else it }
            if (save) saveRecords()
        }
    }

    fun enqueue(context: Context, r: DownloadRecord) {
        synchronized(lock) {
            records.firstOrNull { it.id == r.id }?.let { old -> deleteFiles(old) }
            records = records.filterNot { it.id == r.id } + r
            saveRecords()
        }
        kick(context)
    }

    /** Several at once (a whole season): saved once, then the service downloads them one by one. */
    fun enqueueAll(context: Context, list: List<DownloadRecord>) {
        if (list.isEmpty()) return
        synchronized(lock) {
            val ids = list.map { it.id }.toSet()
            records.filter { it.id in ids }.forEach { deleteFiles(it) }
            records = records.filterNot { it.id in ids } + list
            saveRecords()
        }
        kick(context)
    }

    fun pause(id: String) = update(id, { if (it.state == DownloadState.DONE) it else it.copy(state = DownloadState.PAUSED) })

    fun resume(context: Context, id: String, freshUrl: String? = null) {
        update(id, { it.copy(state = DownloadState.QUEUED, error = null, url = freshUrl ?: it.url) })
        kick(context)
    }

    fun remove(id: String) {
        synchronized(lock) {
            records.firstOrNull { it.id == id }?.let { deleteFiles(it) }
            records = records.filterNot { it.id == id }
            saveRecords()
        }
    }

    fun removeAll(playlistId: String? = null) {
        synchronized(lock) {
            val (gone, keep) = records.partition { playlistId == null || it.playlistId == playlistId }
            gone.forEach { deleteFiles(it) }
            records = keep
            saveRecords()
            if (playlistId != null) {
                pending = pending.filterNot { it.playlistId == playlistId }
                savePending()
            }
        }
    }

    private fun deleteFiles(r: DownloadRecord) {
        runCatching { r.file.delete() }
        runCatching { File(r.file.path + ".part").delete() }
    }

    /** Starts the download service if something is waiting. */
    fun kick(context: Context) {
        if (records.none { it.state == DownloadState.QUEUED }) return
        val i = Intent(context, DownloadService::class.java)
        runCatching {
            if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(i) else context.startService(i)
        }
    }

    // ---- Offline watch updates ----

    fun addPending(u: PendingWatchUpdate) {
        synchronized(lock) {
            pending = PendingWatchUpdate.merge(pending, u)
            savePending()
        }
    }

    fun dropPending(u: PendingWatchUpdate) {
        synchronized(lock) {
            pending = pending.filterNot { it.playlistId == u.playlistId && it.itemId == u.itemId && it.atMs <= u.atMs }
            savePending()
        }
    }

    // ---- For the service ----

    fun onWifi(context: Context): Boolean {
        val cm = context.getSystemService(ConnectivityManager::class.java) ?: return true
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ||
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
    }

    fun online(context: Context): Boolean {
        val cm = context.getSystemService(ConnectivityManager::class.java) ?: return true
        return cm.getNetworkCapabilities(cm.activeNetwork)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
    }

    internal fun nextJob(context: Context): DownloadRecord? = synchronized(lock) {
        val wifi = onWifi(context)
        val next = records.firstOrNull { it.state == DownloadState.QUEUED && (!it.wifiOnly || wifi) } ?: return null
        records = records.map { if (it.id == next.id) it.copy(state = DownloadState.DOWNLOADING, error = null) else it }
        saveRecords()
        records.first { it.id == next.id }
    }

    internal fun isRunning(id: String) = records.firstOrNull { it.id == id }?.state == DownloadState.DOWNLOADING

    /** Queued titles that wait for Wi-Fi (shown as "Waiting for Wi-Fi"). */
    fun waitingForWifi(context: Context): Boolean =
        records.any { it.state == DownloadState.QUEUED && it.wifiOnly } && !onWifi(context)
}

/** Runs the queued downloads, one at a time, while showing a notification. */
class DownloadService : Service() {
    @Volatile private var worker: Thread? = null

    private val http by lazy {
        OkHttpClient.Builder()
            .connectTimeout(20, TimeUnit.SECONDS)
            // A converted copy can pause while the server catches up.
            .readTimeout(90, TimeUnit.SECONDS)
            .followRedirects(true)
            .build()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        DownloadCenter.load(this)
        goForeground("Getting ready to download…")
        synchronized(this) {
            if (worker?.isAlive != true) {
                worker = Thread({ runQueue() }, "kroma-downloads").also { it.start() }
            }
        }
        return START_NOT_STICKY
    }

    private fun goForeground(text: String) {
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Downloads", NotificationManager.IMPORTANCE_LOW))
        }
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val pi = launch?.let {
            android.app.PendingIntent.getActivity(this, 0, it, android.app.PendingIntent.FLAG_IMMUTABLE)
        }
        val n: Notification = (if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL) else @Suppress("DEPRECATION") Notification.Builder(this))
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("Kroma downloads")
            .setContentText(text)
            .setOngoing(true)
            .apply { if (pi != null) setContentIntent(pi) }
            .build()
        runCatching {
            if (Build.VERSION.SDK_INT >= 29) startForeground(NOTE_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            else startForeground(NOTE_ID, n)
        }
    }

    private fun runQueue() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
        try {
            while (true) {
                val job = DownloadCenter.nextJob(this) ?: break
                goForeground(job.displayName)
                if (!download(job)) break // no network: wait until Kroma or Downloads is opened again
            }
        } finally {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    /** False when the network went away (the queue stops). */
    private fun download(r: DownloadRecord): Boolean {
        val target = r.file
        val part = File(target.path + ".part")
        try {
            target.parentFile?.mkdirs()
            // Only the original file can continue where it stopped; a converted copy is made afresh.
            val canResume = r.quality == DownloadQuality.ORIGINAL
            var have = if (canResume && part.exists()) part.length() else 0L
            if (!canResume) part.delete()
            val req = Request.Builder().url(r.url).header("User-Agent", USER_AGENT)
                .apply { if (have > 0) header("Range", "bytes=$have-") }
                .build()
            http.newCall(req).execute().use { resp ->
                if (resp.code == 401) throw IOException("The server signed Kroma out")
                if (!resp.isSuccessful) throw IOException("Server returned HTTP ${resp.code}")
                if (resp.code != 206) have = 0
                val body = resp.body ?: throw IOException("Empty download")
                val len = body.contentLength().takeIf { it > 0 }
                if (len != null && r.quality == DownloadQuality.ORIGINAL) {
                    DownloadCenter.update(r.id, { it.copy(bytesExpected = have + len) }, save = false)
                }
                var written = have
                var lastUi = 0L
                var lastSave = System.currentTimeMillis()
                FileOutputStream(part, have > 0).use { out ->
                    body.byteStream().use { input ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            out.write(buf, 0, n)
                            written += n
                            val now = System.currentTimeMillis()
                            if (now - lastUi >= 500) {
                                lastUi = now
                                if (!DownloadCenter.isRunning(r.id)) return true // paused or removed
                                val save = now - lastSave > 5000
                                if (save) lastSave = now
                                val w = written
                                DownloadCenter.update(r.id, { it.copy(bytesWritten = w) }, save = save)
                            }
                        }
                    }
                }
                if (!DownloadCenter.isRunning(r.id)) return true
                target.delete()
                if (!part.renameTo(target)) throw IOException("Couldn't save the file")
                val w = written
                DownloadCenter.update(r.id, {
                    it.copy(state = DownloadState.DONE, bytesWritten = w, bytesExpected = w, finishedMs = System.currentTimeMillis())
                })
            }
            return true
        } catch (e: Exception) {
            if (!DownloadCenter.isRunning(r.id)) return true
            val wifiGone = r.wifiOnly && !DownloadCenter.onWifi(this)
            val offline = !DownloadCenter.online(this)
            DownloadCenter.update(r.id, {
                if (wifiGone || offline) it.copy(state = DownloadState.QUEUED, error = null)
                else it.copy(state = DownloadState.FAILED, error = e.message ?: "Download failed")
            })
            return !(wifiGone || offline)
        }
    }

    companion object {
        private const val CHANNEL = "downloads"
        private const val NOTE_ID = 4711
    }
}
