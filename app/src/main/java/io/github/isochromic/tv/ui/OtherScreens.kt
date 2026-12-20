package io.github.isochromic.tv.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.focus.onFocusChanged
import androidx.tv.material3.Border
import androidx.tv.material3.ClickableSurfaceDefaults
import androidx.tv.material3.Surface
import androidx.tv.material3.Text
import io.github.isochromic.tv.AppViewModel
import io.github.isochromic.tv.BuildConfig
import io.github.isochromic.tv.data.AudioLanguage
import io.github.isochromic.tv.data.Playlist
import io.github.isochromic.tv.data.VodKind
import kotlinx.coroutines.delay
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

@Composable
fun FavoritesScreen(vm: AppViewModel) {
    val list = remember(vm.channels, vm.favorites, vm.channelIndex) { vm.favoriteChannels() }
    // Jellyfin as the Movies/Shows source: its favorite movies, shows and episodes go above the channels.
    val jellyfin = vm.vodSource?.isJellyfin == true
    LaunchedEffect(vm.vodSource?.id) {
        if (!jellyfin) return@LaunchedEffect
        delay(300)
        vm.loadJellyfinFavorites()
    }
    val hasServerFavs = jellyfin && (vm.jfFavorites.values.any { it.isNotEmpty() } || vm.jfFavoriteEpisodes.isNotEmpty())
    if (hasServerFavs) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 40.dp)) {
            item(key = "title") { ScreenTitle("Favorites", "From ${vm.vodSource?.name ?: "your server"} and your channels") }
            item(key = "server") { JellyfinFavoriteRows(vm) }
            item(key = "channels_title") {
                Text("Channels", fontSize = 20.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 4.dp, bottom = 8.dp))
            }
            if (list.isEmpty()) {
                item(key = "channels_empty") { DimText("On any channel in Live TV, hold OK to add it here.") }
            }
            itemsIndexed(list, key = { _, c -> c.key }) { index, ch ->
                ChannelRow(
                    channel = ch,
                    favorite = true,
                    onClick = { vm.play(list, index) },
                    onLongClick = { vm.toggleFavorite(ch) },
                    compact = vm.compact,
                )
            }
        }
        return
    }
    Column(Modifier.fillMaxSize()) {
        ScreenTitle("Favorites", if (list.isEmpty()) null else "${list.size} channels  ·  Hold OK to remove")
        if (list.isEmpty()) {
            CenterMessage("No favorites yet", "On any channel in Live TV, hold OK to add it here.")
        } else {
            ChannelList(list, vm, Modifier.fillMaxSize())
        }
    }
}

@Composable
fun SearchScreen(vm: AppViewModel) {
    val results = remember(vm.searchQuery, vm.channels) { vm.search(vm.searchQuery) }
    Column(Modifier.fillMaxSize()) {
        ScreenTitle("Search")
        TvTextField(
            value = vm.searchQuery,
            onValueChange = { vm.searchQuery = it },
            label = "Channel name",
            placeholder = "Try ESPN, Fox, NBC…",
            imeAction = ImeAction.Search,
            modifier = Modifier.width(520.dp),
        )
        Spacer(Modifier.height(16.dp))
        when {
            vm.searchQuery.isBlank() ->
                DimText("Press OK on the box above to type. Your remote's mic button works on the keyboard too.")
            else -> {
                // Movies and shows from the saved catalog (nothing to show until it has been downloaded once).
                VodSearchRow(vm, vm.searchQuery)
                if (results.isEmpty()) {
                    DimText("No channels match \"${vm.searchQuery}\".")
                } else {
                    DimText("${results.size} channels")
                    ChannelList(results, vm, Modifier.fillMaxSize())
                }
            }
        }
    }
}

