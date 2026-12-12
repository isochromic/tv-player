package io.github.isochromic.tv

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.mutableStateOf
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
    GUIDE("TV Guide"),
    SPORTS("Sports"),
    MOVIES("Movies"),
    SHOWS("Shows"),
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
    val active: Playlist? get() = playlists.find { it.id == activeId } ?: playlists.firstOrNull()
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
    private var matcher: ChannelMatcher? = null
    private var matcherFor: List<Channel>? = null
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
    var guideCategory by mutableStateOf(if (favorites.isNotEmpty()) FAVORITES_CATEGORY else ALL_CATEGORIES)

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
            hiddenVodCategories = loadHiddenVod(it)
        }
        loadActive()
        checkForUpdate(manual = false)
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
        if (id != activeId) resetVod()
        activeId = id
        prefs.activePlaylistId = id
        categories = emptyList()
        channels = emptyList()
        allChannels = emptyList()
        groupCounts = emptyMap()
        hiddenGroups = prefs.hiddenGroups(id)
        hiddenVodCategories = loadHiddenVod(id)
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
        if (vodStoreFor == id) resetVod()
        VodStore.delete(getApplication<Application>(), id)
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
            onImport = { incoming -> withContext(Dispatchers.Main) { importFromPhone(incoming) } },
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
                phoneImportStatus = if (what.isEmpty()) "Got it from ${e.from}. You already had everything it sent."
                else "Got it from ${e.from}: " + what + "."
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
    fun importFromPhone(incoming: Incoming): ImportResult {
        var added = 0
        var updated = 0
        var newFavorites = 0
        var groupsSet = 0
        val before = active?.id
        val list = playlists.toMutableList()
        val changedIds = mutableSetOf<String>()
        var firstNew: String? = null
        val favs = favorites.toMutableList()
        incoming.playlists.forEach { item ->
            val raw = item.playlist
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
        return ImportResult(added, updated, newFavorites, newTeams, groupsSet, settings)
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
        val p = active ?: return
        if (p.isM3u) return
        val store = openVodStore(p)
        viewModelScope.launch {
            val sums = withContext(Dispatchers.IO) { VodKind.values().associateWith { store.summary(it) } }
            if (vodStoreFor != p.id) return@launch
            sums.forEach { (k, s) -> setVod(k) { it.copy(summary = s) } }
        }
    }

    fun syncVod(kind: VodKind) {
        val p = active ?: return
        if (p.isM3u || vodJobs[kind]?.isActive == true) return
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
        vodDetail = null
        vodPanel = null
        vodStore?.close()
        vodStore = null
        vodStoreFor = null
    }

    /** One line for Settings (and later the progress strip). */
    fun vodStatusLine(kind: VodKind): String {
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
        val p = active ?: return
        if (p.isM3u) return
        val now = System.currentTimeMillis()
        vodOpenedAt[kind]?.let { if (now - it < 60_000) return }
        vodOpenedAt[kind] = now
        loadVodResumes(p.id)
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
        val p = active ?: return
        val key = vodShelfKey(kind, categoryId)
        if (vodShelves.containsKey(key) || !vodShelfLoading.add(key)) return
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
        val p = active ?: return emptyList()
        if (p.isM3u || query.isBlank()) return emptyList()
        val store = openVodStore(p)
        return withContext(Dispatchers.IO) { runCatching { store.search(kind, query, 40) }.getOrDefault(emptyList()) }
    }

    suspend fun movieInfo(item: VodItem): MovieInfo {
        movieInfos[item.key]?.let { return it }
        val p = active ?: throw java.io.IOException("No playlist")
        return client.movieInfo(p, item).also { movieInfos[item.key] = it }
    }

    suspend fun seriesInfo(item: VodItem): SeriesInfo {
        seriesInfos[item.key]?.let { return it }
        val p = active ?: throw java.io.IOException("No playlist")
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
        val p = active ?: return null
        val sid = if (episode != null) "vod.e.${episode.id}" else "vod.m.${item.itemId}"
        val url = if (episode != null) client.vodUrl(p, "series", episode.id, episode.ext)
        else client.vodUrl(p, "movie", item.itemId, item.ext)
        vodNowPlaying[sid] = item to episode
        val name = episode?.let { "${item.name} · S${it.season} E${it.number}" } ?: item.name
        return Channel(playlistId = p.id, streamId = sid, num = 0, name = name, logo = item.poster, categoryId = "", epgId = null, url = url)
    }

    fun playVod(queue: List<Channel>, index: Int, fromStart: Boolean = false) {
        val ch = queue.getOrNull(index) ?: return
        if (fromStart && vodResumes.containsKey(ch.streamId)) {
            vodResumes = vodResumes - ch.streamId
            saveVodResumes()
        }
        play(queue, index)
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
        loadVodResumes(ch.playlistId)
        vodResumes = vodResumes + (ch.streamId to VodResume(item, episode, positionMs, durationMs, System.currentTimeMillis()))
        saveVodResumes()
    }

    /** Unfinished movies and shows, newest first; one entry per show (its latest episode). */
    fun continueWatching(kind: VodKind): List<VodResume> {
        val seen = HashSet<String>()
        return vodResumes.values
            .filter { it.item.kind == kind && it.positionMs > 30_000 }
            .sortedByDescending { it.updatedMs }
            .filter { seen.add(it.item.key) }
            .filter { !it.finished || it.episode != null }
    }

    /** Settings > History: how many titles Continue watching holds for this playlist. */
    fun continueWatchingCount(): Int {
        val p = active ?: return 0
        if (vodResumesFor != p.id) return 0
        return VodKind.values().sumOf { continueWatching(it).size }
    }

    /** Reads the saved resume points (small; for Settings > History). */
    fun loadResumesForSettings() {
        active?.let { loadVodResumes(it.id) }
    }

    /** Clears Continue watching (and the resume points behind it) for the playlist in use. */
    fun clearContinueWatching() {
        val p = active ?: return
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

    private fun rebuildVisible() {
        val hidden = hiddenGroups
        val visible = if (hidden.isEmpty()) allChannels else allChannels.filter { it.categoryId !in hidden }
        channels = visible
        if (guideCategory != ALL_CATEGORIES && guideCategory != FAVORITES_CATEGORY && guideCategory in hidden) {
            guideCategory = ALL_CATEGORIES
        }
        // Search words are prepared in the background so typing stays quick.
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
        }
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
        active?.id?.let { prefs.saveHiddenVod(kind.key, it, next) }
    }

    /** For Settings: the saved categories, else just the categories from the provider (never the full catalog). */
    fun loadVodCategoriesForSettings(kind: VodKind) {
        val p = active ?: return
        if (p.isM3u) return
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
        val p = active ?: return
        if (p.isM3u || vodTop.containsKey(kind) || kind in vodTopLoading) return
        vodTopLoading += kind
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
        val p = active ?: return
        if (p.isM3u || vodRecent.containsKey(kind)) return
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

    fun matchesFor(game: Game): List<Channel> {
        if (matcherFor !== channels) {
            matcher = ChannelMatcher(channels)
            matcherFor = channels
            matchCache.clear()
        }
        val key = game.id + "|" + game.networks.joinToString(",")
        return matchCache.getOrPut(key) { matcher?.match(game).orEmpty() }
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

    fun favoriteChannels(): List<Channel> {
        val byKey = allChannels.associateBy { it.key }
        return favorites.mapNotNull { byKey[it] }
    }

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

    // ---- Playback --------------------------------------------------------

    fun play(queue: List<Channel>, index: Int) {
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

    fun recentChannels(): List<Channel> {
        val byKey = allChannels.associateBy { it.key }
        return recents.mapNotNull { byKey[it] }
    }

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
        playIndex = (playIndex + delta).mod(playQueue.size)
        currentChannel?.takeIf { !it.isVod }?.let { addRecent(it) }
    }

    fun stopPlayback() {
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
