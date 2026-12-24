package io.github.isochromic.tv

import io.github.isochromic.tv.ui.isTouchDevice
import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.lifecycle.AndroidViewModel
import io.github.isochromic.tv.ui.AppColors
import io.github.isochromic.tv.ui.AccentPresets
import androidx.lifecycle.viewModelScope
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import io.github.isochromic.tv.data.AccountInfo
import io.github.isochromic.tv.data.Category
import io.github.isochromic.tv.data.Channel
import io.github.isochromic.tv.data.FeaturedPicker
import io.github.isochromic.tv.data.Tmdb
import io.github.isochromic.tv.data.LiveData
import io.github.isochromic.tv.data.JellyfinLogin
import io.github.isochromic.tv.data.JellyfinFolder
import io.github.isochromic.tv.data.JellyfinFolderPage
import io.github.isochromic.tv.data.JellyfinFolderSort
import io.github.isochromic.tv.data.JellyfinMediaLibrary
import io.github.isochromic.tv.data.Playlist
import io.github.isochromic.tv.data.Prefs
import io.github.isochromic.tv.data.PhoneImport
import io.github.isochromic.tv.data.PhoneImportReceiver
import io.github.isochromic.tv.data.Incoming
import io.github.isochromic.tv.data.ImportResult
import io.github.isochromic.tv.data.Repository
import io.github.isochromic.tv.data.XtreamClient
import io.github.isochromic.tv.data.ChannelMatcher
import io.github.isochromic.tv.data.ChannelSearch
import io.github.isochromic.tv.data.Xmltv
import io.github.isochromic.tv.data.VodKind
import io.github.isochromic.tv.data.VodPauseGate
import io.github.isochromic.tv.data.VodProgress
import io.github.isochromic.tv.data.VodStore
import io.github.isochromic.tv.data.VodSummary
import io.github.isochromic.tv.data.VodSync
import io.github.isochromic.tv.data.VodItem
import io.github.isochromic.tv.data.VodJson
import io.github.isochromic.tv.data.MovieInfo
import io.github.isochromic.tv.data.SeriesInfo
import io.github.isochromic.tv.data.Episode
import io.github.isochromic.tv.data.ByteText
import io.github.isochromic.tv.data.DownloadCenter
import io.github.isochromic.tv.data.DownloadQuality
import io.github.isochromic.tv.data.DownloadRecord
import io.github.isochromic.tv.data.DownloadRules
import io.github.isochromic.tv.data.SeasonDownload
import io.github.isochromic.tv.data.JellyfinClient
import io.github.isochromic.tv.data.JellyfinException
import io.github.isochromic.tv.data.JellyfinMediaInfo
import io.github.isochromic.tv.data.JellyfinUserData
import io.github.isochromic.tv.data.JellyfinEntry
import io.github.isochromic.tv.data.JellyfinFilterOptions
import io.github.isochromic.tv.data.JellyfinLibraryQuery
import io.github.isochromic.tv.data.JellyfinSort
import io.github.isochromic.tv.data.DownloadState
import androidx.compose.foundation.lazy.grid.LazyGridState
import io.github.isochromic.tv.data.MediaSegment
import io.github.isochromic.tv.data.PendingWatchUpdate
import io.github.isochromic.tv.data.ShuffleMark
import io.github.isochromic.tv.data.ShuffleOrder
import kotlinx.coroutines.delay
import androidx.compose.foundation.lazy.LazyListState
import org.json.JSONObject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import io.github.isochromic.tv.data.FeaturedItem
import io.github.isochromic.tv.data.FeaturedKind
import io.github.isochromic.tv.data.FeaturedSettings
import io.github.isochromic.tv.data.Game
import io.github.isochromic.tv.data.GameState
import io.github.isochromic.tv.data.League
import io.github.isochromic.tv.data.SportsClient
import io.github.isochromic.tv.data.Team
import io.github.isochromic.tv.data.Program
import io.github.isochromic.tv.data.UpdateInfo
import io.github.isochromic.tv.data.Updater
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.util.UUID
import java.util.concurrent.TimeUnit

enum class Section(val label: String) {
    HOME("Home"),
    GUIDE("Live TV"),
    SPORTS("Sports"),
    MOVIES("Movies"),
    SHOWS("Shows"),
    /** One of the Movies/Shows server's other libraries (`AppViewModel.openLibrary`); a menu item per library. */
    LIBRARY("Library"),
    DOWNLOADS("Downloads"),
    FAVORITES("Favorites"),
    SEARCH("Search"),
    SETTINGS("Settings"),
}

const val ALL_CATEGORIES = "__all__"
const val FAVORITES_CATEGORY = "__fav__"
private const val EPG_FRESH_MS = 30 * 60 * 1000L
private const val EPG_RETRY_MS = 5 * 60 * 1000L
private const val EPG_MAX_CHANNELS = 800

/** Guide data for one channel. */
class EpgEntry(val programs: List<Program>, val fetchedMs: Long, val failed: Boolean)
private const val MAX_RECENTS = 20
private const val REFRESH_AFTER_MS = 12 * 60 * 60 * 1000L

class AppViewModel(app: Application) : AndroidViewModel(app) {

    private val prefs = Prefs(app)

    val http: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .followRedirects(true)
        .followSslRedirects(true)
        .retryOnConnectionFailure(true)
        .build()

    private val client = XtreamClient(http)
    private val repo = Repository(app, client)

    // Playlists
    var playlists by mutableStateOf(prefs.playlists())
        private set
    var activeId by mutableStateOf(prefs.activePlaylistId)
        private set
    /** The IPTV playlist for Live TV, the guide and Sports (never a Jellyfin server). */
    val active: Playlist? get() = playlists.find { it.id == activeId && it.hasLiveTV } ?: playlists.firstOrNull { it.hasLiveTV }

    /** The source pill on Movies and Shows: an Xtream login or a Jellyfin server. Per device. */
    var vodSourceId by mutableStateOf(prefs.vodSourceId)
        private set

    /** What fills Movies and Shows: the chosen source, else the IPTV playlist (Xtream), else a Jellyfin server. */
    val vodSource: Playlist?
        get() = playlists.find { it.id == vodSourceId && it.hasVod } ?: active?.takeIf { it.hasVod }
            ?: playlists.firstOrNull { it.hasVod }

    /** Everything the source pill can switch between (it shows when there are 2+). */
    fun vodSources(): List<Playlist> = playlists.filter { it.hasVod }

    fun setVodSource(id: String) {
        val before = vodSource?.id
        vodSourceId = id
        prefs.vodSourceId = id
        if (vodSource?.id != before) resetVod()
        vodSource?.id?.let { hiddenVodCategories = loadHiddenVod(it) }
        if (vodSource?.id != before) {
            if (section == Section.LIBRARY) section = Section.HOME
            openLibrary = null
            loadOtherLibraries()
        }
    }
    var account by mutableStateOf<AccountInfo?>(null)
        private set
    var showAddPlaylist by mutableStateOf(false)
    /** Set while the add-playlist screen is editing an existing playlist (same screen, prefilled). */
    var editingPlaylist by mutableStateOf<Playlist?>(null)

    // Channels
    var categories by mutableStateOf<List<Category>>(emptyList())
        private set
    /** Channels from groups that aren't hidden. Guide, Search and game matching all use this. */
    var channels by mutableStateOf<List<Channel>>(emptyList())
        private set
    /** Every channel from the provider, hidden groups included (favorites use this). */
    var allChannels by mutableStateOf<List<Channel>>(emptyList())
        private set
    // Movie and show categories hidden by hand (Settings > Movie / Show categories), per playlist.
    var hiddenVodCategories by mutableStateOf<Map<VodKind, Set<String>>>(emptyMap())
        private set
    /** Group ids hidden in Settings > Channel groups (saved per playlist). */
    var hiddenGroups by mutableStateOf<Set<String>>(emptySet())
        private set
    /** Channel count per group, over all channels. */
    var groupCounts by mutableStateOf<Map<String, Int>>(emptyMap())
        private set
    var showGroupPicker by mutableStateOf(false)
    /** Settings > Movie / Show categories. */
    var showVodCategories by mutableStateOf<VodKind?>(null)

    // M3U guide (XMLTV) status, shown in Settings
    var guideSyncing by mutableStateOf(false)
        private set
    var guideError by mutableStateOf<String?>(null)
        private set
    var guideUpdatedMs by mutableStateOf<Long?>(null)
        private set
    var guideChannelCount by mutableStateOf(0)
        private set
    var guideHasSource by mutableStateOf(false)
        private set
    private var guideJob: Job? = null
    private var guideLoadedFor: String? = null
    private var playlistGuideUrls: List<String> = emptyList()
    private var searchIndexFor: List<Channel>? = null
    private var searchWords: List<List<String>> = emptyList()
    private var searchSquashed: List<String> = emptyList()
    var loading by mutableStateOf(false)
        private set
    var loadError by mutableStateOf<String?>(null)
        private set
    var favorites by mutableStateOf(prefs.favorites())
        private set

    // Navigation
    var section by mutableStateOf(Section.HOME)
    var searchQuery by mutableStateOf("")

    // Settings
    var streamFormat by mutableStateOf(prefs.streamFormat)
        private set
    var invertKeys by mutableStateOf(prefs.invertChannelKeys)
        private set
    var compact by mutableStateOf(prefs.compactList)
        private set
    /** Side menu always open, roomier items (Settings > Appearance > Menu). Default: on for touch tablets. */
    var tabletMenu by mutableStateOf(prefs.tabletMenu ?: app.isTouchDevice())
        private set

    /** Shows: play the next episode by itself; Jellyfin: skip intros / credits by themselves. */
    var autoplayNext by mutableStateOf(prefs.autoplayNext)
        private set
    var autoSkipIntros by mutableStateOf(prefs.autoSkipIntros)
        private set
    var autoSkipCredits by mutableStateOf(prefs.autoSkipCredits)
        private set
    /** Settings > Playback > Audio language: "en" by default, "" = the file's default (Alex, Dec 2026). */
    var audioLanguage by mutableStateOf(prefs.audioLanguage)
        private set

    /** TV Guide shows a simple channel list (with what's on now) instead of the time grid. */
    var guideList by mutableStateOf(prefs.guideListView)
        private set

    // Playback
    var playQueue by mutableStateOf<List<Channel>>(emptyList())
        private set
    var playIndex by mutableStateOf(-1)
        private set
    val currentChannel: Channel? get() = playQueue.getOrNull(playIndex)
    /** True while the player is shrunk to a small window so you can browse. */
    var playerMini by mutableStateOf(false)
        private set

    // Sports
    private val sports = SportsClient(http)
    var games by mutableStateOf<Map<League, List<Game>>>(emptyMap())
        private set
    var sportsLoading by mutableStateOf(false)
        private set
    var sportsError by mutableStateOf<String?>(null)
        private set
    var sportsUpdatedMs by mutableStateOf(0L)
        private set
    var favoriteTeams by mutableStateOf(prefs.favoriteTeams())
        private set
    var showScores by mutableStateOf(prefs.showScores)
        private set
    var teams by mutableStateOf<Map<League, List<Team>>>(emptyMap())
        private set
    var teamsError by mutableStateOf<String?>(null)
        private set
    var gameDetail by mutableStateOf<Game?>(null)
    var showTeamPicker by mutableStateOf(false)
    // Built in the background whenever the channel list changes (tokenizing every channel name took
    // a noticeable moment on the main thread at launch). State, so screens fill in once it's ready.
    private var matcher by mutableStateOf<ChannelMatcher?>(null)
    private var matcherFor: List<Channel>? = null
    /** Changes when the game-to-channel matcher is (re)built; a key for remembered matches. */
    var matcherVersion by mutableIntStateOf(0)
        private set
    private val matchCache = HashMap<String, List<Channel>>()

    // TV guide
    /** Guide data by channel key. Only channels that have been on screen are fetched. */
    // One small state per channel, so guide data arriving for one row redraws only that row.
    // (A single shared map made every visible row redraw whenever any channel's data landed.)
    private val epgStates = LinkedHashMap<String, MutableState<EpgEntry?>>()
    private fun epgState(key: String) = epgStates.getOrPut(key) { mutableStateOf(null) }
    /** Guide data for one channel, or null if not loaded yet. Reading it in a composable observes only this channel. */
    fun epgFor(key: String): EpgEntry? = epgState(key).value
    /** True while focus is inside the TV Guide's channels, so the menu and group list slide away. */
    var guideImmersive by mutableStateOf(false)
    private val epgGate = Semaphore(4)
    /** Live TV always starts on All channels, also with favorites (Alex, Dec 2026). */
    var guideCategory by mutableStateOf(ALL_CATEGORIES)

    // In-app updates
    private val updater = Updater(app, http)
    var update by mutableStateOf<UpdateInfo?>(null)
        private set
    var showUpdatePrompt by mutableStateOf(false)
    var checkingUpdate by mutableStateOf(false)
        private set
    var updateStatus by mutableStateOf<String?>(null)
        private set
    var updateProgress by mutableStateOf<Float?>(null)
        private set
    private var updateJob: Job? = null

    // Home
    /** Settings > Home > Featured. */
    var featured by mutableStateOf(FeaturedSettings.fromJson(prefs.featuredSettings))
        private set
    /** Live TV groups the slider features for the playlist in use (empty = Favorites). */
    var featuredGroupIds by mutableStateOf<List<String>>(emptyList())
        private set
    var showFeaturedSettings by mutableStateOf(false)
    /** Recently watched channel keys, newest first. */
    var recents by mutableStateOf(prefs.recents())
        private set

    /** After leaving the player, the list focuses this channel again. */
    var pendingFocusKey by mutableStateOf<String?>(null)

    private var loadJob: Job? = null

    init {
        prefs.accentColor.takeIf { it != 0 }?.let { AppColors.setAccent(Color(it)) }
        active?.id?.let {
            hiddenGroups = prefs.hiddenGroups(it)
            featuredGroupIds = prefs.featuredGroups(it)
        }
        vodSource?.id?.let { hiddenVodCategories = loadHiddenVod(it) }
        loadActive()
        checkForUpdate(manual = false)
        // Downloads: read the list, restart any that were cut off, and send watch updates made offline.
        // Never blocks launch.
        viewModelScope.launch {
            delay(4_000)
            withContext(Dispatchers.IO) { DownloadCenter.load(app) }
            DownloadCenter.kick(app)
            flushPendingWatch()
        }
    }

    fun categoryName(id: String): String? = categories.firstOrNull { it.id == id }?.name

    // ---- Playlists -------------------------------------------------------

    /** Adds an M3U playlist (Free-TV, iptv-org, HDHomeRun, Plex...). It's downloaded once to check it. */
    fun addM3uPlaylist(name: String, link: String, guideLink: String, onResult: (String?) -> Unit) {
        if (link.isBlank()) {
            onResult("Please enter the playlist link.")
            return
        }
        viewModelScope.launch {
            val url = client.normalizeLink(link)
            val p = Playlist(
                id = UUID.randomUUID().toString().take(8),
                name = name.trim().ifBlank { url.toHttpUrlOrNull()?.host ?: "Playlist ${playlists.size + 1}" },
                server = url,
                username = "",
                password = "",
                kind = Playlist.KIND_M3U,
                epgUrl = guideLink.trim().takeIf { it.isNotEmpty() }?.let { client.normalizeLink(it) },
            )
            try {
                val result = repo.fetchM3u(p)
                if (result.data.channels.isEmpty()) {
                    onResult("That playlist has no channels Kroma can play.")
                    return@launch
                }
                // The playlist may name its own guide; keep it for when guide support arrives.
                val saved = p
                playlists = playlists + saved
                prefs.savePlaylists(playlists)
                showAddPlaylist = false
                account = null
                setActive(saved.id)
                onResult(null)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                onResult("Couldn't load that playlist: ${friendly(e)}")
            }
        }
    }