@Composable
fun SettingsScreen(vm: AppViewModel) {
    // Movies/Shows: read the saved counts only now (never at launch).
    LaunchedEffect(vm.active?.id, vm.vodSource?.id) {
        vm.loadVodSummaries()
        vm.loadResumesForSettings()
    }
    // Audio language: OK opens the list of languages under the row; picking one closes it.
    var audioLangOpen by remember { mutableStateOf(false) }
    val audioLangRow = remember { FocusRequester() }
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(bottom = 40.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        item { ScreenTitle("Settings") }

        item { SettingHeader("Playlists") }
        vm.playlists.forEach { p ->
            item(key = "pl_${p.id}") {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    val inUse = p.id == vm.active?.id
                    val forVod = p.id == vm.vodSource?.id && vm.vodSources().size > 1
                    TvRow(
                        onClick = { if (!inUse && !(p.isJellyfin && forVod)) vm.setActive(p.id) },
                        selected = inUse || (p.isJellyfin && p.id == vm.vodSource?.id),
                        modifier = Modifier.weight(1f),
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(p.name, fontSize = 17.sp)
                            DimText(if (p.isJellyfin) "Jellyfin · ${p.server}" else p.server, size = 13)
                        }
                        when {
                            inUse && forVod -> DimText("In use · Movies and Shows", size = 13)
                            inUse -> DimText("In use", size = 13)
                            forVod -> DimText("Movies and Shows", size = 13)
                        }
                    }
                    Spacer(Modifier.width(12.dp))
                    TvButton("Edit", onClick = { vm.startEditing(p) })
                    Spacer(Modifier.width(12.dp))
                    TvButton("Remove", onClick = { vm.deletePlaylist(p.id) }, danger = true)
                }
            }
        }
        item {
            Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                TvButton("Add playlist", onClick = { vm.showAddPlaylist = true })
                TvButton("Import from phone", onClick = { vm.openPhoneImport() })
                TvButton(if (vm.loading) "Refreshing…" else "Refresh channels", onClick = { vm.loadActive(force = true) })
            }
        }
        item {
            val groups = vm.groupsWithChannels()
            val shown = groups.count { vm.isGroupVisible(it.id) }
            Column(Modifier.padding(top = 8.dp)) {
                SettingToggle(
                    title = "Channel groups",
                    value = if (shown == groups.size) "All shown" else "$shown of ${groups.size} shown",
                    hint = "Hide groups you don't watch, like other countries. They disappear from the guide, search and sports.",
                    onClick = { if (groups.isNotEmpty()) vm.showGroupPicker = true },
                )
            }
        }
        item {
            val a = vm.account
            if (a != null) {
                val parts = buildList {
                    a.status?.let { add(it) }
                    a.expiresAtSec?.let {
                        add("expires " + SimpleDateFormat("MMM d, yyyy", Locale.US).format(Date(it * 1000)))
                    }
                    a.maxConnections?.let { add("$it connection${if (it == 1) "" else "s"} allowed") }
                }
                DimText("Account: " + parts.joinToString("  ·  "), Modifier.padding(top = 10.dp, start = 4.dp))
            }
        }

        if (vm.vodSource != null) {
            VodKind.values().forEach { kind ->
                if (vm.vodSource?.isXtream == true) item(key = "vod_${kind.key}") {
                    val syncing = vm.vodStatus[kind]?.syncing == true
                    SettingToggle(
                        title = kind.label,
                        value = vm.vodStatusLine(kind),
                        hint = if (syncing) "Downloading in the background; it pauses while a stream starts. Press OK to cancel."
                        else "Downloads only when you ask, never at launch. Press OK to update now.",
                        onClick = { if (syncing) vm.cancelVod(kind) else vm.syncVod(kind) },
                    )
                }
                item(key = "vodcats_${kind.key}") {
                    val hidden = vm.hiddenVodCategories[kind].orEmpty().size
                    SettingToggle(
                        title = if (kind == VodKind.SERIES) "Show categories" else "Movie categories",
                        value = if (hidden == 0) "All shown" else "$hidden hidden",
                        hint = "Pick which categories show in ${kind.label}. Press OK to choose.",
                        onClick = { vm.showVodCategories = kind },
                    )
                }
            }
        }
        if (vm.active?.isM3u == true) {
            item {
                val updated = vm.guideUpdatedMs
                SettingToggle(
                    title = "TV guide",
                    value = when {
                        vm.guideSyncing -> "Updating…"
                        vm.guideError != null -> "Couldn't update"
                        !vm.guideHasSource && updated == null -> "No guide link"
                        updated != null -> "${vm.guideChannelCount} channels · " +
                            android.text.format.DateUtils.getRelativeTimeSpanString(updated).toString()
                        else -> "Not loaded"
                    },
                    hint = "From the playlist's guide files, only for channels you've kept shown. Updates every 12 hours; press OK to update now.",
                    onClick = { vm.loadGuide(force = true) },
                )
            }
        }
        item { SettingHeader("Home") }
        item {
            SettingToggle(
                title = "Featured",
                value = vm.featuredSummary,
                hint = "The slider at the top of Home: games or what's on now, big or compact.",
                onClick = { vm.showFeaturedSettings = true },
            )
        }
        item { SettingHeader("Sports") }
        item {
            SettingToggle(
                title = "Scores",
                value = if (vm.showScores) "Shown" else "Hidden",
                hint = "Hide scores to avoid spoilers. Game times and channels still show.",
                onClick = { vm.updateShowScores(!vm.showScores) },
            )
        }
        item {
            SettingToggle(
                title = "My teams",
                value = if (vm.favoriteTeams.isEmpty()) "None yet" else "${vm.favoriteTeams.size} selected",
                hint = "Choose favorite teams in the NFL, NBA, MLB, NHL and NCAAF.",
                onClick = { vm.showTeamPicker = true },
            )
        }

        item { SettingHeader("Appearance") }
        item { AccentPicker(vm) }
        item {
            SettingToggle(
                title = "TV Guide layout",
                value = if (vm.guideList) "List" else "Grid",
                hint = "Grid shows shows over time. List shows bigger channel rows with what's on now.",
                onClick = { vm.updateGuideList(!vm.guideList) },
            )
        }
        item {
            SettingToggle(
                title = "Menu",
                value = if (vm.tabletMenu) "Tablet (always open)" else "TV (opens when selected)",
                hint = "Tablet keeps the side menu open beside every screen, with more room between items for fingers.",
                onClick = { vm.updateTabletMenu(!vm.tabletMenu) },
            )
        }
        item {
            SettingToggle(
                title = "Channel list size",
                value = if (vm.compact) "Compact" else "Comfortable",
                hint = "Compact fits more channels on screen.",
                onClick = { vm.updateCompact(!vm.compact) },
            )
        }

        item { SettingHeader("Playback") }
        item {
            SettingToggle(
                title = "Stream format",
                value = if (vm.streamFormat == "m3u8") "HLS (.m3u8)" else "MPEG-TS (.ts)",
                hint = "For Xtream logins. Switch if channels won't start or keep stuttering.",
                onClick = { vm.updateStreamFormat(if (vm.streamFormat == "m3u8") "ts" else "m3u8") },
            )
        }
        item {
            SettingToggle(
                title = "Up/down in player",
                value = if (vm.invertKeys) "Up = next channel" else "Up = previous channel",
                hint = "Which way the remote's up/down buttons change channels.",
                onClick = { vm.updateInvertKeys(!vm.invertKeys) },
            )
        }
        item(key = "audio_language") {
            SettingToggle(
                title = "Audio language",
                value = AudioLanguage.settingLabel(vm.audioLanguage),
                hint = "Movies and shows with several audio tracks start in this language. Change it while playing with the Audio button.",
                onClick = { audioLangOpen = !audioLangOpen },
                modifier = Modifier.focusRequester(audioLangRow),
            )
        }
        if (audioLangOpen) {
            val options = AudioLanguage.choices + ""
            items(options, key = { "audio_lang_" + it.ifEmpty { "default" } }) { code ->
                TvRow(
                    onClick = {
                        vm.updateAudioLanguage(code)
                        audioLangOpen = false
                        runCatching { audioLangRow.requestFocus() }
                    },
                    modifier = Modifier.padding(start = 28.dp),
                    verticalPadding = 7,
                ) {
                    Text(AudioLanguage.settingLabel(code), fontSize = 15.sp, modifier = Modifier.weight(1f))
                    if (code == vm.audioLanguage) Text("✓", fontSize = 15.sp, color = AppColors.Accent)
                }
            }
        }

        if (vm.vodSource != null) {
            item { SettingHeader("Movies and Shows") }
            item {
                SettingToggle(
                    title = "Play next episode automatically",
                    value = if (vm.autoplayNext) "On" else "Off",
                    hint = "When an episode ends, the next one starts after a short countdown.",
                    onClick = { vm.updateAutoplayNext(!vm.autoplayNext) },
                )
            }
            item {
                SettingToggle(
                    title = "Skip intros automatically",
                    value = if (vm.autoSkipIntros) "On" else "Off",
                    hint = "Jumps past intros and recaps by itself. Needs Intro Skipper times on your Jellyfin server.",
                    onClick = { vm.updateAutoSkipIntros(!vm.autoSkipIntros) },
                )
            }
            item {
                SettingToggle(
                    title = "Skip credits automatically",
                    value = if (vm.autoSkipCredits) "On" else "Off",
                    hint = "At the end credits, goes straight to the next episode (or the end of a movie). Jellyfin only.",
                    onClick = { vm.updateAutoSkipCredits(!vm.autoSkipCredits) },
                )
            }
        }

        if (vm.showDownloadsMenu) downloadSettings(vm)

        item { SettingHeader("History") }
        item(key = "clear_recents") {
            ClearRow(
                title = "Recently watched",
                count = vm.recents.size,
                noun = "channel",
                hint = "The channels row on Home. Press OK twice to clear it.",
                onClear = { vm.clearRecents() },
            )
        }
        if (vm.vodSource != null) {
            item(key = "clear_continue") {
                val count = remember(vm.vodResumes, vm.vodSource?.id) { vm.continueWatchingCount() }
                ClearRow(
                    title = "Continue watching",
                    count = count,
                    noun = "title",
                    hint = "Movies and shows you started, with where you stopped. Press OK twice to clear them.",
                    onClear = { vm.clearContinueWatching() },
                )
            }
        }

        item { SettingHeader("About") }
        item {
            val u = vm.update
            SettingToggle(
                title = "Check for updates",
                value = when {
                    vm.checkingUpdate -> "Checking…"
                    u != null -> "Version ${u.versionName} available"
                    else -> ""
                },
                hint = "You have version ${BuildConfig.VERSION_NAME}. Kroma also checks each time it starts.",
                onClick = { if (u != null) vm.showUpdatePrompt = true else vm.checkForUpdate(manual = true) },
            )
        }
        item {
            val status = vm.updateStatus
            if (status != null && vm.update == null) DimText(status, Modifier.padding(start = 4.dp, top = 6.dp))
        }
    }
}