    fun startEditing(p: Playlist) {
        editingPlaylist = p
        showAddPlaylist = true
    }

    fun closePlaylistEditor() {
        showAddPlaylist = false
        editingPlaylist = null
    }

    /**
     * Saves changes to an existing playlist after checking the new details work. The playlist keeps
     * its id, so favorites, hidden groups and recents stay attached to it.
     */
    fun updatePlaylist(
        old: Playlist,
        name: String,
        server: String,
        username: String,
        password: String,
        link: String,
        guideLink: String,
        onResult: (String?) -> Unit,
    ) {
        viewModelScope.launch {
            try {
                val updated: Playlist
                if (old.isM3u) {
                    if (link.isBlank()) {
                        onResult("Please enter the playlist link.")
                        return@launch
                    }
                    val url = client.normalizeLink(link)
                    val candidate = old.copy(
                        name = name.trim().ifBlank { old.name },
                        server = url,
                        epgUrl = guideLink.trim().takeIf { it.isNotEmpty() }?.let { client.normalizeLink(it) },
                    )
                    // Downloads the playlist again (and saves it, so the guide refreshes right away).
                    val result = repo.fetchM3u(candidate)
                    if (result.data.channels.isEmpty()) {
                        onResult("That playlist has no channels Kroma can play.")
                        return@launch
                    }
                    updated = candidate
                    repo.clearGuide(old.id) // links may have changed; rebuild the guide
                } else {
                    if (server.isBlank() || username.isBlank() || password.isBlank()) {
                        onResult("Please fill in the server, username and password.")
                        return@launch
                    }
                    val candidate = old.copy(
                        name = name.trim().ifBlank { old.name },
                        server = client.normalizeServer(server),
                        username = username.trim(),
                        password = password.trim(),
                    )
                    val info = client.authenticate(candidate)
                    if (!info.ok) {
                        onResult(info.message ?: "Login failed.")
                        return@launch
                    }
                    // Login details changed: the saved channel list may be from the old account.
                    if (candidate.server != old.server || candidate.username != old.username) repo.clear(old.id)
                    updated = candidate
                }
                playlists = playlists.map { if (it.id == old.id) updated else it }
                prefs.savePlaylists(playlists)
                closePlaylistEditor()
                if (activeId == old.id || active?.id == old.id) setActive(old.id)
                onResult(null)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                onResult((if (old.isM3u) "Couldn't load that playlist: " else "Couldn't connect: ") + friendly(e))
            }
        }
    }

    /** Extra connection details some M3U channels need (iptv-org lists name them per channel). */
    fun streamHeaders(ch: Channel): Pair<String?, Map<String, String>> {
        val headers = ch.referrer?.takeIf { it.isNotBlank() }?.let { mapOf("Referer" to it) } ?: emptyMap()
        return ch.userAgent?.takeIf { it.isNotBlank() } to headers
    }

    fun addPlaylist(name: String, server: String, username: String, password: String, onResult: (String?) -> Unit) {
        if (server.isBlank() || username.isBlank() || password.isBlank()) {
            onResult("Please fill in the server, username and password.")
            return
        }
        viewModelScope.launch {
            val p = Playlist(
                id = UUID.randomUUID().toString().take(8),
                name = name.trim().ifBlank { "Playlist ${playlists.size + 1}" },
                server = client.normalizeServer(server),
                username = username.trim(),
                password = password.trim(),
            )
            try {
                val info = client.authenticate(p)
                if (!info.ok) {
                    onResult(info.message ?: "Login failed.")
                    return@launch
                }
                playlists = playlists + p
                prefs.savePlaylists(playlists)
                showAddPlaylist = false
                setActive(p.id)
                account = info
                onResult(null)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                onResult("Couldn't connect: ${friendly(e)}")
            }
        }
    }

    fun setActive(id: String) {
        // A Jellyfin server has no live TV: picking it means "use it for Movies and Shows".
        if (playlists.find { it.id == id }?.isJellyfin == true) {
            setVodSource(id)
            return
        }
        val vodBefore = vodSource?.id
        activeId = id
        if (vodSource?.id != vodBefore) resetVod()
        prefs.activePlaylistId = id
        categories = emptyList()
        channels = emptyList()
        allChannels = emptyList()
        groupCounts = emptyMap()
        hiddenGroups = prefs.hiddenGroups(id)
        vodSource?.id?.let { hiddenVodCategories = loadHiddenVod(it) }
        featuredGroupIds = prefs.featuredGroups(id)
        account = null
        epgStates.values.forEach { it.value = null }
        guideJob?.cancel()
        guideJob = null
        guideLoadedFor = null
        guideUpdatedMs = null
        guideChannelCount = 0
        guideError = null
        playlistGuideUrls = emptyList()
        loadActive()
    }

    fun deletePlaylist(id: String) {
        val gone = playlists.find { it.id == id }
        if (gone?.isJellyfin == true) {
            // Signs this device out on the server and deletes the server's downloads.
            viewModelScope.launch { jf.signOut(gone) }
            DownloadCenter.load(getApplication())
            DownloadCenter.removeAll(id)
        }
        if (vodStoreFor == id || vodSource?.id == id) resetVod()
        VodStore.delete(getApplication<Application>(), id)
        prefs.setOtherLibraries(id, null)
        playlists = playlists.filterNot { it.id == id }
        prefs.savePlaylists(playlists)
        repo.clear(id)
        prefs.clearHiddenGroups(id)
        favorites = favorites.filterNot { it.startsWith("$id:") }
        prefs.saveFavorites(favorites)
        recents = recents.filterNot { it.startsWith("$id:") }
        prefs.saveRecents(recents)
        prefs.saveFeaturedGroups(id, emptyList())
        prefs.putString("vod_resume_$id", null)
        prefs.putString("vod_shuffle_$id", null)
        VodKind.values().forEach { prefs.saveHiddenVod(it.key, id, emptySet()) }
        if (activeId == id || playlists.none { it.id == activeId }) {
            val next = playlists.firstOrNull()
            if (next != null) setActive(next.id) else {
                activeId = null
                prefs.activePlaylistId = null
                categories = emptyList()
                channels = emptyList()
                allChannels = emptyList()
                groupCounts = emptyMap()
                hiddenGroups = emptySet()
                featuredGroupIds = emptyList()
                account = null
            }
        }
    }

    // ---- Import from phone -----------------------------------------------

    var showPhoneImport by mutableStateOf(false)
        private set
    /** "192.168.0.216:47823" while the receiver runs; null when the TV isn't on a network. */
    var phoneImportAddress by mutableStateOf<String?>(null)
        private set
    var phoneImportCode by mutableStateOf("")
        private set
    /** What to say under the QR code: waiting, received, wrong code... */
    var phoneImportStatus by mutableStateOf("")
        private set
    var phoneImportDone by mutableStateOf(false)
        private set
    private var phoneReceiver: PhoneImportReceiver? = null

    fun openPhoneImport() {
        showPhoneImport = true
        startPhoneReceiver()
    }

    fun closePhoneImport() {
        stopPhoneReceiver()
        showPhoneImport = false
    }

    /** Starts over with a fresh code (after an import, or after too many wrong codes). */
    fun startPhoneReceiver() {
        stopPhoneReceiver()
        phoneImportDone = false
        val ip = PhoneImport.localAddress()
        if (ip == null) {
            phoneImportAddress = null
            phoneImportStatus = "This TV isn't connected to a network."
            return
        }
        val r = PhoneImportReceiver(
            scope = viewModelScope,
            onImport = { incoming ->
                val jellyfin = signInJellyfinFromPhone(incoming)
                withContext(Dispatchers.Main) { importFromPhone(incoming, jellyfin) }
            },
            onEvent = { e -> viewModelScope.launch(Dispatchers.Main) { onPhoneEvent(e) } },
        )
        if (!r.start()) {
            phoneImportAddress = null
            phoneImportStatus = "Couldn't start the receiver. Try again."
            return
        }
        phoneReceiver = r
        phoneImportAddress = "$ip:${r.port}"
        phoneImportCode = r.code
        phoneImportStatus = "Waiting for your phone…"
    }

    private fun stopPhoneReceiver() {
        phoneReceiver?.stop()
        phoneReceiver = null
    }

    private fun onPhoneEvent(e: PhoneImportReceiver.Event) {
        when (e) {
            is PhoneImportReceiver.Event.Received -> {
                val what = e.result.summary()
                phoneImportStatus = (if (what.isEmpty()) "Got it from ${e.from}. You already had everything it sent."
                else "Got it from ${e.from}: " + what + ".") +
                    e.result.problems.joinToString("") { "\n" + it }
                phoneImportDone = true
            }
            PhoneImportReceiver.Event.WrongCode -> phoneImportStatus = "Something tried to send with the wrong code."
            PhoneImportReceiver.Event.Stopped -> {
                phoneReceiver = null
                phoneImportAddress = null
                phoneImportStatus = "Stopped after too many wrong codes. Press Start again for a new code."
            }
        }
    }

    /**
     * Saves what the phone sent. A playlist that's already here (same type, server and username) gets
     * the phone's name, password and guide link instead of a duplicate. Favorites and teams are added
     * to the TV's own (nothing is removed); a playlist's shown/hidden channel groups and Home's
     * featured groups become the phone's choice; scores on/off and the accent color follow the phone.
     */
    /** The Jellyfin server already here for this phone sign-in (same user on the same server), if any. */
    private fun sameJellyfin(list: List<Playlist>, raw: Playlist, phone: JellyfinLogin): Int = list.indexOfFirst {
        val mine = it.jellyfin
        it.isJellyfin && mine != null && mine.userId == phone.userId &&
            ((mine.serverId != null && mine.serverId == phone.serverId) || it.server.trimEnd('/').equals(raw.server, ignoreCase = true))
    }

    /**
     * Jellyfin servers from the phone: each one new to this TV gets its own sign-in through Quick
     * Connect, approved with the phone's token (which is used once and never saved). Runs off the
     * main thread before [importFromPhone]. Result per index in `incoming.playlists`: the TV's login,
     * or why it failed.
     */
    private suspend fun signInJellyfinFromPhone(incoming: Incoming): Map<Int, Result<JellyfinLogin>> {
        val have = withContext(Dispatchers.Main) { playlists }
        val out = HashMap<Int, Result<JellyfinLogin>>()
        incoming.playlists.forEachIndexed { i, item ->
            val phone = item.phoneLogin ?: return@forEachIndexed
            if (sameJellyfin(have, item.playlist, phone) >= 0) return@forEachIndexed
            out[i] = try {
                Result.success(jf.signInWithPhone(item.playlist.server, phone.userId, phone.token))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Result.failure(e)
            }
        }
        return out
    }

    fun importFromPhone(incoming: Incoming, jellyfin: Map<Int, Result<JellyfinLogin>> = emptyMap()): ImportResult {
        var added = 0
        val problems = mutableListOf<String>()
        var updated = 0
        var newFavorites = 0
        var groupsSet = 0
        val before = active?.id
        val list = playlists.toMutableList()
        val changedIds = mutableSetOf<String>()
        var firstNew: String? = null
        val favs = favorites.toMutableList()
        incoming.playlists.forEachIndexed { index, item ->
            val raw = item.playlist
            val phone = item.phoneLogin
            if (raw.isJellyfin && phone != null) {
                val same = sameJellyfin(list, raw, phone)
                if (same >= 0) {
                    // Already signed in here: keep the TV's own sign-in, take the phone's name for it.
                    val old = list[same]
                    if (raw.name.isNotBlank() && raw.name != old.name) {
                        list[same] = old.copy(name = raw.name)
                        updated++
                    }
                    return@forEachIndexed
                }
                val result = jellyfin[index] ?: return@forEachIndexed
                result.onSuccess { login ->
                    list += raw.copy(
                        id = UUID.randomUUID().toString().take(8),
                        name = raw.name.ifBlank { login.serverName ?: "Jellyfin" },
                        jellyfin = login,
                    )
                    added++
                }.onFailure { e ->
                    problems += "${raw.name.ifBlank { "Jellyfin" }}: ${friendly(e as? Exception ?: Exception(e))}"
                }
                return@forEachIndexed
            }
            val p = if (raw.isM3u) raw else raw.copy(server = client.normalizeServer(raw.server))
            val same = list.indexOfFirst {
                it.kind == p.kind && it.server.trimEnd('/').equals(p.server.trimEnd('/'), ignoreCase = true) &&
                    it.username == p.username
            }
            val id: String
            if (same >= 0) {
                val old = list[same]
                id = old.id
                val merged = old.copy(
                    name = p.name.ifBlank { old.name },
                    password = p.password,
                    epgUrl = p.epgUrl ?: old.epgUrl,
                )
                if (merged != old) {
                    list[same] = merged
                    changedIds += id
                    updated++
                }
            } else {
                id = UUID.randomUUID().toString().take(8)
                list += p.copy(id = id, name = p.name.ifBlank { "Playlist ${list.size + 1}" })
                if (firstNew == null) firstNew = id
                added++
            }
            item.favorites?.forEach { streamId ->
                val key = "$id:$streamId"
                if (key !in favs) {
                    favs += key
                    newFavorites++
                }
            }
            var groupsChanged = false
            item.hiddenGroups?.let { hidden ->
                if (prefs.hiddenGroups(id) != hidden.toSet()) {
                    prefs.saveHiddenGroups(id, hidden.toSet())
                    groupsChanged = true
                }
            }
            item.featuredGroups?.let { featured ->
                if (prefs.featuredGroups(id) != featured) {
                    prefs.saveFeaturedGroups(id, featured)
                    groupsChanged = true
                }
            }
            if (groupsChanged) {
                groupsSet++
                changedIds += id
            }
        }
        if (added > 0 || updated > 0) {
            playlists = list
            prefs.savePlaylists(list)
        }
        if (newFavorites > 0) {
            favorites = favs
            prefs.saveFavorites(favs)
        }

        var newTeams = 0
        incoming.teams?.let { teams ->
            val merged = (favoriteTeams + teams.filter { it !in favoriteTeams }).distinct()
            newTeams = merged.size - favoriteTeams.size
            if (newTeams > 0) {
                favoriteTeams = merged
                prefs.saveFavoriteTeams(merged)
            }
        }
        var settings = false
        incoming.showScores?.let { if (it != showScores) { updateShowScores(it); settings = true } }
        incoming.accent?.let { name ->
            val preset = AccentPresets.firstOrNull { it.name == name }
            if (preset != null && preset.color != AppColors.Accent) {
                updateAccent(preset.color)
                settings = true
            }
        }

        when {
            before == null -> (firstNew ?: list.firstOrNull()?.id)?.let { setActive(it) }
            before in changedIds -> setActive(before)
        }
        return ImportResult(added, updated, newFavorites, newTeams, groupsSet, settings, problems)
    }

    override fun onCleared() {
        stopPhoneReceiver()
        resetVod()
        super.onCleared()
    }

    // ---- Movies and Series ------------------------------------------------
    // Nothing here runs at launch. The catalog is opened when Settings (later the Movies and Shows
    // screens) asks for it, and the full download runs only when started, at background priority.

    data class VodStatus(
        val syncing: Boolean = false,
        val progress: VodProgress? = null,
        val error: String? = null,
        val summary: VodSummary? = null,
    )

    var vodStatus by mutableStateOf<Map<VodKind, VodStatus>>(emptyMap())
        private set
    private val vodGate = VodPauseGate()
    private val vodJobs = HashMap<VodKind, Job>()
    private var vodStore: VodStore? = null
    private var vodStoreFor: String? = null

    private fun openVodStore(p: Playlist): VodStore {
        vodStore?.let { if (vodStoreFor == p.id) return it }
        vodStore?.close()
        return VodStore(getApplication<Application>(), p.id).also { vodStore = it; vodStoreFor = p.id }
    }

    private fun setVod(kind: VodKind, f: (VodStatus) -> VodStatus) {
        vodStatus = vodStatus + (kind to f(vodStatus[kind] ?: VodStatus()))
    }

    /** Reads how many titles are saved and when (for Settings). */
    fun loadVodSummaries() {
        val p = vodSource ?: return
        if (!p.isXtream) return
        val store = openVodStore(p)
        viewModelScope.launch {
            val sums = withContext(Dispatchers.IO) { VodKind.values().associateWith { store.summary(it) } }
            if (vodStoreFor != p.id) return@launch
            sums.forEach { (k, s) -> setVod(k) { it.copy(summary = s) } }
        }
    }

    fun syncVod(kind: VodKind) {
        val p = vodSource ?: return
        if (!p.isXtream || vodJobs[kind]?.isActive == true) return
        val store = openVodStore(p)
        setVod(kind) { it.copy(syncing = true, error = null, progress = VodProgress(kind, VodProgress.Step.CATEGORIES)) }
        vodJobs[kind] = viewModelScope.launch {
            try {
                withContext(Dispatchers.IO) {
                    VodSync.run(coroutineContext, http, client, p, kind, store, vodGate) { prog ->
                        viewModelScope.launch(Dispatchers.Main) {
                            if (vodStoreFor == p.id && vodStatus[kind]?.syncing == true) setVod(kind) { it.copy(progress = prog) }
                        }
                    }
                }
                if (vodStoreFor == p.id) {
                    val (sum, recent, cats) = withContext(Dispatchers.IO) {
                        Triple(store.summary(kind), store.recentlyAdded(kind), store.categories(kind))
                    }
                    setVod(kind) { VodStatus(summary = sum) }
                    vodRecent = vodRecent + (kind to recent)
                    if (cats.isNotEmpty()) vodCategories = vodCategories + (kind to cats)
                    // Home's slides pick again from the new catalog (TMDB's list stays cached).
                    if (vodTop.containsKey(kind)) { vodTop = vodTop - kind; loadTopForHome(kind) }
                    // Shelves reload from the full catalog the next time they show.
                    vodShelves = vodShelves.filterKeys { !it.startsWith(kind.key + ":") }
                }
            } catch (e: CancellationException) {
                if (vodStoreFor == p.id) setVod(kind) { it.copy(syncing = false, progress = null) }
                throw e
            } catch (e: Exception) {
                if (vodStoreFor == p.id) setVod(kind) { it.copy(syncing = false, progress = null, error = friendly(e)) }
            } finally {
                if (vodJobs[kind] === coroutineContext[Job]) vodJobs.remove(kind)
            }
        }
    }

    fun cancelVod(kind: VodKind) {
        vodJobs[kind]?.cancel()
    }

    private fun pauseVodForPlayback() {
        if (vodJobs.isNotEmpty()) vodGate.pause(12_000)
    }

    private fun resetVod() {
        vodJobs.values.forEach { it.cancel() }
        vodJobs.clear()
        vodStatus = emptyMap()
        vodCategories = emptyMap()
        vodShelves = emptyMap()
        vodRecent = emptyMap()
        vodTop = emptyMap()
        vodTrendRank = emptyMap()
        vodBackdrops = emptyMap()
        vodTopLoading.clear()
        vodCategoriesError = emptyMap()
        vodResumes = emptyMap()
        vodResumesFor = null
        vodShelfLoading.clear()
        vodOpenedAt.clear()
        movieInfos.clear()
        seriesInfos.clear()
        vodListStates.clear()
        vodRowStates.clear()
        vodGridStates.clear()
        vodGrids = emptyMap()
        vodGridPanel = null
        vodDetail = null
        vodPanel = null
        jfResume = emptyList()
        jfFavorites = emptyMap()
        jfFavoriteEpisodes = emptyList()
        jfUserData = emptyMap()
        vodStore?.close()
        vodStore = null
        vodStoreFor = null
    }

    /** One line for Settings (and later the progress strip). */
    fun vodStatusLine(kind: VodKind): String {
        vodSource?.takeIf { it.isJellyfin }?.let { return "From your Jellyfin server · ${it.jellyfin?.serverName ?: it.name}" }
        val st = vodStatus[kind] ?: VodStatus()
        val p = st.progress
        if (st.syncing && p != null) {
            if (p.paused) return "Paused while your stream starts"
            return when (p.step) {
                VodProgress.Step.CATEGORIES -> "Getting categories…"
                VodProgress.Step.DOWNLOADING -> "Downloading ${kind.noun} list · ${p.bytes / 1_048_576} MB"
                VodProgress.Step.READING -> {
                    val n = "%,d".format(p.items)
                    p.expectedItems?.let { "Reading titles · $n of about ${"%,d".format(it)}" } ?: "Reading titles · $n so far"
                }
                VodProgress.Step.SAVING -> "Saving for search…"
                VodProgress.Step.DONE -> "Done"
            }
        }
        st.error?.let { return it }
        val s = st.summary
        if (s?.syncedAtMs != null) {
            return "${"%,d".format(s.count)} ${kind.noun} · " +
                android.text.format.DateUtils.getRelativeTimeSpanString(s.syncedAtMs).toString()
        }
        return "Not synced yet"
    }

    // ---- Movies and Shows screens -------------------------------------------

    /** Where you stopped in a movie or episode. */
    data class VodResume(
        val item: VodItem,
        val episode: Episode?,
        val positionMs: Long,
        val durationMs: Long,
        val updatedMs: Long,
    ) {
        val fraction: Float get() = if (durationMs > 0) (positionMs.toFloat() / durationMs).coerceIn(0f, 1f) else 0f
        val finished: Boolean get() = fraction > 0.95f
        val streamId: String get() = if (episode != null) "vod.e.${episode.id}" else "vod.m.${item.itemId}"
    }

    var vodCategories by mutableStateOf<Map<VodKind, List<Category>>>(emptyMap())
        private set
    /** One category's titles, keyed "movies:<category id>". */
    var vodShelves by mutableStateOf<Map<String, List<VodItem>>>(emptyMap())
        private set
    var vodRecent by mutableStateOf<Map<VodKind, List<VodItem>>>(emptyMap())
        private set
    var vodCategoriesError by mutableStateOf<Map<VodKind, String>>(emptyMap())
        private set
    /** Keyed by the player's stream id ("vod.m.<id>" or "vod.e.<episode id>"). */
    var vodResumes by mutableStateOf<Map<String, VodResume>>(emptyMap())
        private set
    /** The movie or show page that's open. */
    var vodDetail by mutableStateOf<VodItem?>(null)
    /** The update details panel (steps, Cancel, Keep browsing). */
    var vodPanel by mutableStateOf<VodKind?>(null)
    /** Poster to focus again when a Movies/Shows screen comes back from a title's page. */
    var vodFocusKey: String? = null
    /** Scroll positions, kept while you open a title and come back. */
    val vodListStates = HashMap<VodKind, LazyListState>()
    val vodRowStates = HashMap<String, LazyListState>()
    private val vodShelfLoading = HashSet<String>()
    private val vodOpenedAt = HashMap<VodKind, Long>()
    private val movieInfos = HashMap<String, MovieInfo>()
    private val seriesInfos = HashMap<String, SeriesInfo>()
    private var vodResumesFor: String? = null
    private val vodNowPlaying = HashMap<String, Pair<VodItem, Episode?>>()

    fun vodShelfKey(kind: VodKind, categoryId: String) = "${kind.key}:$categoryId"

    fun hasVodCatalog(kind: VodKind) = vodStatus[kind]?.summary?.syncedAtMs != null

    /**
     * Movies or Shows was opened: show what's saved at once, fetch the categories if there are none,
     * and (re)build the full catalog in the background when it's missing or over a day old.
     */
    fun openVod(kind: VodKind) {
        val p = vodSource ?: return
        if (p.isM3u) return
        val now = System.currentTimeMillis()
        vodOpenedAt[kind]?.let { if (now - it < 60_000) return }
        vodOpenedAt[kind] = now
        loadVodResumes(p.id)
        if (p.isJellyfin) {
            openJellyfin(p, kind)
            return
        }
        val store = openVodStore(p)
        viewModelScope.launch {
            val (sum, saved, recent) = withContext(Dispatchers.IO) {
                Triple(store.summary(kind), store.categories(kind), store.recentlyAdded(kind))
            }
            if (vodStoreFor != p.id) return@launch
            if (sum != null) setVod(kind) { it.copy(summary = sum) }
            if (saved.isNotEmpty()) vodCategories = vodCategories + (kind to saved)
            vodRecent = vodRecent + (kind to recent)
            if (saved.isEmpty()) {
                try {
                    val cats = client.vodCategories(p, kind)
                    withContext(Dispatchers.IO) { store.saveCategories(kind, cats) }
                    if (vodStoreFor != p.id) return@launch
                    vodCategories = vodCategories + (kind to cats)
                    vodCategoriesError = vodCategoriesError - kind
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    if (vodStoreFor == p.id) {
                        vodCategoriesError = vodCategoriesError + (kind to friendly(e))
                        vodOpenedAt.remove(kind)
                    }
                    return@launch
                }
            }
            val stale = sum?.syncedAtMs?.let { now - it > 24 * 3_600_000L } ?: true
            if (stale && vodStoreFor == p.id) syncVod(kind)
        }
    }

    /** Try again after the categories failed to load. */
    fun retryVod(kind: VodKind) {
        vodOpenedAt.remove(kind)
        vodCategoriesError = vodCategoriesError - kind
        openVod(kind)
    }

    /** One category's titles, when its row shows: from the saved catalog, else from the provider. */
    fun loadVodShelf(kind: VodKind, categoryId: String) {
        val p = vodSource ?: return
        val key = vodShelfKey(kind, categoryId)
        if (vodShelves.containsKey(key) || !vodShelfLoading.add(key)) return
        if (p.isJellyfin) {
            viewModelScope.launch {
                val items = try {
                    jf.titles(p, kind, categoryId.ifEmpty { null })
                } catch (e: CancellationException) {
                    vodShelfLoading.remove(key)
                    throw e
                } catch (_: Exception) {
                    emptyList()
                }
                vodShelfLoading.remove(key)
                if (vodSource?.id == p.id) vodShelves = vodShelves + (key to items)
            }
            return
        }
        val store = openVodStore(p)
        val fromStore = hasVodCatalog(kind)
        viewModelScope.launch {
            var items = withContext(Dispatchers.IO) { runCatching { store.items(kind, categoryId) }.getOrDefault(emptyList()) }
            if (items.isEmpty() && !fromStore) {
                items = try {
                    client.vodItems(p, kind, categoryId)
                } catch (e: CancellationException) {
                    vodShelfLoading.remove(key)
                    throw e
                } catch (_: Exception) {
                    emptyList()
                }
            }
            vodShelfLoading.remove(key)
            if (vodStoreFor == p.id) vodShelves = vodShelves + (key to items)
        }
    }

    /** Search the saved catalog (whole words, like channel search). */
    suspend fun searchVod(kind: VodKind, query: String): List<VodItem> {
        val p = vodSource ?: return emptyList()
        if (p.isM3u || query.isBlank()) return emptyList()
        if (p.isJellyfin) return runCatching { jf.search(p, kind, query, 40) }.getOrDefault(emptyList())
        val store = openVodStore(p)
        return withContext(Dispatchers.IO) { runCatching { store.search(kind, query, 40) }.getOrDefault(emptyList()) }
    }

    suspend fun movieInfo(item: VodItem): MovieInfo {
        val p = vodSource ?: throw java.io.IOException("No playlist")
        // Jellyfin: always ask again, so favorites and watched marks set in other apps show up.
        if (!p.isJellyfin) movieInfos[item.key]?.let { return it }
        if (p.isJellyfin) {
            val (info, ud) = try {
                jf.movieInfo(p, item)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                movieInfos[item.key]?.let { return it }
                throw e
            }
            ud?.let { applyServerState(p, item, null, it, info.durationSec?.toDouble()) }
            return info.also { movieInfos[item.key] = it }
        }
        return client.movieInfo(p, item).also { movieInfos[item.key] = it }
    }

    suspend fun seriesInfo(item: VodItem): SeriesInfo {
        val p = vodSource ?: throw java.io.IOException("No playlist")
        // Jellyfin: always ask again (watched marks and favorites change in other apps too).
        if (!p.isJellyfin) seriesInfos[item.key]?.let { return it }
        if (p.isJellyfin) {
            val (info, states) = try {
                jf.seriesInfo(p, item)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                seriesInfos[item.key]?.let { return it }
                throw e
            }
            val eps = info.episodes.values.flatten().associateBy { it.id }
            states.forEach { (id, ud) ->
                val ep = eps[id]
                if (ep != null) applyServerState(p, item, ep, ud, ep.durationSec?.toDouble())
                else if (id == item.itemId) jfUserData = jfUserData + (id to ud) // the show's own heart
            }
            return info.also { seriesInfos[item.key] = it }
        }
        return client.seriesInfo(p, item).also { seriesInfos[item.key] = it }
    }

    fun vodErrorText(e: Exception) = friendly(e)

    private fun loadVodResumes(playlistId: String) {
        if (vodResumesFor == playlistId) return
        vodResumesFor = playlistId
        val raw = prefs.string("vod_resume_$playlistId")
        vodResumes = runCatching {
            val o = JSONObject(raw ?: "{}")
            buildMap<String, VodResume> {
                o.keys().forEach { k ->
                    val r = o.optJSONObject(k) ?: return@forEach
                    val item = r.optJSONObject("item")?.let { VodJson.item(it) } ?: return@forEach
                    put(k, VodResume(
                        item = item,
                        episode = r.optJSONObject("episode")?.let { VodJson.episode(it) },
                        positionMs = r.optLong("pos"),
                        durationMs = r.optLong("dur"),
                        updatedMs = r.optLong("at"),
                    ))
                }
            }
        }.getOrDefault(emptyMap())
    }

    private fun saveVodResumes() {
        val id = vodResumesFor ?: return
        val o = JSONObject()
        vodResumes.entries.sortedByDescending { it.value.updatedMs }.take(300).forEach { (k, r) ->
            o.put(k, JSONObject()
                .put("item", VodJson.item(r.item))
                .putOpt("episode", r.episode?.let { VodJson.episode(it) })
                .put("pos", r.positionMs).put("dur", r.durationMs).put("at", r.updatedMs))
        }
        prefs.putString("vod_resume_$id", o.toString())
    }

    /** Something the player can play, built from a movie or an episode. */
    fun vodChannel(item: VodItem, episode: Episode?): Channel? {
        val p = vodSource ?: return null
        val sid = if (episode != null) "vod.e.${episode.id}" else "vod.m.${item.itemId}"
        if (p.isJellyfin) return jellyfinChannel(p, sid, item, episode)
        val url = if (episode != null) client.vodUrl(p, "series", episode.id, episode.ext)
        else client.vodUrl(p, "movie", item.itemId, item.ext)
        vodNowPlaying[sid] = item to episode
        val name = episode?.let { "${item.name} · S${it.season} E${it.number}" } ?: item.name
        return Channel(playlistId = p.id, streamId = sid, num = 0, name = name, logo = item.poster, categoryId = "", epgId = null, url = url)
    }

    /** [shuffled]: the queue is a show's shuffle. Anything else picked by hand puts the show back in its normal order. */
    fun playVod(queue: List<Channel>, index: Int, fromStart: Boolean = false, shuffled: Boolean = false) {
        val ch = queue.getOrNull(index) ?: return
        if (!shuffled) endShuffle(ch)
        if (fromStart && vodResumes.containsKey(ch.streamId)) {
            vodResumes = vodResumes - ch.streamId
            saveVodResumes()
        }
        play(queue, index)
    }