@Composable
internal fun SettingHeader(text: String) {
    Text(
        text,
        fontSize = 15.sp,
        fontWeight = FontWeight.SemiBold,
        color = AppColors.Accent,
        modifier = Modifier.padding(top = 20.dp, bottom = 6.dp, start = 4.dp),
    )
}

/** A Settings row that clears something: the first OK asks, a second OK within 4 seconds clears. */
@Composable
internal fun ClearRow(title: String, count: Int, noun: String, hint: String, onClear: () -> Unit) {
    var armed by remember { mutableStateOf(false) }
    LaunchedEffect(armed) {
        if (armed) {
            delay(4_000)
            armed = false
        }
    }
    SettingToggle(
        title = title,
        value = when {
            count == 0 -> "Empty"
            armed -> "Press OK again to clear"
            else -> "$count $noun${if (count == 1) "" else "s"} · Clear"
        },
        hint = hint,
        onClick = {
            if (count == 0) return@SettingToggle
            if (armed) {
                onClear()
                armed = false
            } else {
                armed = true
            }
        },
    )
}

@Composable
internal fun SettingToggle(title: String, value: String, hint: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    TvRow(onClick = onClick, modifier = modifier) {
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = 17.sp)
            DimText(hint, size = 13)
        }
        Text(value, fontSize = 15.sp, fontWeight = FontWeight.Medium)
    }
}