    /**
     * Continue watching (and a show page's Resume): starts the title at once, then lines up the episodes around it,
     * in the show's shuffled order if that's how it was being watched (here or on another device).
     */
    fun resumeVod(item: VodItem, episode: Episode?) {
        val p = vodSource ?: return
        val sid = if (episode != null) "vod.e.${episode.id}" else "vod.m.${item.itemId}"
        if (currentChannel?.let { it.playlistId == p.id && it.streamId == sid } == true) {
            maximizePlayer()
            return
        }
        val ch = vodChannel(item, episode) ?: return
        play(listOf(ch), 0)
        if (episode == null) return
        viewModelScope.launch {
            val list = episodesAround(p, item, episode) ?: return@launch
            if (vodSource?.id != p.id || currentChannel?.key != ch.key) return@launch
            // The playing one keeps its own channel (its server session is running).
            val queue = list.mapNotNull { if (it.id == episode.id) ch else vodChannel(item, it) }
            val at = queue.indexOf(ch)
            if (at < 0) return@launch
            playQueue = queue
            playIndex = at
        }
    }

    // ---- Shuffle that carries on (rules in data/ShuffleOrder.kt) ----
    // One mark per show being shuffled, in Prefs `vod_shuffle_<playlistId>`; Jellyfin shows also keep theirs on
    // the server, where the iPhone, iPad and Mac apps find it.

    private val shuffleSends = kotlinx.coroutines.sync.Mutex()

    private fun shuffleMarks(playlistId: String): Map<String, ShuffleMark> = runCatching {
        val o = JSONObject(prefs.string("vod_shuffle_$playlistId") ?: "{}")
        buildMap<String, ShuffleMark> {
            o.keys().forEach { k -> ShuffleMark.decode(o.optString(k))?.let { put(k, it) } }
        }
    }.getOrDefault(emptyMap())

    private fun saveShuffleMark(playlistId: String, showId: String, mark: ShuffleMark) {
        val o = JSONObject()
        (shuffleMarks(playlistId) + (showId to mark)).entries.sortedByDescending { it.value.updatedMs }.take(200)
            .forEach { (k, m) -> o.put(k, m.encoded) }
        prefs.putString("vod_shuffle_$playlistId", o.toString())
    }

    /** The Shuffle button: a new order for the show, remembered so Continue watching can go on with it. */
    fun startShuffle(item: VodItem, episodes: List<Episode>): List<Episode> {
        val p = vodSource ?: return emptyList()
        val mark = ShuffleMark.fresh()
        saveShuffleMark(p.id, item.itemId, mark)
        sendShuffleMark(p, item.itemId)
        return ShuffleOrder.sorted(episodes, mark.seed) { it.id }
    }

    /** An episode was picked by hand: its show plays in the normal order from now on. */
    private fun endShuffle(ch: Channel) {
        val (item, episode) = vodNowPlaying[ch.streamId] ?: return
        val p = vodSource?.takeIf { it.id == ch.playlistId } ?: return
        if (episode == null) return
        val mine = shuffleMarks(p.id)[item.itemId]
        // Another device can have started a shuffle this one hasn't heard of: only a server can tell.
        if (mine?.on != true && !p.isJellyfin) return
        saveShuffleMark(p.id, item.itemId, ShuffleMark(mine?.seed ?: "", false, System.currentTimeMillis()))
        sendShuffleMark(p, item.itemId)
    }

    /** Sends the show's newest mark to the Jellyfin server, one at a time so they can't overtake each other. */
    private fun sendShuffleMark(p: Playlist, showId: String) {
        if (!p.isJellyfin) return
        viewModelScope.launch {
            shuffleSends.lock()
            try {
                shuffleMarks(p.id)[showId]?.let { jf.saveShuffleMark(p, showId, it) }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // Not reachable: sent the next time the show is resumed.
            } finally {
                shuffleSends.unlock()
            }
        }
    }

    /** The show's shuffle, from this device or a newer one from the server. */
    private suspend fun currentShuffle(p: Playlist, item: VodItem): ShuffleMark? {
        if (!p.isJellyfin) return shuffleMarks(p.id)[item.itemId]
        shuffleSends.lock()
        val there = try {
            jf.shuffleMark(p, item.itemId)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            null
        } finally {
            shuffleSends.unlock()
        }
        val mine = shuffleMarks(p.id)[item.itemId]
        val newest = ShuffleMark.newer(mine, there)
        if (newest != null && newest != mine) saveShuffleMark(p.id, item.itemId, newest)
        else if (mine != null && there != mine) sendShuffleMark(p, item.itemId) // started while the server couldn't be reached
        return newest
    }

    /**
     * The episodes to line up around one being resumed: the whole show in its shuffled order if it was being
     * shuffled, else its season. Without the server, the show's downloaded episodes. Null when unknown.
     */
    private suspend fun episodesAround(p: Playlist, item: VodItem, episode: Episode): List<Episode>? {
        val info = try {
            seriesInfo(item)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            null
        }
        val mark = currentShuffle(p, item)
        val all = if (info != null) {
            info.seasons.flatMap { info.episodes[it].orEmpty() }
        } else {
            DownloadCenter.load(getApplication())
            DownloadCenter.records
                .filter { it.playlistId == p.id && it.item.itemId == item.itemId && it.state == DownloadState.DONE }
                .mapNotNull { it.episode }
                .sortedWith(compareBy({ it.season }, { it.number }))
        }.distinctBy { it.id }
        val list = when {
            mark?.on == true -> ShuffleOrder.sorted(all, mark.seed) { it.id }
            info != null -> all.filter { it.season == episode.season }
            else -> all
        }
        return list.takeIf { l -> l.any { it.id == episode.id } }
    }

    /** Where the player should start (a few seconds before where you stopped). */
    fun vodStartMs(ch: Channel): Long {
        val r = vodResumes[ch.streamId] ?: return 0
        if (r.finished || r.positionMs < 10_000) return 0
        return r.positionMs - 3_000
    }

    fun vodProgress(ch: Channel, positionMs: Long, durationMs: Long) {
        val (item, episode) = vodNowPlaying[ch.streamId] ?: return
        if (durationMs <= 0) return
        reportJellyfin(ch, positionMs, durationMs)
        loadVodResumes(ch.playlistId)
        vodResumes = vodResumes + (ch.streamId to VodResume(item, episode, positionMs, durationMs, System.currentTimeMillis()))
        saveVodResumes()
    }

    /** Unfinished movies and shows, newest first; one entry per show (its latest episode). */
    fun continueWatching(kind: VodKind): List<VodResume> {
        val seen = HashSet<String>()
        // Jellyfin: the server's list, unless this device saved a spot in the last 2 minutes.
        val server = if (vodSource?.isJellyfin == true) jfResume.filter { r ->
            val local = vodResumes[r.streamId]
            local == null || local.updatedMs < r.updatedMs || System.currentTimeMillis() - local.updatedMs > 120_000
        } else emptyList()
        val merged = vodResumes + server.associateBy { it.streamId }
        return merged.values
            .filter { it.item.kind == kind && it.positionMs > 30_000 }
            .sortedByDescending { it.updatedMs }
            .filter { seen.add(it.item.key) }
            .filter { !it.finished || it.episode != null }
    }

    /** Settings > History: how many titles Continue watching holds for this playlist. */
    fun continueWatchingCount(): Int {
        val p = vodSource ?: return 0
        if (vodResumesFor != p.id) return 0
        return VodKind.values().sumOf { continueWatching(it).size }
    }

    /** Reads the saved resume points (small; for Settings > History). */
    fun loadResumesForSettings() {
        vodSource?.let { loadVodResumes(it.id) }
    }

    /** Clears Continue watching (and the resume points behind it) for the playlist in use. */
    fun clearContinueWatching() {
        val p = vodSource ?: return
        if (p.isJellyfin) {
            val ids = (jfResume.map { it.episode?.id ?: it.item.itemId } +
                vodResumes.values.map { it.episode?.id ?: it.item.itemId }).distinct()
            jfResume = emptyList()
            viewModelScope.launch { ids.forEach { runCatching { jf.clearPosition(p, it) } } }
        }
        loadVodResumes(p.id)
        vodResumes = emptyMap()
        saveVodResumes()
    }

    /** Clears Recently watched on Home (every playlist). */
    fun clearRecents() {
        recents = emptyList()
        prefs.saveRecents(recents)
    }

    fun lastEpisode(item: VodItem): VodResume? =
        vodResumes.values.filter { it.item.key == item.key && it.episode != null }.maxByOrNull { it.updatedMs }

    // ---- Jellyfin -----------------------------------------------------------------
    // A Jellyfin server fills Movies and Shows straight from the server (no catalog download). Same
    // rules as the iPhone app; see CLAUDE.md "Jellyfin servers".

    private val jf by lazy {
        JellyfinClient(http, JellyfinClient.Device(
            name = (android.os.Build.MODEL ?: "Android").ifBlank { "Android" },
            id = prefs.jellyfinDeviceId,
            version = BuildConfig.VERSION_NAME,
        ))
    }

    /** The server's Continue watching (movies and episodes started elsewhere too). */
    var jfResume by mutableStateOf<List<VodResume>>(emptyList())
        private set
    /** The server's favorites shelf, per kind. */
    var jfFavorites by mutableStateOf<Map<VodKind, List<VodItem>>>(emptyMap())
        private set
    /** Episodes marked favorite on the server, for the Favorites screen. */
    var jfFavoriteEpisodes by mutableStateOf<List<JellyfinEntry>>(emptyList())
        private set
    /** Watched / favorite marks by Jellyfin item id (movie, show or episode), from the pages you open. */
    var jfUserData by mutableStateOf<Map<String, JellyfinUserData>>(emptyMap())
        private set

    private class JfSession(
        val playlist: Playlist,
        val itemId: String,
        val playSessionId: String,
        /** Playing a downloaded file (reports that fail are kept for later). */
        val local: Boolean,
        var started: Boolean = false,
        var stopped: Boolean = false,
        var lastReportMs: Long = 0,
        var positionMs: Long = 0,
        var durationMs: Long = 0,
    )

    private val jfSessions = HashMap<String, JfSession>()

    // ---- Jellyfin grid view (Movies/Shows; port of the iPhone's) ----

    enum class VodLayout { ROWS, GRID }
    /** Which list the grid's side panel shows. */
    enum class GridPanel { GENRES, YEARS, TAGS, SORT, SIZE }

    data class GridState(
        val playlistId: String,
        val entries: List<JellyfinEntry> = emptyList(),
        val total: Int? = null,
        val loading: Boolean = false,
        val error: String? = null,
        val loadedAtMs: Long = 0,
    ) {
        val done: Boolean get() = total?.let { entries.size >= it } ?: false
    }

    private var vodLayouts by mutableStateOf<Map<VodKind, VodLayout>>(emptyMap())

    /** Rows (shelves) or grid, per screen; saved on this box. Only Jellyfin servers have the grid. */
    fun vodLayout(kind: VodKind): VodLayout =
        vodLayouts[kind] ?: (if (prefs.string("vod_layout_${kind.key}") == "grid") VodLayout.GRID else VodLayout.ROWS)

    fun showsGrid(kind: VodKind): Boolean = vodSource?.isJellyfin == true && vodLayout(kind) == VodLayout.GRID

    fun setVodLayout(kind: VodKind, layout: VodLayout) {
        vodLayouts = vodLayouts + (kind to layout)
        prefs.putString("vod_layout_${kind.key}", layout.name.lowercase())
    }

    /** How big the grid's posters are, as posters across (Alex, Dec 2026). Medium is what it was before. */
    enum class PosterSize(val label: String, val columns: Int) { SMALL("Small", 8), MEDIUM("Medium", 6), LARGE("Large", 4) }

    private var savedPosterSize by mutableStateOf<PosterSize?>(null)

    /** One size for Movies and Shows; saved on this box. */
    var posterSize: PosterSize
        get() = savedPosterSize
            ?: prefs.string("vod_poster_size").let { s -> PosterSize.entries.firstOrNull { it.name.equals(s, ignoreCase = true) } }
            ?: PosterSize.MEDIUM
        set(value) {
            savedPosterSize = value
            prefs.putString("vod_poster_size", value.name.lowercase())
        }

    var vodGrids by mutableStateOf<Map<VodKind, GridState>>(emptyMap())
        private set
    var vodGridQueries by mutableStateOf<Map<VodKind, JellyfinLibraryQuery>>(emptyMap())
        private set
    var vodFilterChoices by mutableStateOf<Map<String, JellyfinFilterOptions>>(emptyMap())
        private set
    /** The grid's open side panel (Genres, Years, Tags, Sort by or Size), with its screen. */
    var vodGridPanel by mutableStateOf<Pair<VodKind, GridPanel>?>(null)
    /** Grid scroll positions, kept while you open a title and come back. */
    val vodGridStates = HashMap<VodKind, LazyGridState>()
    private val gridGeneration = HashMap<VodKind, Int>()

    fun gridQuery(kind: VodKind): JellyfinLibraryQuery = vodGridQueries[kind] ?: JellyfinLibraryQuery()

    fun filterOptions(kind: VodKind): JellyfinFilterOptions? {
        val p = vodSource ?: return null
        return vodFilterChoices["${p.id}|${kind.key}"]
    }

    /** The grid on screen: loads the first page (again after a minute, so watched marks catch up) and the filter choices. */
    fun openGrid(kind: VodKind) {
        val p = vodSource?.takeIf { it.isJellyfin } ?: return
        val key = "${p.id}|${kind.key}"
        if (vodFilterChoices[key] == null) viewModelScope.launch {
            runCatching { jf.filterOptions(p, kind) }.getOrNull()?.let { vodFilterChoices = vodFilterChoices + (key to it) }
        }
        val g = vodGrids[kind]
        if (g != null && g.playlistId == p.id && (g.loading || System.currentTimeMillis() - g.loadedAtMs < 60_000)) return
        loadGrid(kind, p, reset = true)
    }

    fun setGridQuery(kind: VodKind, query: JellyfinLibraryQuery) {
        vodGridQueries = vodGridQueries + (kind to query)
        vodGridStates.remove(kind)
        val p = vodSource?.takeIf { it.isJellyfin } ?: return
        loadGrid(kind, p, reset = true)
    }

    /** The next page, when the last posters come into view. */
    fun loadMoreGrid(kind: VodKind) {
        val p = vodSource ?: return
        val g = vodGrids[kind] ?: return
        if (g.playlistId != p.id || g.loading || g.done || g.error != null || gridQuery(kind).sort == JellyfinSort.RANDOM) return
        loadGrid(kind, p, reset = false)
    }

    private fun loadGrid(kind: VodKind, p: Playlist, reset: Boolean) {
        val gen = (gridGeneration[kind] ?: 0) + 1
        gridGeneration[kind] = gen
        val old = vodGrids[kind]?.takeIf { it.playlistId == p.id } ?: GridState(p.id)
        val start = if (reset) 0 else old.entries.size
        vodGrids = vodGrids + (kind to old.copy(loading = true, error = null))
        val query = gridQuery(kind)
        val ids = DownloadCenter.records
            .filter { it.playlistId == p.id && it.state == DownloadState.DONE }
            .map { it.item.itemId }.distinct()
        val limit = if (query.sort == JellyfinSort.RANDOM) 300 else 120
        viewModelScope.launch {
            try {
                val (entries, total) = jf.libraryPage(p, kind, query, ids, start, limit)
                if (gridGeneration[kind] != gen) return@launch
                val g = vodGrids[kind]?.takeIf { it.playlistId == p.id } ?: GridState(p.id)
                val all = if (reset) entries else g.entries + entries
                vodGrids = vodGrids + (kind to g.copy(
                    entries = all,
                    total = if (query.sort == JellyfinSort.RANDOM) all.size else total,
                    loading = false,
                    loadedAtMs = if (reset) System.currentTimeMillis() else g.loadedAtMs,
                ))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (gridGeneration[kind] != gen) return@launch
                vodGrids[kind]?.let { vodGrids = vodGrids + (kind to it.copy(loading = false, error = friendly(e))) }
            }
        }
    }

    private fun openJellyfin(p: Playlist, kind: VodKind) {
        viewModelScope.launch {
            try {
                val cats = listOf(Category("", "A–Z")) + jf.genres(p, kind)
                if (vodSource?.id != p.id) return@launch
                vodCategories = vodCategories + (kind to cats)
                vodCategoriesError = vodCategoriesError - kind
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (vodSource?.id == p.id) {
                    vodCategoriesError = vodCategoriesError + (kind to friendly(e))
                    vodOpenedAt.remove(kind)
                }
                return@launch
            }
            val recent = runCatching { jf.recentlyAdded(p, kind) }.getOrNull()
            if (recent != null && vodSource?.id == p.id) vodRecent = vodRecent + (kind to recent)
            val favs = runCatching { jf.favorites(p, kind) }.getOrNull()
            if (favs != null && vodSource?.id == p.id) jfFavorites = jfFavorites + (kind to favs)
            loadJellyfinResume(p)
        }
    }

    /** The server's Continue watching, for Movies/Shows and Home. Sends offline watch updates first. */
    fun loadJellyfinResume(p: Playlist? = vodSource) {
        if (p == null || !p.isJellyfin) return
        viewModelScope.launch {
            flushPendingWatch()
            val entries = runCatching { jf.resumeEntries(p) }.getOrNull() ?: return@launch
            if (vodSource?.id != p.id) return@launch
            jfResume = entries.mapNotNull { e ->
                val ud = e.userData ?: return@mapNotNull null
                val dur = e.duration ?: return@mapNotNull null
                VodResume(e.item, e.episode, (ud.position * 1000).toLong(), (dur * 1000).toLong(), ud.lastPlayedMs ?: 0L)
            }
        }
    }

    /** A spot or watched mark from the server: it wins unless this device saved one in the last 2 minutes. */
    private fun applyServerState(p: Playlist, item: VodItem, episode: Episode?, ud: JellyfinUserData, durationSec: Double?) {
        val itemId = episode?.id ?: item.itemId
        jfUserData = jfUserData + (itemId to ud)
        loadVodResumes(p.id)
        val sid = if (episode != null) "vod.e.${episode.id}" else "vod.m.${item.itemId}"
        val local = vodResumes[sid]
        if (local != null && System.currentTimeMillis() - local.updatedMs < 120_000) return
        val dur = ((durationSec ?: 0.0) * 1000).toLong()
        val at = ud.lastPlayedMs ?: 0L
        when {
            ud.position > 0 && dur > 0 -> vodResumes = vodResumes + (sid to VodResume(item, episode, (ud.position * 1000).toLong(), dur, at))
            local != null && (ud.played || at > local.updatedMs) -> vodResumes = vodResumes - sid
            else -> return
        }
        saveVodResumes()
    }

    fun isJellyfinFavorite(itemId: String) = jfUserData[itemId]?.favorite == true

    /** The player's favorite mark for a Jellyfin movie, or for the show an episode belongs to. */
    fun isVodFavorite(ch: Channel): Boolean {
        if (jfSessions[ch.streamId] == null) return false
        val item = vodNowPlaying[ch.streamId]?.first ?: return false
        return isJellyfinFavorite(item.itemId)
    }

    fun toggleVodFavorite(ch: Channel) {
        if (jfSessions[ch.streamId] == null) return
        val item = vodNowPlaying[ch.streamId]?.first ?: return
        setJellyfinFavorite(item, !isJellyfinFavorite(item.itemId))
    }

    fun isJellyfinPlayed(itemId: String) = jfUserData[itemId]?.played == true

    fun setJellyfinFavorite(item: VodItem, favorite: Boolean) {
        val p = vodSource?.takeIf { it.isJellyfin } ?: return
        val old = jfUserData[item.itemId] ?: JellyfinUserData(0.0, false, false, null)
        jfUserData = jfUserData + (item.itemId to old.copy(favorite = favorite))
        val list = jfFavorites[item.kind].orEmpty().filterNot { it.key == item.key }
        jfFavorites = jfFavorites + (item.kind to if (favorite) listOf(item) + list else list)
        viewModelScope.launch { runCatching { jf.setFavorite(p, item.itemId, favorite) } }
    }

    fun setJellyfinPlayed(itemId: String, played: Boolean) {
        val p = vodSource?.takeIf { it.isJellyfin } ?: return
        val old = jfUserData[itemId] ?: JellyfinUserData(0.0, false, false, null)
        jfUserData = jfUserData + (itemId to old.copy(played = played, position = 0.0))
        loadVodResumes(p.id)
        val gone = vodResumes.filterValues { (it.episode?.id ?: it.item.itemId) == itemId }.keys
        if (gone.isNotEmpty()) { vodResumes = vodResumes - gone; saveVodResumes() }
        jfResume = jfResume.filterNot { (it.episode?.id ?: it.item.itemId) == itemId }
        viewModelScope.launch { runCatching { jf.setPlayed(p, itemId, played) } }
    }

    /** Marks every episode of a show watched or not (one request for the show; the server marks each). */
    fun setShowPlayed(item: VodItem, info: SeriesInfo, played: Boolean) {
        val p = vodSource?.takeIf { it.isJellyfin } ?: return
        val ids = info.episodes.values.flatten().map { it.id } + item.itemId
        val next = jfUserData.toMutableMap()
        for (id in ids) {
            val old = next[id] ?: JellyfinUserData(0.0, false, false, null)
            next[id] = old.copy(played = played, position = 0.0)
        }
        jfUserData = next
        loadVodResumes(p.id)
        val gone = vodResumes.filterValues { it.item.key == item.key }.keys
        if (gone.isNotEmpty()) { vodResumes = vodResumes - gone; saveVodResumes() }
        jfResume = jfResume.filterNot { it.item.key == item.key }
        viewModelScope.launch { runCatching { jf.setPlayed(p, item.itemId, played) } }
    }

    /** The Favorites screen: the server's favorite movies, shows and episodes (like the iPhone's Favorites page). */
    fun loadJellyfinFavorites() {
        val p = vodSource?.takeIf { it.isJellyfin } ?: return
        viewModelScope.launch {
            for (kind in listOf(VodKind.MOVIES, VodKind.SERIES)) {
                val favs = runCatching { jf.favorites(p, kind) }.getOrNull() ?: continue
                if (vodSource?.id == p.id) jfFavorites = jfFavorites + (kind to favs)
            }
            val eps = runCatching { jf.favoriteEpisodes(p) }.getOrNull() ?: return@launch
            if (vodSource?.id != p.id) return@launch
            jfFavoriteEpisodes = eps
            val marks = jfUserData.toMutableMap()
            for (e in eps) {
                val id = e.episode?.id ?: continue
                marks[id] = (marks[id] ?: e.userData ?: JellyfinUserData(0.0, false, false, null)).copy(favorite = true)
            }
            jfUserData = marks
        }
    }

    /** An episode's own server favorite (the show keeps its own). */
    fun setJellyfinItemFavorite(itemId: String, favorite: Boolean) {
        val p = vodSource?.takeIf { it.isJellyfin } ?: return
        val old = jfUserData[itemId] ?: JellyfinUserData(0.0, false, false, null)
        jfUserData = jfUserData + (itemId to old.copy(favorite = favorite))
        if (!favorite) jfFavoriteEpisodes = jfFavoriteEpisodes.filterNot { it.episode?.id == itemId }
        viewModelScope.launch { runCatching { jf.setFavorite(p, itemId, favorite) } }
    }

    /** "More like this" on a show's page (Jellyfin only; IPTV providers don't say). */
    suspend fun similarTitles(item: VodItem): List<VodItem> {
        val p = vodSource?.takeIf { it.isJellyfin } ?: return emptyList()
        return runCatching { jf.similar(p, item) }.getOrDefault(emptyList())
    }

    /** The movie or episode behind a player channel, when it comes from a Jellyfin server. */
    fun jellyfinItemId(ch: Channel): String? = jfSessions[ch.streamId]?.itemId

    /** The movie (and episode) behind a player channel. */
    fun vodPlaying(ch: Channel): Pair<VodItem, Episode?>? = vodNowPlaying[ch.streamId]

    /** Plays the downloaded file when there is one, else the server's file as it is (ExoPlayer plays them all). */
    private fun jellyfinChannel(p: Playlist, sid: String, item: VodItem, episode: Episode?): Channel? {
        val itemId = episode?.id ?: item.itemId
        val local = DownloadCenter.localFile(p.id, itemId)
        val old = jfSessions[sid]?.takeIf { it.playlist.id == p.id && it.local == (local != null) && !it.started }
        val session = old ?: JfSession(p, itemId, UUID.randomUUID().toString().replace("-", ""), local != null)
        jfSessions[sid] = session
        val url = local?.let { android.net.Uri.fromFile(it).toString() }
            ?: JellyfinClient.streamUrl(p, itemId, episode?.ext ?: item.ext, session.playSessionId, prefs.jellyfinDeviceId)
            ?: return null
        vodNowPlaying[sid] = item to episode
        val name = episode?.let { "${item.name} · S${it.season} E${it.number}" } ?: item.name
        return Channel(playlistId = p.id, streamId = sid, num = 0, name = name, logo = item.poster, categoryId = "", epgId = null, url = url)
    }

    /** Called by the player about every 10 s: start, progress (at least 9 s apart) and the end. */
    private fun reportJellyfin(ch: Channel, positionMs: Long, durationMs: Long) {
        val s = jfSessions[ch.streamId] ?: return
        if (s.stopped) return
        s.positionMs = positionMs
        s.durationMs = durationMs
        val now = System.currentTimeMillis()
        val ended = positionMs >= durationMs - 1_000
        val event = when {
            ended -> JellyfinClient.PlaybackEvent.STOPPED
            !s.started -> JellyfinClient.PlaybackEvent.START
            now - s.lastReportMs >= 9_000 -> JellyfinClient.PlaybackEvent.PROGRESS
            else -> return
        }
        s.started = true
        s.lastReportMs = now
        sendJellyfin(s, event)
    }

    /** The player moved on (another channel, an episode, or closed): tell the server where it stopped. */
    private fun endJellyfin(ch: Channel?) {
        val s = ch?.let { jfSessions[it.streamId] } ?: return
        if (!s.started || s.stopped) return
        sendJellyfin(s, JellyfinClient.PlaybackEvent.STOPPED)
    }

    private fun sendJellyfin(s: JfSession, event: JellyfinClient.PlaybackEvent) {
        if (event == JellyfinClient.PlaybackEvent.STOPPED) {
            s.stopped = true
            // A new session for the next time this title plays.
            jfSessions.entries.removeAll { it.value === s }
        }
        val pos = s.positionMs / 1000.0
        val finished = s.durationMs > 0 && s.positionMs >= s.durationMs * 0.9
        viewModelScope.launch {
            try {
                jf.sendReport(s.playlist, event, s.itemId, s.playSessionId, pos)
                // The server marks a streamed title watched by itself; a downloaded one may not be its file.
                if (event == JellyfinClient.PlaybackEvent.STOPPED && s.local && finished) jf.setPlayed(s.playlist, s.itemId, true)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                if (s.local) DownloadCenter.load(getApplication())
                if (s.local) DownloadCenter.addPending(PendingWatchUpdate(s.playlist.id, s.itemId, pos, finished))
            }
            if (event == JellyfinClient.PlaybackEvent.STOPPED) {
                if (finished) jfUserData[s.itemId]?.let { jfUserData = jfUserData + (s.itemId to it.copy(played = true, position = 0.0)) }
                if (finished && s.local && prefs.deleteWatchedDownloads) {
                    DownloadCenter.record(s.playlist.id, s.itemId)?.takeIf { it.episode != null }?.let { DownloadCenter.remove(it.id) }
                }
                if (vodSource?.id == s.playlist.id) loadJellyfinResume(s.playlist)
            }
        }
    }

    private var flushing = false

    /** Sends watch updates saved while offline, oldest first; stops at the first that can't get through. */
    suspend fun flushPendingWatch() {
        if (flushing || DownloadCenter.pending.isEmpty()) return
        flushing = true
        try {
            for (u in DownloadCenter.pending.toList()) {
                val p = playlists.find { it.id == u.playlistId && it.isJellyfin }
                if (p == null) { DownloadCenter.dropPending(u); continue }
                try {
                    jf.sendWatchUpdate(p, u)
                    DownloadCenter.dropPending(u)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: JellyfinException) {
                    if (e.reason == JellyfinException.Reason.NOT_FOUND) DownloadCenter.dropPending(u) else break
                } catch (_: Exception) {
                    break
                }
            }
        } finally {
            flushing = false
        }
    }

    /** Skip intro / recap / credits times for what's playing (empty for live TV and Xtream titles). */
    suspend fun mediaSegments(ch: Channel): List<MediaSegment> {
        val s = jfSessions[ch.streamId] ?: return emptyList()
        return runCatching { jf.segments(s.playlist, s.itemId) }.getOrDefault(emptyList())
    }

    // ---- Adding a Jellyfin server ----

    fun addJellyfin(name: String, address: String, username: String, password: String, onResult: (String?) -> Unit) {
        if (address.isBlank() || username.isBlank()) {
            onResult("Please fill in the server address and username.")
            return
        }
        viewModelScope.launch {
            try {
                val info = jf.findServer(address)
                val login = jf.signIn(info, username.trim(), password)
                val p = Playlist(
                    id = UUID.randomUUID().toString().take(8),
                    name = name.trim().ifBlank { info.name },
                    server = info.address,
                    username = username.trim(),
                    password = "",
                    kind = Playlist.KIND_JELLYFIN,
                    jellyfin = login,
                )
                playlists = playlists + p
                prefs.savePlaylists(playlists)
                showAddPlaylist = false
                setVodSource(p.id)
                onResult(null)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                onResult(friendly(e))
            }
        }
    }

    /** Edit: a new address or password signs in again; a new name alone just renames. */
    fun updateJellyfin(old: Playlist, name: String, address: String, username: String, password: String, onResult: (String?) -> Unit) {
        viewModelScope.launch {
            try {
                val sameServer = address.isBlank() || JellyfinClient.candidateAddresses(address).firstOrNull() == old.server ||
                    address.trim().trimEnd('/') == old.server
                val updated = if (password.isEmpty() && sameServer && username.trim() == old.username) {
                    old.copy(name = name.trim().ifBlank { old.name })
                } else {
                    val info = jf.findServer(address.ifBlank { old.server })
                    val login = jf.signIn(info, username.trim().ifBlank { old.username }, password)
                    old.copy(name = name.trim().ifBlank { old.name }, server = info.address,
                        username = username.trim().ifBlank { old.username }, jellyfin = login)
                }
                playlists = playlists.map { if (it.id == old.id) updated else it }
                prefs.savePlaylists(playlists)
                closePlaylistEditor()
                if (vodSource?.id == old.id) resetVod()
                onResult(null)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                onResult(friendly(e))
            }
        }
    }

    // ---- Downloads ------------------------------------------------------------------
    // Rules in data/Downloads.kt (same as the iPhone's); files and the queue in data/DownloadCenter.kt.

    /** The Movies/Shows source list under the title (the pill was pressed). */
    var vodPickerOpen by mutableStateOf<VodKind?>(null)

    /** The Download picker on a movie or show page: the title and, for a show, the episode. */
    var downloadTarget by mutableStateOf<Pair<VodItem, Episode?>?>(null)

    /** The menu shows Downloads once there's a Jellyfin server or something downloaded. */
    val showDownloadsMenu: Boolean get() = playlists.any { it.isJellyfin } || DownloadCenter.records.isNotEmpty()