@Composable
fun AddPlaylistScreen(vm: AppViewModel) {
    // Editing an existing playlist reuses this screen, filled in with its details.
    val editing = vm.editingPlaylist
    // "m3u", "xtream" or "jellyfin" (Alex's order: M3U link, Xtream, Jellyfin).
    var type by rememberSaveable { mutableStateOf(editing?.kind ?: Playlist.KIND_XTREAM) }
    val m3u = type == Playlist.KIND_M3U
    val jelly = type == Playlist.KIND_JELLYFIN
    var name by rememberSaveable { mutableStateOf(editing?.name ?: "") }
    var server by rememberSaveable { mutableStateOf(if (editing?.isM3u == false) editing.server else "") }
    var user by rememberSaveable { mutableStateOf(editing?.username ?: "") }
    var pass by rememberSaveable { mutableStateOf(editing?.password ?: "") }
    var link by rememberSaveable { mutableStateOf(if (editing?.isM3u == true) editing.server else "") }
    var guide by rememberSaveable { mutableStateOf(editing?.epgUrl ?: "") }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val first = remember { FocusRequester() }
    androidx.activity.compose.BackHandler { vm.closePlaylistEditor() }

    LaunchedEffect(Unit) {
        delay(100)
        runCatching { first.requestFocus() }
    }

    fun submit() {
        if (busy) return
        busy = true
        error = null
        val done: (String?) -> Unit = { err ->
            busy = false
            error = err
        }
        when {
            editing != null && jelly -> vm.updateJellyfin(editing, name, server, user, pass, done)
            editing != null -> vm.updatePlaylist(editing, name, server, user, pass, link, guide, done)
            jelly -> vm.addJellyfin(name, server, user, pass, done)
            m3u -> vm.addM3uPlaylist(name, link, guide, done)
            else -> vm.addPlaylist(name, server, user, pass, done)
        }
    }

    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(Modifier.width(680.dp)) {
            ScreenTitle(
                if (editing != null) "Edit playlist" else "Add a playlist",
                when {
                    editing != null && jelly -> "Leave the password empty to keep the current sign-in."
                    editing != null -> "Change the details, then save. Kroma checks they work first."
                    m3u -> "Paste or type an M3U playlist link from a legal source."
                    jelly -> "Sign in to your Jellyfin server for its movies and shows."
                    else -> "Enter the Xtream login from your provider."
                },
            )
            if (editing == null) {
                // The type can't change while editing; add a new playlist for that.
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    TvButton(
                        (if (m3u) "✓ " else "") + "M3U link",
                        onClick = { type = Playlist.KIND_M3U; error = null },
                        modifier = Modifier.focusRequester(first),
                    )
                    TvButton((if (type == Playlist.KIND_XTREAM) "✓ " else "") + "Xtream login", onClick = { type = Playlist.KIND_XTREAM; error = null })
                    TvButton((if (jelly) "✓ " else "") + "Jellyfin", onClick = { type = Playlist.KIND_JELLYFIN; error = null })
                }
                Spacer(Modifier.height(18.dp))
            }
            TvTextField(name, { name = it }, if (editing != null) "Name" else "Name (optional)",
                if (editing != null) Modifier.fillMaxWidth().focusRequester(first) else Modifier.fillMaxWidth(),
                placeholder = when { m3u -> "Free TV"; jelly -> "The server's own name"; else -> "My provider" })
            Spacer(Modifier.height(14.dp))
            if (m3u) {
                TvTextField(link, { link = it }, "Playlist link", Modifier.fillMaxWidth(),
                    placeholder = "https://example.com/playlist.m3u", keyboardType = KeyboardType.Uri)
                Spacer(Modifier.height(14.dp))
                TvTextField(guide, { guide = it }, "Guide link (optional)", Modifier.fillMaxWidth(),
                    placeholder = "https://example.com/guide.xml", keyboardType = KeyboardType.Uri,
                    imeAction = ImeAction.Done, onDone = { submit() })
                Spacer(Modifier.height(14.dp))
                if (editing == null) Text("Free and legal to try", fontSize = 14.sp, color = AppColors.TextDim)
                Spacer(Modifier.height(6.dp))
                if (editing == null) Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    FREE_SOURCES.forEach { (label, url) ->
                        TvButton(label, onClick = {
                            link = url
                            if (name.isBlank() || FREE_SOURCES.any { it.first == name }) name = label
                        })
                    }
                }
            } else {
                TvTextField(server, { server = it }, if (jelly) "Server address" else "Server URL", Modifier.fillMaxWidth(),
                    placeholder = if (jelly) "192.168.0.20 or jellyfin.example.com" else "http://example.com:8080",
                    keyboardType = KeyboardType.Uri)
                Spacer(Modifier.height(14.dp))
                TvTextField(user, { user = it }, "Username", Modifier.fillMaxWidth())
                Spacer(Modifier.height(14.dp))
                TvTextField(pass, { pass = it }, "Password", Modifier.fillMaxWidth(), password = true,
                    imeAction = ImeAction.Done, onDone = { submit() })
            }
            Spacer(Modifier.height(22.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                TvButton(
                    when {
                        busy -> when { m3u -> "Loading playlist…"; jelly -> "Signing in…"; else -> "Connecting…" }
                        editing != null -> "Save changes"
                        jelly -> "Sign in"
                        else -> "Save and connect"
                    },
                    onClick = { submit() },
                )
                TvButton("Cancel", onClick = { vm.closePlaylistEditor() })
            }
            error?.let {
                Spacer(Modifier.height(14.dp))
                Text(it, color = AppColors.Danger, fontSize = 15.sp)
            }
            Spacer(Modifier.height(22.dp))
            DimText(
                if (m3u) "M3U links come from legal sources like Free-TV, iptv-org, an HDHomeRun or a Plex/Jellyfin server."
                else if (jelly) "Type the address you use in a browser; on your home network Kroma tries port 8096 for you. " +
                    "The password isn't kept: the server gives Kroma a sign-in key instead. Live TV and Sports stay on your IPTV playlist."
                else "Tip: already set up Kroma on your iPhone? Use Import from phone in Settings instead of typing."
            )
        }
    }
}

/** Free, legal playlists for trying Kroma out (same list as the iPhone app). */
private val FREE_SOURCES = listOf(
    "Free-TV" to "https://raw.githubusercontent.com/Free-TV/IPTV/master/playlist.m3u8",
    "iptv-org (US)" to "https://iptv-org.github.io/iptv/countries/us.m3u",
    "iptv-org (all)" to "https://iptv-org.github.io/iptv/index.m3u",
)

@Composable
fun UpdateScreen(vm: AppViewModel) {
    val info = vm.update ?: return
    val installFocus = remember { FocusRequester() }
    androidx.activity.compose.BackHandler { vm.showUpdatePrompt = false }
    LaunchedEffect(Unit) {
        delay(100)
        runCatching { installFocus.requestFocus() }
    }
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(Modifier.width(640.dp)) {
            ScreenTitle(
                "Update available",
                "Kroma ${info.versionName} is ready. You have ${BuildConfig.VERSION_NAME}.",
            )
            if (info.notes.isNotBlank()) {
                Text("What's new", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = AppColors.Accent)
                Spacer(Modifier.height(6.dp))
                Text(info.notes.take(600), fontSize = 15.sp, color = AppColors.TextDim, maxLines = 8)
                Spacer(Modifier.height(22.dp))
            }
            val progress = vm.updateProgress
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                TvButton(
                    if (progress != null) "Downloading… ${(progress * 100).toInt()}%" else "Install now",
                    onClick = { vm.installUpdate() },
                    modifier = Modifier.focusRequester(installFocus),
                )
                TvButton("Later", onClick = { vm.showUpdatePrompt = false })
            }
            val status = vm.updateStatus
            if (status != null && progress == null) {
                Spacer(Modifier.height(16.dp))
                Text(status, fontSize = 15.sp, color = AppColors.Text)
            }
            Spacer(Modifier.height(22.dp))
            DimText("Your playlists, favorites and settings are kept when you update.")
        }
    }
}