    data class DownloadChoice(
        val info: JellyfinMediaInfo,
        val qualities: List<DownloadQuality>,
        val storage: DownloadCenter.Storage,
    ) {
        /** "MKV · 4K · 18.4 GB" for the original, "about 3.9 GB" for a converted copy. */
        fun sizeText(q: DownloadQuality): String {
            if (q == DownloadQuality.ORIGINAL) {
                val parts = listOfNotNull(
                    info.container?.let { JellyfinClient.cleanExt(it).uppercase().ifEmpty { null } },
                    info.height?.let { h -> if (h >= 2000) "4K" else "${h}p" },
                    info.size?.let { ByteText.string(it) },
                )
                return parts.joinToString(" · ")
            }
            return q.estimatedBytes(info.duration ?: 0.0)?.let { "about " + ByteText.string(it) } ?: "Size not known yet"
        }
    }

    /** What the Download picker offers for a movie or episode (asks the server about the file). */
    suspend fun downloadChoice(item: VodItem, episode: Episode?): DownloadChoice {
        val p = vodSource?.takeIf { it.isJellyfin } ?: throw java.io.IOException("Downloads need a Jellyfin server")
        val info = jf.mediaInfo(p, episode?.id ?: item.itemId)
        val storage = withContext(Dispatchers.IO) { DownloadCenter.currentStorage(getApplication(), prefs) }
        return DownloadChoice(info, DownloadRules.offered(info.height, info.bitrate), storage)
    }

    fun startDownload(item: VodItem, episode: Episode?, quality: DownloadQuality, choice: DownloadChoice) {
        val p = vodSource?.takeIf { it.isJellyfin } ?: return
        DownloadCenter.load(getApplication())
        val r = downloadRecord(p, item, episode, quality, choice.info, choice.storage) ?: return
        DownloadCenter.enqueue(getApplication(), r)
    }

    private fun downloadRecord(
        p: Playlist, item: VodItem, episode: Episode?, quality: DownloadQuality,
        info: JellyfinMediaInfo?, storage: DownloadCenter.Storage,
    ): DownloadRecord? {
        val itemId = episode?.id ?: item.itemId
        val container = info?.container ?: episode?.ext ?: item.ext
        val url = DownloadRules.url(p, itemId, container, quality, prefs.jellyfinDeviceId) ?: return null
        val duration = info?.duration ?: (episode?.durationSec ?: 0).toDouble().takeIf { it > 0 }
        return DownloadRecord(
            playlistId = p.id,
            itemId = itemId,
            item = item,
            episode = episode,
            quality = quality,
            root = storage.root.path,
            path = p.id + "/" + DownloadRules.fileName(itemId, quality, container),
            bytesExpected = SeasonDownload.bytes(quality, info, episode?.durationSec),
            duration = duration,
            wifiOnly = downloadWifiOnly,
            url = url,
        )
    }

    // ---- Download season (every episode of a season at one quality) ----

    /** The season picker: the show, the season number and its episodes. */
    data class SeasonTarget(val item: VodItem, val season: Int, val seasonName: String, val episodes: List<Episode>)
    var seasonDownloadTarget by mutableStateOf<SeasonTarget?>(null)

    /** What the server says about each episode's file (asked four at a time; a failed one stays null). */
    suspend fun seasonFileInfo(eps: List<Episode>): Map<String, JellyfinMediaInfo?> {
        val p = vodSource?.takeIf { it.isJellyfin } ?: throw java.io.IOException("Downloads need a Jellyfin server")
        val gate = kotlinx.coroutines.sync.Semaphore(4)
        return kotlinx.coroutines.coroutineScope {
            eps.map { e ->
                async {
                    gate.acquire()
                    try {
                        e.id to runCatching { jf.mediaInfo(p, e.id) }.getOrNull()
                    } finally {
                        gate.release()
                    }
                }
            }.awaitAll().toMap()
        }
    }

    /** Episodes of this season already downloaded or downloading (they're skipped). */
    fun seasonAlreadyIds(eps: List<Episode>): Set<String> {
        val pid = vodSource?.id ?: return emptySet()
        val ids = eps.map { it.id }.toSet()
        return DownloadCenter.records.filter { it.playlistId == pid && it.itemId in ids }.map { it.itemId }.toSet()
    }

    fun seasonWatchedIds(eps: List<Episode>): Set<String> = eps.filter { isJellyfinPlayed(it.id) }.map { it.id }.toSet()

    /** Queues the episodes; the service downloads them one at a time, in order. */
    fun startSeasonDownload(item: VodItem, eps: List<Episode>, quality: DownloadQuality, infos: Map<String, JellyfinMediaInfo?>) {
        val p = vodSource?.takeIf { it.isJellyfin } ?: return
        val app = getApplication<Application>()
        DownloadCenter.load(app)
        viewModelScope.launch {
            val storage = withContext(Dispatchers.IO) { DownloadCenter.currentStorage(app, prefs) }
            val list = eps.mapNotNull { e -> downloadRecord(p, item, e, quality, infos[e.id], storage) }
            DownloadCenter.enqueueAll(app, list)
        }
    }

    fun downloadState(item: VodItem, episode: Episode?): DownloadRecord? {
        val p = vodSource ?: return null
        return DownloadCenter.record(p.id, episode?.id ?: item.itemId)
    }

    /** Resumes a paused or failed download (with a fresh address, in case the server key changed). */
    fun resumeDownload(r: DownloadRecord) {
        val p = playlists.find { it.id == r.playlistId }
        val container = if (r.quality == DownloadQuality.ORIGINAL) r.path.substringAfterLast('.') else null
        val url = p?.let { DownloadRules.url(it, r.itemId, container, r.quality, prefs.jellyfinDeviceId) }
        DownloadCenter.resume(getApplication(), r.id, url)
    }

    /** Plays a downloaded title from the Downloads screen (works offline, from any source). */
    fun playDownload(r: DownloadRecord) {
        val p = playlists.find { it.id == r.playlistId } ?: return
        if (!r.file.exists()) return
        loadVodResumes(p.id)
        val sid = r.streamId
        val old = jfSessions[sid]?.takeIf { it.local && !it.started }
        jfSessions[sid] = old ?: JfSession(p, r.itemId, UUID.randomUUID().toString().replace("-", ""), true)
        vodNowPlaying[sid] = r.item to r.episode
        val ch = Channel(playlistId = p.id, streamId = sid, num = 0, name = r.displayName, logo = r.item.poster,
            categoryId = "", epgId = null, url = android.net.Uri.fromFile(r.file).toString())
        play(listOf(ch), 0)
    }

    var downloadWifiOnly by mutableStateOf(prefs.downloadWifiOnly)
        private set
    var deleteWatchedDownloads by mutableStateOf(prefs.deleteWatchedDownloads)
        private set

    fun updateDownloadWifiOnly(v: Boolean) {
        downloadWifiOnly = v
        prefs.downloadWifiOnly = v
    }

    fun updateDeleteWatchedDownloads(v: Boolean) {
        deleteWatchedDownloads = v
        prefs.deleteWatchedDownloads = v
    }

    fun downloadStorages(): List<DownloadCenter.Storage> = DownloadCenter.storages(getApplication())

    fun currentDownloadStorage(): DownloadCenter.Storage = DownloadCenter.currentStorage(getApplication(), prefs)

    fun setDownloadStorage(s: DownloadCenter.Storage) {
        prefs.putString("download_root", s.root.path)
        downloadStorageVersion++
    }

    /** Bumped when the storage choice changes, so Settings reads it again. */
    var downloadStorageVersion by mutableStateOf(0)
        private set

    /** Home's Continue watching row: from the Movies and Shows source (Jellyfin cards carry a badge). */
    fun homeContinue(): List<VodResume> =
        (continueWatching(VodKind.MOVIES) + continueWatching(VodKind.SERIES)).sortedByDescending { it.updatedMs }.take(20)

    /** Home asks for it 2 s after opening, so games and channels come first. */
    fun loadContinueForHome() {
        val p = vodSource ?: return
        loadVodResumes(p.id)
        if (p.isJellyfin) loadJellyfinResume(p)
        loadOtherLibraries()
    }

    // ---- Other Jellyfin libraries (home videos, music videos, mixed folders; rules in data/JellyfinMedia.kt) ----

    /** The Movies/Shows server's libraries other than Movies and Shows: one side menu item each. */
    var otherLibraries by mutableStateOf<List<JellyfinMediaLibrary>>(emptyList())
        private set
    private var otherLibrariesFor: String? = null

    /** Saved list at once, the server's a moment later. Called when Home opens and when the source changes. */
    /** The Jellyfin server whose other libraries the menu lists: the Movies/Shows source when it's a Jellyfin server,
     *  else the first Jellyfin server. Opening one of its libraries makes it the Movies/Shows source. */
    val libraryServer: Playlist?
        get() = vodSource?.takeIf { it.isJellyfin } ?: playlists.firstOrNull { it.isJellyfin }

    fun loadOtherLibraries() {
        val p = libraryServer
        if (p == null) {
            otherLibraries = emptyList()
            otherLibrariesFor = null
            return
        }
        if (otherLibrariesFor != p.id) {
            otherLibrariesFor = p.id
            otherLibraries = prefs.otherLibraries(p.id)
        }
        viewModelScope.launch {
            val libs = runCatching { jf.otherLibraries(p) }.getOrNull() ?: return@launch
            if (otherLibrariesFor != p.id) return@launch
            if (libs != otherLibraries) otherLibraries = libs
            prefs.setOtherLibraries(p.id, libs)
            // A library that's gone from the server: leave its page.
            if (section == Section.LIBRARY && libs.none { it.id == openLibrary?.id }) section = Section.HOME
        }
    }

    /** The library the LIBRARY section shows. */
    var openLibrary by mutableStateOf<JellyfinMediaLibrary?>(null)
        private set
    /** Folders opened inside it, deepest last (Back goes up one). */
    var libraryPath by mutableStateOf<List<JellyfinFolder>>(emptyList())
        private set
    /** "All videos" (every video anywhere in the library) instead of the folder view. */
    var libraryAll by mutableStateOf(false)
        private set
    var librarySort by mutableStateOf(JellyfinFolderSort.NAME)
        private set
    var libraryPage by mutableStateOf<JellyfinFolderPage?>(null)
        private set
    var libraryLoading by mutableStateOf(false)
        private set
    var libraryError by mutableStateOf<String?>(null)
        private set
    var libraryResume by mutableStateOf<List<JellyfinEntry>>(emptyList())
        private set
    private var libraryJob: Job? = null
    /** Scroll spots per folder and view, so Back from a video's page lands where you were. */
    val libraryGridStates = HashMap<String, LazyGridState>()

    /** Side menu: show this library (the screen switches to it like any other menu item). */
    fun selectLibrary(lib: JellyfinMediaLibrary) {
        libraryServer?.let { if (it.id != vodSource?.id) setVodSource(it.id) }
        if (openLibrary?.id != lib.id) {
            openLibrary = lib
            libraryPath = emptyList()
            libraryAll = false
            libraryPage = null
            libraryResume = emptyList()
        }
        section = Section.LIBRARY
    }

    fun openLibraryFolder(f: JellyfinFolder) {
        libraryPath = libraryPath + f
        loadLibrary()
    }

    /** Back inside a library: up one folder. False at the top (the menu's own Back takes over). */
    fun libraryBack(): Boolean {
        if (libraryPath.isEmpty()) return false
        libraryPath = libraryPath.dropLast(1)
        loadLibrary()
        return true
    }

    fun setLibraryView(all: Boolean, sort: JellyfinFolderSort = librarySort) {
        if (all == libraryAll && sort == librarySort) return
        libraryAll = all
        librarySort = sort
        loadLibrary()
    }

    fun loadLibrary() {
        val lib = openLibrary ?: return
        val p = vodSource?.takeIf { it.isJellyfin } ?: return
        val parent = libraryPath.lastOrNull()?.id ?: lib.id
        val all = libraryAll
        val sort = librarySort
        libraryJob?.cancel()
        libraryPage = null
        libraryError = null
        libraryLoading = true
        libraryJob = viewModelScope.launch {
            if (libraryPath.isEmpty()) {
                launch { libraryResume = runCatching { jf.resumeEntries(p, lib.id) }.getOrDefault(emptyList()) }
            }
            try {
                libraryPage = jf.folderPage(p, parent, all, sort)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                libraryError = friendly(e)
            }
            libraryLoading = false
        }
    }

    /** The next page, as the last cards come into view. */
    fun loadMoreLibrary() {
        val page = libraryPage ?: return
        val lib = openLibrary ?: return
        val p = vodSource?.takeIf { it.isJellyfin } ?: return
        if (libraryLoading || page.received >= page.total) return
        val parent = libraryPath.lastOrNull()?.id ?: lib.id
        libraryLoading = true
        libraryJob = viewModelScope.launch {
            val more = runCatching { jf.folderPage(p, parent, libraryAll, librarySort, start = page.received) }.getOrNull()
            libraryPage = if (more == null) page.copy(received = page.total)
            else JellyfinFolderPage(page.folders + more.folders, page.videos + more.videos, more.total, page.received + maxOf(more.received, 1))
            libraryLoading = false
        }
    }

    /** Downloads screen opened: retry what's waiting and send offline watch updates. */
    fun openDownloads() {
        DownloadCenter.load(getApplication())
        DownloadCenter.kick(getApplication())
        viewModelScope.launch { flushPendingWatch() }
    }

    // ---- Loading ---------------------------------------------------------

    fun loadActive(force: Boolean = false) {
        val p = active ?: return
        loadJob?.cancel()
        loadJob = viewModelScope.launch {
            loadError = null
            if (!force) repo.loadCached(p)?.let { apply(it) }
            val age = repo.cacheAgeMs(p)
            if (force || channels.isEmpty() || age == null || age > REFRESH_AFTER_MS) {
                loading = true
                try {
                    apply(repo.fetch(p))
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    if (channels.isEmpty()) loadError = friendly(e)
                } finally {
                    loading = false
                }
            }
            // Account details (status, expiry, connections) only exist for Xtream logins.
            if (!p.isM3u) try {
                account = client.authenticate(p)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
            }
        }
    }

    private fun apply(data: LiveData) {
        categories = data.categories
        allChannels = data.channels
        groupCounts = data.channels.groupingBy { it.categoryId }.eachCount()
        playlistGuideUrls = data.guideUrls
        rebuildVisible()
        if (active?.isM3u == true) loadGuide()
    }

    // ---- M3U guide (XMLTV) ---------------------------------------------

    /**
     * Which guide files to use: a link you typed wins; otherwise the playlist's own list, cut down
     * to the countries of the channels you've kept shown (Free-TV lists 100+ files).
     */
    private fun guideSources(p: Playlist): List<String> {
        val typed = p.epgUrl?.trim()
        if (!typed.isNullOrEmpty() && typed !in playlistGuideUrls) {
            return typed.split(',').map { it.trim() }.filter { it.startsWith("http") }
        }
        val urls = playlistGuideUrls.ifEmpty { listOfNotNull(typed) }
        return Xmltv.chooseSources(urls, Xmltv.countryCodes(channels))
    }

    /**
     * Shows the saved guide right away, and downloads a fresh one when it's missing, older than
     * 12 hours, or [force] is set. Runs in the background; never holds up the app.
     */
    fun loadGuide(force: Boolean = false) {
        val p = active ?: return
        if (!p.isM3u || guideJob?.isActive == true) return
        val sources = guideSources(p)
        guideHasSource = sources.isNotEmpty()
        val chans = allChannels
        guideJob = viewModelScope.launch {
            val saved = repo.loadGuide(p.id)
            if (saved != null && active?.id == p.id) applyGuide(saved.first, saved.second, p.id)
            val stale = saved == null || System.currentTimeMillis() - saved.second > REFRESH_AFTER_MS
            if (!force && !stale) return@launch
            if (sources.isEmpty()) {
                if (active?.id == p.id) applyGuide(emptyMap(), null, p.id)
                return@launch
            }
            guideSyncing = true
            guideError = null
            try {
                val (programs, failures) = repo.downloadGuide(sources, chans)
                if (active?.id != p.id) return@launch
                if (failures == sources.size) {
                    guideError = "Couldn't download the guide."
                } else {
                    repo.saveGuide(p.id, programs)
                    applyGuide(programs, System.currentTimeMillis(), p.id)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                guideError = friendly(e)
            } finally {
                guideSyncing = false
            }
        }
    }

    /**
     * Starts the M3U guide over, for example after the shown groups changed (which changes which
     * guide files are needed).
     */
    fun reloadGuide() {
        guideJob?.cancel()
        guideJob = null
        loadGuide(force = true)
    }

    /** Puts the guide on every channel of the playlist (channels it doesn't cover show "No guide info"). */
    private fun applyGuide(programs: Map<String, List<Program>>, savedAt: Long?, playlistId: String) {
        val now = System.currentTimeMillis()
        for (ch in allChannels) {
            if (ch.playlistId == playlistId) epgState(ch.key).value = EpgEntry(programs[ch.key].orEmpty(), now, false)
        }
        guideLoadedFor = playlistId
        guideUpdatedMs = savedAt
        guideChannelCount = programs.count { it.value.isNotEmpty() }
    }

    /**
     * Every channel by key, for favorites and recently watched, with the list it was built from.
     * Built in the background once per channel list (it used to be rebuilt on the main thread each
     * time Home, the guide or Favorites drew). Read it as a key: it changes when a new one is ready.
     */
    var channelIndex by mutableStateOf<Pair<List<Channel>, Map<String, Channel>>>(emptyList<Channel>() to emptyMap())
        private set
    private var indexing: List<Channel>? = null

    private fun rebuildByKey() {
        val all = allChannels
        if (indexing === all || channelIndex.first === all) return
        indexing = all
        viewModelScope.launch(Dispatchers.Default) {
            val map = all.associateBy { it.key }
            withContext(Dispatchers.Main) { if (allChannels === all) channelIndex = all to map }
        }
    }

    /** Empty for the moment after a new channel list arrives (a stale list would show the old playlist's channels). */
    private fun byKey(): Map<String, Channel> {
        val (src, map) = channelIndex
        return if (src === allChannels) map else emptyMap()
    }

    private fun rebuildVisible() {
        val hidden = hiddenGroups
        val visible = if (hidden.isEmpty()) allChannels else allChannels.filter { it.categoryId !in hidden }
        channels = visible
        if (guideCategory != ALL_CATEGORIES && guideCategory != FAVORITES_CATEGORY && guideCategory in hidden) {
            guideCategory = ALL_CATEGORIES
        }
        // Search words and the game-to-channel matcher are prepared in the background, so launch and
        // typing stay quick.
        viewModelScope.launch(Dispatchers.Default) {
            val words = visible.map { ChannelSearch.words(it.name) }
            val squashed = visible.map { ChannelMatcher.normalize(it.name) }
            withContext(Dispatchers.Main) {
                if (channels === visible) {
                    searchWords = words
                    searchSquashed = squashed
                    searchIndexFor = visible
                }
            }
            val m = ChannelMatcher(visible)
            withContext(Dispatchers.Main) {
                if (channels === visible) {
                    matchCache.clear()
                    matcherFor = visible
                    matcher = m
                    matcherVersion++
                }
            }
        }
        rebuildByKey()
    }

    // ---- Channel groups --------------------------------------------------

    /** Groups that have channels, in the provider's order. */
    fun groupsWithChannels(): List<Category> = categories.filter { (groupCounts[it.id] ?: 0) > 0 }

    fun isGroupVisible(id: String) = id !in hiddenGroups

    fun setGroups(ids: Collection<String>, visible: Boolean) {
        hiddenGroups = if (visible) hiddenGroups - ids.toSet() else hiddenGroups + ids
        active?.id?.let { prefs.saveHiddenGroups(it, hiddenGroups) }
        rebuildVisible()
    }

    // ---- Movies and Shows follow channel groups ----

    /** A country whose live groups are all hidden is hidden in Movies and Shows too (unless turned off). */
    var vodFollowsGroups by mutableStateOf(prefs.vodFollowsGroups)
        private set

    fun updateVodFollowsGroups(value: Boolean) {
        vodFollowsGroups = value
        prefs.vodFollowsGroups = value
    }

    /** Country tags ("NL", "FR"...) whose live groups are all hidden. */
    fun hiddenCountryTags(): Set<String> {
        if (!vodFollowsGroups || hiddenGroups.isEmpty()) return emptySet()
        return groupPrefixes().filter { (_, ids) -> ids.all { it in hiddenGroups } }.map { it.first }.toSet()
    }


    private fun loadHiddenVod(playlistId: String): Map<VodKind, Set<String>> =
        VodKind.values().associateWith { prefs.hiddenVod(it.key, playlistId) }

    fun isVodCategoryShown(kind: VodKind, id: String) = id !in hiddenVodCategories[kind].orEmpty()

    fun setVodCategories(kind: VodKind, ids: Collection<String>, visible: Boolean) {
        val cur = hiddenVodCategories[kind].orEmpty()
        val next = if (visible) cur - ids.toSet() else cur + ids
        hiddenVodCategories = hiddenVodCategories + (kind to next)
        vodSource?.id?.let { prefs.saveHiddenVod(kind.key, it, next) }
    }

    /** For Settings: the saved categories, else just the categories from the provider (never the full catalog). */
    fun loadVodCategoriesForSettings(kind: VodKind) {
        val p = vodSource ?: return
        if (p.isM3u) return
        if (p.isJellyfin) {
            viewModelScope.launch {
                val cats = runCatching { jf.genres(p, kind) }.getOrNull() ?: return@launch
                if (vodSource?.id == p.id) vodCategories = vodCategories + (kind to listOf(Category("", "A–Z")) + cats)
            }
            return
        }
        val store = openVodStore(p)
        viewModelScope.launch {
            var cats = withContext(Dispatchers.IO) { runCatching { store.categories(kind) }.getOrDefault(emptyList()) }
            if (cats.isEmpty()) {
                try {
                    cats = client.vodCategories(p, kind)
                    withContext(Dispatchers.IO) { store.saveCategories(kind, cats) }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    if (vodStoreFor == p.id) vodCategoriesError = vodCategoriesError + (kind to friendly(e))
                    return@launch
                }
            }
            if (vodStoreFor != p.id || cats.isEmpty()) return@launch
            vodCategories = vodCategories + (kind to cats)
            vodCategoriesError = vodCategoriesError - kind
        }
    }

    /** Categories shown in Movies/Shows: not hidden by hand, and not in a country hidden in Channel groups. */
    fun visibleVodCategories(kind: VodKind): List<Category>? {
        val cats = vodCategories[kind] ?: return null
        val ids = hiddenVodCategories[kind].orEmpty()
        val tags = hiddenCountryTags()
        if (ids.isEmpty() && tags.isEmpty()) return cats
        return cats.filter { c -> c.id !in ids && (ChannelSearch.groupPrefix(c.name)?.let { it !in tags } ?: true) }
    }

    fun visibleVodItems(items: List<VodItem>): List<VodItem> {
        val tags = hiddenCountryTags()
        val byHand = hiddenVodCategories
        if (items.isEmpty() || (tags.isEmpty() && byHand.values.all { it.isEmpty() })) return items
        val names = HashMap<String, String>()
        if (tags.isNotEmpty()) vodCategories.forEach { (k, cats) -> cats.forEach { names["${k.key}:${it.id}"] = it.name } }
        return items.filter { item ->
            if (item.categoryId in byHand[item.kind].orEmpty()) return@filter false
            val tag = names["${item.kind.key}:${item.categoryId}"]?.let { ChannelSearch.groupPrefix(it) }
            tag == null || tag !in tags
        }
    }

    /**
     * Home's Movies/Shows slides: this week's TMDB trending titles the playlist has, best rated first,
     * topped up with its own best-rated titles reshuffled weekly. From the saved catalog only.
     */
    fun featuredVod(kind: VodKind): List<VodItem> =
        visibleVodItems(vodTop[kind].orEmpty()).filter { it.poster != null }.take(featured.slides)

    var vodTop by mutableStateOf<Map<VodKind, List<VodItem>>>(emptyMap())
        private set
    private val vodTopLoading = HashSet<VodKind>()

    /**
     * Works out the slides above. The only network call is TMDB's weekly list, at most once a day per
     * kind (cached in Prefs); without a key (BuildConfig.TMDB_KEY empty) or offline it's the fallback alone.
     */
    fun loadTopForHome(kind: VodKind) {
        val p = vodSource ?: return
        if (p.isM3u || vodTop.containsKey(kind) || kind in vodTopLoading) return
        vodTopLoading += kind
        if (p.isJellyfin) {
            viewModelScope.launch {
                val top = runCatching { FeaturedPicker.weeklyShuffle(jf.topRated(p, kind)) }.getOrDefault(emptyList())
                vodTopLoading -= kind
                if (vodSource?.id == p.id) vodTop = vodTop + (kind to top)
            }
            return
        }
        val store = openVodStore(p)
        val key = BuildConfig.TMDB_KEY
        val cacheKey = "tmdb_trending_${kind.key}"
        val cached = Tmdb.fromJson(prefs.string(cacheKey))
        val fetchedAt = prefs.string("${cacheKey}_at")?.toLongOrNull() ?: 0L
        viewModelScope.launch {
            val (result, cats) = withContext(Dispatchers.IO) {
                var titles = cached
                if (key.isNotEmpty() && System.currentTimeMillis() - fetchedAt > 24 * 3600_000L) {
                    val fresh = runCatching { Tmdb.fetchTrending(http, kind, key) }.getOrDefault(emptyList())
                    if (fresh.isNotEmpty()) {
                        titles = fresh
                        prefs.putString(cacheKey, Tmdb.toJson(fresh))
                        prefs.putString("${cacheKey}_at", System.currentTimeMillis().toString())
                    }
                }
                runCatching {
                    val matches = FeaturedPicker.trendingMatches(titles) { store.search(kind, it, 30) }
                    val trending = matches.map { it.first }
                    val seen = trending.map { it.key }.toHashSet()
                    val fallback = FeaturedPicker.weeklyShuffle(store.topRated(kind)).filter { it.key !in seen }
                    TopResult(
                        (trending + fallback).take(40),
                        // "#1 this week" = place among the playlist's own trending titles, in TMDB's order.
                        matches.sortedBy { it.second.rank }.mapIndexed { i, m -> m.first.key to i + 1 }.toMap(),
                        matches.mapNotNull { m -> m.second.backdrop?.let { m.first.key to it } }.toMap(),
                    ) to store.categories(kind)
                }.getOrDefault(TopResult(emptyList(), emptyMap(), emptyMap()) to emptyList())
            }
            vodTopLoading -= kind
            if (vodStoreFor != p.id) return@launch
            vodTop = vodTop + (kind to result.items)
            vodTrendRank = vodTrendRank + result.ranks
            vodBackdrops = result.backdrops + vodBackdrops
            if (!vodCategories.containsKey(kind) && cats.isNotEmpty()) vodCategories = vodCategories + (kind to cats)
        }
    }

    private class TopResult(val items: List<VodItem>, val ranks: Map<String, Int>, val backdrops: Map<String, String>)

    /** Place in this week's trending list (1 = most trending of the playlist's titles), by item key. */
    var vodTrendRank by mutableStateOf<Map<String, Int>>(emptyMap())
        private set
    /** Wide pictures that fill the Spotlight, by item key ("" = none; use the poster). From TMDB's list
     *  when it matched, else the provider's title info, asked for only when that slide shows. */
    var vodBackdrops by mutableStateOf<Map<String, String>>(emptyMap())
        private set
    private val backdropLoading = HashSet<String>()

    fun loadBackdrop(item: VodItem) {
        if (vodBackdrops.containsKey(item.key) || !backdropLoading.add(item.key)) return
        viewModelScope.launch {
            val url = runCatching {
                if (item.kind == VodKind.SERIES) seriesInfo(item).backdrop else movieInfo(item).backdrop
            }.getOrNull()
            backdropLoading -= item.key
            vodBackdrops = vodBackdrops + (item.key to (url ?: ""))
        }
    }

    /** Reads Recently added for Home's slides (disk only, never the network or a sync). */
    fun loadRecentForHome(kind: VodKind) {
        val p = vodSource ?: return
        if (p.isM3u || vodRecent.containsKey(kind)) return
        if (p.isJellyfin) {
            viewModelScope.launch {
                val items = runCatching { jf.recentlyAdded(p, kind) }.getOrDefault(emptyList())
                if (vodSource?.id == p.id && !vodRecent.containsKey(kind)) vodRecent = vodRecent + (kind to items)
            }
            return
        }
        val store = openVodStore(p)
        viewModelScope.launch {
            val (items, cats) = withContext(Dispatchers.IO) {
                runCatching { store.recentlyAdded(kind) to store.categories(kind) }.getOrDefault(emptyList<VodItem>() to emptyList())
            }
            if (vodStoreFor != p.id || vodRecent.containsKey(kind)) return@launch
            vodRecent = vodRecent + (kind to items)
            if (!vodCategories.containsKey(kind) && cats.isNotEmpty()) vodCategories = vodCategories + (kind to cats)
        }
    }

    /** Region tags found in group names ("US", "FR", ...) with their group ids, biggest first. */
    fun groupPrefixes(): List<Pair<String, List<String>>> {
        val map = LinkedHashMap<String, MutableList<String>>()
        for (c in groupsWithChannels()) {
            val tag = ChannelSearch.groupPrefix(c.name) ?: continue
            map.getOrPut(tag) { ArrayList() }.add(c.id)
        }
        return map.entries.map { it.key to it.value.toList() }
            .sortedWith(compareByDescending<Pair<String, List<String>>> { it.second.size }.thenBy { it.first })
    }

    private fun friendly(e: Exception): String = when (e) {
        is UnknownHostException -> "Can't find that server. Check the address."
        is SocketTimeoutException -> "The server took too long to respond."
        else -> e.message ?: "Something went wrong."
    }

    // ---- Sports ----------------------------------------------------------

    fun refreshSports() {
        if (sportsLoading) return
        viewModelScope.launch {
            sportsLoading = true
            try {
                val results = League.entries.map { l -> async { l to runCatching { sports.games(l) } } }.awaitAll()
                val next = games.toMutableMap()
                var failures = 0
                for ((l, r) in results) {
                    r.onSuccess { next[l] = it }.onFailure { failures++ }
                }
                games = next
                matchCache.clear()
                sportsError = if (failures == League.entries.size) "Couldn't reach the scores service." else null
                sportsUpdatedMs = System.currentTimeMillis()
            } finally {
                sportsLoading = false
            }
        }
    }

    val anyLive: Boolean get() = games.values.any { list -> list.any { it.state == GameState.LIVE } }

    fun sortedGames(list: List<Game>): List<Game> = list.sortedWith(
        compareBy<Game> { when (it.state) { GameState.LIVE -> 0; GameState.PRE -> 1; GameState.POST -> 2 } }
            .thenBy { if (it.state == GameState.POST) -it.startMs else it.startMs }
    )

    fun myGames(): List<Game> =
        sortedGames(games.values.flatten().filter { it.involves(favoriteTeams) })

    fun liveGames(): List<Game> = sortedGames(games.values.flatten().filter { it.state == GameState.LIVE })

    /** False for a moment after the channel list changes, while the matcher is built in the background. */
    val matcherReady: Boolean get() = matcher != null && matcherFor === channels

    fun matchesFor(game: Game): List<Channel> {
        val m = matcher // read first: screens redraw when it's ready
        if (m == null || matcherFor !== channels) return emptyList()
        val key = game.id + "|" + game.networks.joinToString(",")
        return matchCache.getOrPut(key) { m.match(game) }
    }

    fun loadTeams(league: League) {
        if (teams[league] != null) return
        viewModelScope.launch {
            teamsError = null
            try {
                val list = sports.teams(league)
                teams = teams + (league to list)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                teamsError = "Couldn't load teams: ${friendly(e)}"
            }
        }
    }

    fun isFavoriteTeam(t: Team) = t.key in favoriteTeams

    fun toggleTeam(t: Team) {
        favoriteTeams = if (t.key in favoriteTeams) favoriteTeams - t.key else favoriteTeams + t.key
        prefs.saveFavoriteTeams(favoriteTeams)
    }

    fun updateShowScores(value: Boolean) {
        showScores = value
        prefs.showScores = value
    }

    fun openSearch(query: String) {
        gameDetail = null
        searchQuery = query
        section = Section.SEARCH
    }

    // ---- TV guide --------------------------------------------------------

    fun guideChannels(category: String): List<Channel> = when (category) {
        FAVORITES_CATEGORY -> favoriteChannels()
        ALL_CATEGORIES -> channels
        else -> channels.filter { it.categoryId == category }
    }

    /** Fetches guide data for a channel if it's missing or stale. At most 4 requests run at once. */
    suspend fun ensureEpg(ch: Channel) {
        val p = playlists.find { it.id == ch.playlistId } ?: return
        if (p.isM3u) {
            // M3U guides come from XMLTV files, loaded for the whole playlist at once.
            if (guideLoadedFor != p.id && guideJob?.isActive != true) loadGuide()
            return
        }
        if (ch.epgId.isNullOrBlank()) return
        fun fresh(e: EpgEntry?): Boolean {
            if (e == null) return false
            val age = System.currentTimeMillis() - e.fetchedMs
            return age < if (e.failed) EPG_RETRY_MS else EPG_FRESH_MS
        }
        if (fresh(epgStates[ch.key]?.value)) return
        epgGate.withPermit {
            if (fresh(epgStates[ch.key]?.value)) return
            val entry = try {
                EpgEntry(client.shortEpg(p, ch.streamId), System.currentTimeMillis(), false)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                EpgEntry(emptyList(), System.currentTimeMillis(), true)
            }
            // Keep memory in check on the 2GB onn: forget the oldest channels' programs.
            val loaded = epgStates.values.count { it.value != null }
            if (loaded > EPG_MAX_CHANNELS) {
                epgStates.values.filter { it.value != null }.take(EPG_MAX_CHANNELS / 4).forEach { it.value = null }
            }
            epgState(ch.key).value = entry
        }
    }

    /** The program on now and the one after it, if the guide has them. */
    fun nowAndNext(ch: Channel): Pair<Program?, Program?> {
        val list = epgFor(ch.key)?.programs ?: return null to null
        val now = System.currentTimeMillis()
        val i = list.indexOfFirst { now >= it.startMs && now < it.endMs }
        if (i < 0) return null to list.firstOrNull { it.startMs > now }
        return list[i] to list.getOrNull(i + 1)
    }

    // ---- Home --------------------------------------------------------------

    /** Games for the Home row: live ones (your teams first), or else the next ones coming up. */
    fun homeGames(): Pair<String, List<Game>> {
        val all = games.values.flatten()
        val live = sortedGames(all.filter { it.state == GameState.LIVE })
        if (live.isNotEmpty()) {
            return "Live now" to (live.filter { it.involves(favoriteTeams) } + live.filterNot { it.involves(favoriteTeams) }).take(10)
        }
        val upcoming = sortedGames(all.filter { it.state == GameState.PRE })
        return "Coming up" to (upcoming.filter { it.involves(favoriteTeams) } + upcoming.filterNot { it.involves(favoriteTeams) }).take(10)
    }

    fun updateFeatured(value: FeaturedSettings) {
        featured = value
        prefs.featuredSettings = value.toJson()
    }

    fun toggleFeaturedGroup(id: String) {
        val p = active ?: return
        featuredGroupIds = if (id in featuredGroupIds) featuredGroupIds - id else featuredGroupIds + id
        prefs.saveFeaturedGroups(p.id, featuredGroupIds)
    }

    /** Series and Movies fall back to Sports until they can be synced. */
    val featuredKindsInUse: List<FeaturedKind>
        get() = FeaturedKind.entries.filter { it in featured.kinds && it.isAvailable }.ifEmpty { listOf(FeaturedKind.SPORTS) }

    /** "Sports", or "Sports & Live TV" when several are mixed. */
    val featuredKindsTitle: String get() = featuredKindsInUse.joinToString(" & ") { it.title }

    /** True while the first scores are still loading, so Home can hold the space instead of jumping. */
    val featuredLoading: Boolean
        get() = featured.enabled && FeaturedKind.SPORTS in featuredKindsInUse && sportsUpdatedMs == 0L

    fun featuredItems(): List<FeaturedItem> {
        if (!featured.enabled) return emptyList()
        val lists = featuredKindsInUse.map { kind ->
            when (kind) {
                FeaturedKind.LIVE -> featuredChannels().map { FeaturedItem.ChannelSlide(it) }
                FeaturedKind.MOVIES, FeaturedKind.SERIES ->
                    featuredVod(kind.vodKind ?: VodKind.MOVIES).map { FeaturedItem.VodSlide(it) }
                else -> featuredGames().map { FeaturedItem.GameSlide(it) }
            }
        }
        // Several kinds take turns: game, channel, game, channel… then whatever is left.
        val out = ArrayList<FeaturedItem>()
        var i = 0
        while (out.size < featured.slides && lists.any { i < it.size }) {
            for (list in lists) if (i < list.size && out.size < featured.slides) out += list[i]
            i++
        }
        return out
    }

    /** Your teams first, then live games from your leagues, then the next day's games, then later ones. */
    fun featuredGames(): List<Game> {
        val leagues = featured.leagues
        val mine = favoriteTeams
        val now = System.currentTimeMillis()
        val all = games.values.flatten().filter { g ->
            g.state != GameState.POST &&
                (g.involves(mine) || leagues == null || g.league in leagues) &&
                (g.state == GameState.LIVE || (featured.includeUpcoming && g.startMs > 0))
        }
        var list = all
        if (featured.onlyWithChannel && channels.isNotEmpty()) {
            // Wait the moment it takes to build the matcher, so the slides don't change under you.
            if (!matcherReady) return emptyList()
            // Nothing in your playlist carries any of them: show the games anyway rather than nothing.
            val withChannel = all.filter { matchesFor(it).isNotEmpty() }
            if (withChannel.isNotEmpty()) list = withChannel
        }
        val ordered = sortedGames(list)
        fun soon(g: Game) = g.startMs - now < 24 * 3600_000L
        val live = ordered.filter { it.state == GameState.LIVE }
        val pre = ordered.filter { it.state == GameState.PRE }
        return listOf(
            live.filter { it.involves(mine) },
            live.filterNot { it.involves(mine) },
            pre.filter { soon(it) && it.involves(mine) },
            pre.filter { soon(it) && !it.involves(mine) },
            pre.filter { !soon(it) && it.involves(mine) },
            pre.filter { !soon(it) && !it.involves(mine) },
        ).flatten().take(featured.slides)
    }

    /** Channels the Live TV slides can use, before checking the guide. */
    fun featuredChannelPool(): List<Channel> {
        val groups = featuredGroupIds.filter { isGroupVisible(it) }
        var pool = if (groups.isEmpty()) {
            favoriteChannels()
        } else {
            val set = groups.toSet()
            channels.filter { it.categoryId in set }
        }
        if (featured.favoritesFirst && groups.isNotEmpty()) {
            pool = pool.filter { isFavorite(it) } + pool.filterNot { isFavorite(it) }
        }
        // Only the first few get a guide lookup, so a big group never floods the provider.
        return pool.take(maxOf(featured.slides * 3, 12))
    }

    fun featuredChannels(): List<Channel> {
        val pool = featuredChannelPool()
        if (featured.onlyWithGuide) {
            val on = pool.filter { nowAndNext(it).first != null }
            if (on.isNotEmpty()) return on.take(featured.slides)
        }
        return pool.take(featured.slides)
    }

    /** One line for Settings: "Sports · Spotlight" or "Off". */
    val featuredSummary: String
        get() = if (featured.enabled) "$featuredKindsTitle · ${featured.style.title}" else "Off"

    // ---- Updates ---------------------------------------------------------

    fun checkForUpdate(manual: Boolean) {
        // Test builds (debug) carry a throwaway version number, so they'd always see "an update".
        if (BuildConfig.DEBUG && !manual) return
        if (checkingUpdate) return
        viewModelScope.launch {
            checkingUpdate = true
            if (manual) updateStatus = null
            try {
                val info = updater.latest()
                if (info != null && info.versionCode > BuildConfig.VERSION_CODE) {
                    update = info
                    showUpdatePrompt = true
                } else if (manual) {
                    updateStatus = "You're on the latest version."
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (manual) updateStatus = "Couldn't check for updates: ${friendly(e)}"
            } finally {
                checkingUpdate = false
            }
        }
    }

    fun installUpdate() {
        val info = update ?: return
        if (updateJob?.isActive == true) return
        if (!updater.canInstall()) {
            updateStatus = if (updater.openInstallPermission()) {
                "First, allow Kroma to install updates: turn Kroma on in the screen that opened, press Back, then choose Install again."
            } else {
                "First, allow Kroma to install updates: Settings → Apps (or Device Preferences) → Security & restrictions → Unknown sources → turn on Kroma. Then choose Install again."
            }
            return
        }
        updateJob = viewModelScope.launch {
            updateStatus = "Downloading…"
            updateProgress = 0f
            try {
                val file = updater.download(info) { updateProgress = it }
                updateStatus = "Opening the installer…"
                updater.install(file)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                updateStatus = "Update failed: ${friendly(e)}"
            } finally {
                updateProgress = null
            }
        }
    }

    // ---- Favorites -------------------------------------------------------

    fun isFavorite(ch: Channel) = ch.key in favorites

    fun toggleFavorite(ch: Channel) {
        if (ch.isVod) return
        favorites = if (ch.key in favorites) favorites - ch.key else favorites + ch.key
        prefs.saveFavorites(favorites)
    }

    fun favoriteChannels(): List<Channel> = byKey().let { m -> favorites.mapNotNull { m[it] } }

    // ---- Search ----------------------------------------------------------

    /** Whole-word search over visible channels ("|us|" finds |US| channels, not "Museum"). */
    fun search(query: String): List<Channel> {
        val list = channels
        if (searchIndexFor !== list) {
            searchWords = list.map { ChannelSearch.words(it.name) }
            searchSquashed = list.map { ChannelMatcher.normalize(it.name) }
            searchIndexFor = list
        }
        return ChannelSearch.search(query, searchWords, searchSquashed).map { list[it] }
    }

    private fun normalize(s: String) = buildString(s.length) {
        for (c in s) if (c.isLetterOrDigit()) append(c.lowercaseChar())
    }

    // ---- Settings --------------------------------------------------------

    fun updateAccent(c: Color) {
        AppColors.setAccent(c)
        prefs.accentColor = c.toArgb()
    }

    fun updateGuideList(value: Boolean) {
        guideList = value
        prefs.guideListView = value
    }

    fun updateStreamFormat(format: String) {
        streamFormat = format
        prefs.streamFormat = format
    }

    fun updateTabletMenu(value: Boolean) {
        tabletMenu = value
        prefs.tabletMenu = value
    }

    fun updateCompact(value: Boolean) {
        compact = value
        prefs.compactList = value
    }

    fun filterChannels(list: List<Channel>, filter: String): List<Channel> {
        val words = ChannelSearch.words(filter)
        if (words.isEmpty()) return list
        return list.filter { ChannelSearch.matches(ChannelSearch.words(it.name), words) }
    }

    fun updateInvertKeys(value: Boolean) {
        invertKeys = value
        prefs.invertChannelKeys = value
    }

    fun updateAutoplayNext(value: Boolean) { autoplayNext = value; prefs.autoplayNext = value }
    fun updateAutoSkipIntros(value: Boolean) { autoSkipIntros = value; prefs.autoSkipIntros = value }
    fun updateAutoSkipCredits(value: Boolean) { autoSkipCredits = value; prefs.autoSkipCredits = value }
    fun updateAudioLanguage(value: String) { audioLanguage = value; prefs.audioLanguage = value }

    // ---- Playback --------------------------------------------------------

    fun play(queue: List<Channel>, index: Int) {
        queue.getOrNull(index).let { next -> if (next?.streamId != currentChannel?.streamId) endJellyfin(currentChannel) }
        pauseVodForPlayback()
        playQueue = queue
        playIndex = index
        playerMini = false
        queue.getOrNull(index)?.takeIf { !it.isVod }?.let { addRecent(it) }
    }

    /** Puts a channel at the front of Recently watched (Home). */
    private fun addRecent(ch: Channel) {
        if (recents.firstOrNull() == ch.key) return
        recents = (listOf(ch.key) + recents.filterNot { it == ch.key }).take(MAX_RECENTS)
        prefs.saveRecents(recents)
    }

    fun recentChannels(): List<Channel> = byKey().let { m -> recents.mapNotNull { m[it] } }

    /** Back to full screen from the small window. */
    fun maximizePlayer() {
        playerMini = false
    }

    /** Back in the player: keep watching in a small window and return to the screen behind. */
    fun minimizePlayer() {
        pendingFocusKey = currentChannel?.key
        playerMini = true
    }

    fun zap(delta: Int) {
        if (playQueue.isEmpty()) return
        pauseVodForPlayback()
        endJellyfin(currentChannel)
        playIndex = (playIndex + delta).mod(playQueue.size)
        currentChannel?.takeIf { !it.isVod }?.let { addRecent(it) }
    }

    /**
     * The episode after the one playing: the next in the queue, else (at the end of a season) the first
     * episode of the next season, from the show's details already loaded. Null for movies and live TV.
     */
    fun nextEpisode(): Channel? {
        val cur = currentChannel ?: return null
        if (!cur.isVod) return null
        if (playIndex < playQueue.size - 1) return playQueue[playIndex + 1].takeIf { it.streamId.startsWith("vod.e.") }
        val (item, ep) = vodNowPlaying[cur.streamId] ?: return null
        if (ep == null) return null
        val info = seriesInfos[item.key] ?: return null
        val seasons = info.seasons.filter { it != 0 }.sorted()
        val next = info.episodes[ep.season].orEmpty().filter { it.number > ep.number }.minByOrNull { it.number }
            ?: seasons.firstOrNull { it > ep.season }?.let { s -> info.episodes[s].orEmpty().minByOrNull { it.number } }
            ?: return null
        if (playQueue.any { it.streamId == "vod.e.${next.id}" }) return null // a shuffled queue that ran out
        return vodChannel(item, next)
    }

    /** Plays [nextEpisode] (adding it to the queue when it starts a new season). False when there is none. */
    fun playNextEpisode(): Boolean {
        val next = nextEpisode() ?: return false
        if (playIndex < playQueue.size - 1) { zap(1); return true }
        playQueue = playQueue + next
        zap(1)
        return true
    }

    fun stopPlayback() {
        endJellyfin(currentChannel)
        pendingFocusKey = currentChannel?.key
        playQueue = emptyList()
        playIndex = -1
        playerMini = false
    }

    fun mediaItem(ch: Channel): MediaItem? {
        ch.url?.let { url ->
            // M3U channels: let the player work out the format, with a hint for the common ones.
            val lower = url.substringBefore('?').lowercase()
            val mime = when {
                lower.endsWith(".m3u8") -> MimeTypes.APPLICATION_M3U8
                lower.endsWith(".mpd") -> MimeTypes.APPLICATION_MPD
                else -> null
            }
            return MediaItem.Builder().setUri(url).apply { if (mime != null) setMimeType(mime) }.build()
        }
        val p = playlists.find { it.id == ch.playlistId } ?: return null
        val url = client.streamUrl(p, ch, streamFormat)
        return MediaItem.Builder()
            .setUri(url)
            .setMimeType(if (streamFormat == "m3u8") MimeTypes.APPLICATION_M3U8 else MimeTypes.VIDEO_MP2T)
            .build()
    }
}