/** Row of color swatches. The chosen color tints the menu highlight and other small touches. */
@Composable
private fun AccentPicker(vm: AppViewModel) {
    var focusedName by remember { mutableStateOf<String?>(null) }
    val current = AccentPresets.firstOrNull { it.color == AppColors.Accent }
    Column(Modifier.padding(start = 16.dp, top = 6.dp, bottom = 10.dp)) {
        Row(verticalAlignment = Alignment.Bottom) {
            Text("Accent color", fontSize = 17.sp)
            Spacer(Modifier.width(12.dp))
            Text(focusedName ?: current?.name ?: "", fontSize = 15.sp, color = AppColors.Accent, fontWeight = FontWeight.Medium)
        }
        DimText("Used for the menu highlight and other small touches.", size = 13)
        Spacer(Modifier.height(12.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            AccentPresets.forEach { p ->
                val selected = p.color == AppColors.Accent
                Surface(
                    onClick = { vm.updateAccent(p.color) },
                    modifier = Modifier
                        .size(40.dp)
                        .onFocusChanged { if (it.isFocused) focusedName = p.name else if (focusedName == p.name) focusedName = null },
                    shape = ClickableSurfaceDefaults.shape(CircleShape),
                    colors = ClickableSurfaceDefaults.colors(
                        containerColor = p.color,
                        focusedContainerColor = p.color,
                        pressedContainerColor = p.color,
                    ),
                    border = ClickableSurfaceDefaults.border(
                        focusedBorder = Border(BorderStroke(3.dp, AppColors.Text), shape = CircleShape),
                    ),
                    scale = ClickableSurfaceDefaults.scale(focusedScale = 1.15f),
                ) {
                    if (selected) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Text("✓", fontSize = 18.sp, fontWeight = FontWeight.Bold, color = AppColors.Bg)
                        }
                    }
                }
            }
        }
    }
}
