package io.github.isochromic.tv.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.ClickableSurfaceDefaults
import androidx.tv.material3.Surface
import androidx.tv.material3.Text
import coil.compose.AsyncImage
import coil.request.ImageRequest
import io.github.isochromic.tv.AppViewModel
import io.github.isochromic.tv.data.Category
import io.github.isochromic.tv.data.DownloadCenter
import io.github.isochromic.tv.data.DownloadState
import io.github.isochromic.tv.data.MovieInfo
import io.github.isochromic.tv.data.SeriesInfo
import io.github.isochromic.tv.data.VodItem
import io.github.isochromic.tv.data.VodKind
import io.github.isochromic.tv.data.VodProgress
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

// Movies and Shows. Opening the screen shows what's saved, then loads each category's row as it
// scrolls into view; the full catalog (for search and Recently added) updates in the background,
// with a small status strip next to the title. Selecting the strip opens the details panel.

private val POSTER_W = 150.dp
private val POSTER_H = 225.dp

@Composable
fun VodScreen(vm: AppViewModel, kind: VodKind) {
    val p = vm.vodSource
    if (p == null) {
        Column {
            ScreenTitle(kind.label)
            if (vm.playlists.isEmpty()) CenterMessage("No playlist yet", "Add an Xtream login or a Jellyfin server in Settings to see ${kind.noun} here.")
            else CenterMessage("Xtream logins and Jellyfin only", "${kind.label} come from Xtream logins and Jellyfin servers. M3U playlists only have live channels.")
        }
        return
    }
    // Waits a moment, so passing over the menu item on the way somewhere else starts nothing.
    LaunchedEffect(kind, p.id) {
        delay(500)
        vm.openVod(kind)
    }

    // Countries hidden in Channel groups are hidden here too (unless that's turned off).
    val allCats = vm.vodCategories[kind]
    val cats = vm.visibleVodCategories(kind)
    val error = vm.vodCategoriesError[kind]
    val recent = vm.visibleVodItems(vm.vodRecent[kind].orEmpty())
    val resumes = remember(vm.vodResumes, vm.jfResume, kind) { vm.continueWatching(kind) }
    val serverFavs = if (p.isJellyfin) vm.jfFavorites[kind].orEmpty() else emptyList()
    val listState = vm.vodListStates.getOrPut(kind) { LazyListState() }

    // Jellyfin's grid view (switch beside the title): a fixed title row over a poster grid.
    if (vm.showsGrid(kind)) {
        Box(Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize()) {
                VodTitleRow(vm, kind)
                if (vm.vodPickerOpen == kind) SourcePicker(vm, kind)
                VodGridBody(vm, kind)
            }
            vm.vodGridPanel?.takeIf { it.first == kind }?.let { GridSidePanel(vm, kind, it.second) }
        }
        return
    }

    LazyColumn(
        state = listState,
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(bottom = 48.dp),
    ) {
        item(key = "title") { VodTitleRow(vm, kind) }
        if (vm.vodPickerOpen == kind) item(key = "sources") { SourcePicker(vm, kind) }
        when {
            cats == null && error != null -> item(key = "error") {
                CenterMessage("Couldn't load ${kind.noun}", error) { TvButton("Try again", onClick = { vm.retryVod(kind) }) }
            }
            cats == null -> item(key = "loading") { DimText("Loading ${kind.noun}…") }
            cats.isEmpty() && !allCats.isNullOrEmpty() -> item(key = "hidden") {
                CenterMessage("All hidden", "Every ${kind.noun} category is in a country you've hidden in Settings › Channel groups.")
            }
            cats.isEmpty() -> item(key = "empty") { CenterMessage("No ${kind.noun}", "Your provider doesn't list any ${kind.noun}.") }
            else -> {
                if (resumes.isNotEmpty()) item(key = "continue") {
                    val rowKey = "continue:${kind.key}"
                    PosterRow(vm, "Continue watching", rowKey, resumes, { it.item.key + (it.episode?.id ?: "") }) { r ->
                        val left = ((r.durationMs - r.positionMs) / 60_000).coerceAtLeast(1)
                        val sub = (r.episode?.let { "S${it.season} E${it.number} · " } ?: "") + "$left min left"
                        PosterCard(vm, r.item, rowKey, subtitle = sub, progress = r.fraction)
                    }
                }
                if (serverFavs.isNotEmpty()) item(key = "favs") {
                    val rowKey = "favs:${kind.key}"
                    PosterRow(vm, "Favorites", rowKey, serverFavs, { it.key }) { PosterCard(vm, it, rowKey) }
                }
                if (recent.isNotEmpty()) item(key = "recent") {
                    val rowKey = "recent:${kind.key}"
                    PosterRow(vm, "Recently added", rowKey, recent, { it.key }) { PosterCard(vm, it, rowKey) }
                }
                // Providers sometimes repeat an id; a list can't hold the same key twice.
                items(cats.distinctBy { it.id }, key = { "cat:" + it.id }) { c -> CategoryShelf(vm, kind, c) }
            }
        }
    }
}

@Composable
private fun VodTitleRow(vm: AppViewModel, kind: VodKind) {
    val grid = vm.showsGrid(kind)
    Row(Modifier.fillMaxWidth().padding(bottom = if (grid) 10.dp else 16.dp).height(48.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(kind.label, fontSize = 24.sp, fontFamily = KronaOne, color = AppColors.Text, maxLines = 1)
        // The source pill (UHF-style): only when there's more than one place Movies and Shows can come from.
        if (vm.vodSources().size > 1) {
            Spacer(Modifier.width(20.dp))
            TvButton(
                "${vm.vodSource?.name ?: ""}  ⌄",
                onClick = { vm.vodPickerOpen = if (vm.vodPickerOpen == kind) null else kind },
            )
        }
        // Jellyfin servers: rows or grid.
        if (vm.vodSource?.isJellyfin == true) {
            Spacer(Modifier.width(14.dp))
            VodLayoutSwitch(vm, kind)
        }
        Spacer(Modifier.width(24.dp))
        VodStrip(vm, kind)
        if (grid) {
            Spacer(Modifier.weight(1f))
            gridCountLine(vm, kind)?.let { DimText(it, size = 12) }
        }
    }
}

/** "Movies from": every Xtream login and Jellyfin server; picking one fills Movies and Shows from it. */
@Composable
private fun SourcePicker(vm: AppViewModel, kind: VodKind) {
    val first = remember { FocusRequester() }
    LaunchedEffect(Unit) {
        delay(80)
        runCatching { first.requestFocus() }
    }
    BackHandler { vm.vodPickerOpen = null }
    Column(
        Modifier
            .padding(bottom = 18.dp)
            .width(440.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(AppColors.Panel)
            .padding(8.dp),
    ) {
        DimText("${kind.label} from", Modifier.padding(start = 12.dp, top = 4.dp, bottom = 6.dp), size = 13)
        vm.vodSources().forEachIndexed { i, src ->
            val chosen = src.id == vm.vodSource?.id
            TvRow(
                onClick = {
                    vm.vodPickerOpen = null
                    if (!chosen) vm.setVodSource(src.id)
                },
                selected = chosen,
                modifier = if (i == 0) Modifier.focusRequester(first) else Modifier,
            ) {
                Text(src.name, fontSize = 16.sp, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(if (src.isJellyfin) "Jellyfin" else "Xtream", fontSize = 13.sp, color = AppColors.TextDim)
                if (chosen) {
                    Spacer(Modifier.width(10.dp))
                    Text("✓", fontSize = 16.sp, color = AppColors.Highlight)
                }
            }
        }
    }
}

/** The update's status beside the title. While it runs, OK opens the details panel. */
@Composable
private fun VodStrip(vm: AppViewModel, kind: VodKind) {
    val st = vm.vodStatus[kind] ?: AppViewModel.VodStatus()
    val shape = RoundedCornerShape(percent = 50)
    when {
        st.syncing -> {
            var focused by remember { mutableStateOf(false) }
            Surface(
                onClick = { vm.vodPanel = kind },
                modifier = Modifier.onFocusChanged { focused = it.isFocused },
                shape = ClickableSurfaceDefaults.shape(shape),
                colors = glassColors(AppColors.Card),
                border = glassBorder(shape),
                scale = ClickableSurfaceDefaults.scale(focusedScale = 1.03f),
            ) {
                Row(
                    Modifier.glassSheen(focused, shape).padding(horizontal = 18.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column {
                        Text("Updating ${kind.noun} · ${vm.vodStatusLine(kind)}", fontSize = 14.sp, maxLines = 1)
                        val f = st.progress?.fraction
                        if (f != null) {
                            Spacer(Modifier.height(5.dp))
                            ProgressLine(f, Modifier.width(260.dp))
                        }
                    }
                    if (focused) {
                        Spacer(Modifier.width(14.dp))
                        Text("OK for details", fontSize = 12.sp, color = AppColors.TextDim)
                    }
                }
            }
        }
        st.error != null -> TvButton("Update failed · ${st.error} · OK to try again", onClick = { vm.syncVod(kind) })
        // Jellyfin: the source pill already names the server; no count or status line (Alex).
        vm.vodSource?.isJellyfin == true -> Unit
        else -> DimText(vm.vodStatusLine(kind))
    }
}

@Composable
private fun ProgressLine(fraction: Float, modifier: Modifier = Modifier, height: Dp = 4.dp) {
    Box(modifier.height(height).clip(RoundedCornerShape(height)).background(Color(0x33FFFFFF))) {
        Box(Modifier.fillMaxWidth(fraction.coerceIn(0f, 1f)).fillMaxHeight().background(AppColors.Accent))
    }
}

/** A category's row: loads its titles the first time it scrolls into view. */
@Composable
private fun CategoryShelf(vm: AppViewModel, kind: VodKind, c: Category) {
    val key = vm.vodShelfKey(kind, c.id)
    val items = vm.vodShelves[key]
    LaunchedEffect(key, items == null) { if (items == null) vm.loadVodShelf(kind, c.id) }
    when {
        items == null -> Column(Modifier.padding(bottom = 18.dp)) {
            SectionBlock(c.name) {
                Box(Modifier.height(POSTER_H + 70.dp).padding(start = 12.dp)) { DimText("Loading…") }
            }
        }
        // Empty categories take no room.
        items.isEmpty() -> Spacer(Modifier.height(0.dp))
        else -> PosterRow(vm, c.name, "shelf:$key", items, { it.key }) { PosterCard(vm, it, "shelf:$key") }
    }
}

@Composable
private fun <T> PosterRow(
    vm: AppViewModel,
    title: String,
    rowKey: String,
    items: List<T>,
    key: (T) -> String,
    card: @Composable (T) -> Unit,
) {
    Column(Modifier.padding(bottom = 18.dp)) {
        SectionBlock(title) {
            val state = vm.vodRowStates.getOrPut(rowKey) { LazyListState() }
            val unique = remember(items) { items.distinctBy(key) }
            LazyRow(
                state = state,
                horizontalArrangement = Arrangement.spacedBy(16.dp),
                contentPadding = PaddingValues(vertical = 10.dp, horizontal = 12.dp),
            ) {
                items(unique, key = key) { card(it) }
            }
        }
    }
}

/** Search: matching movies and shows, one row. */
@Composable
fun VodSearchRow(vm: AppViewModel, query: String) {
    var found by remember { mutableStateOf<List<VodItem>>(emptyList()) }
    LaunchedEffect(query, vm.vodSource?.id) {
        delay(300)
        found = if (query.isBlank()) emptyList()
        else vm.visibleVodItems(vm.searchVod(VodKind.MOVIES, query).take(20) + vm.searchVod(VodKind.SERIES, query).take(20))
    }
    if (found.isEmpty()) return
    PosterRow(vm, "Movies and shows", "search", found, { it.key }) { item ->
        val sub = listOfNotNull(if (item.kind == VodKind.SERIES) "Show" else "Movie", item.year?.toString()).joinToString(" · ")
        PosterCard(vm, item, "search", subtitle = sub)
    }
}

/** Poster with the title under it. OK opens the movie's or show's page. */
@Composable
private fun PosterCard(vm: AppViewModel, item: VodItem, rowKey: String, subtitle: String? = null, progress: Float? = null) {
    val focusKey = "$rowKey|${item.key}"
    val fr = remember { FocusRequester() }
    if (vm.vodFocusKey == focusKey) {
        LaunchedEffect(Unit) {
            delay(150)
            runCatching { fr.requestFocus() }
            vm.vodFocusKey = null
        }
    }
    val shape = RoundedCornerShape(10.dp)
    Column(Modifier.width(POSTER_W)) {
        Surface(
            onClick = {
                vm.vodFocusKey = focusKey
                vm.vodDetail = item
            },
            modifier = Modifier.size(POSTER_W, POSTER_H).focusRequester(fr),
            shape = ClickableSurfaceDefaults.shape(shape),
            colors = glassColors(AppColors.Card),
            border = glassBorder(shape),
            scale = ClickableSurfaceDefaults.scale(focusedScale = 1.06f),
        ) {
            Box(Modifier.fillMaxSize()) {
                PosterImage(item.poster, item.name, Modifier.fillMaxSize())
                if (progress != null) {
                    ProgressLine(progress, Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(8.dp))
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        Text(item.name, fontSize = 14.sp, maxLines = 2, overflow = TextOverflow.Ellipsis, color = AppColors.Text)
        val sub = subtitle ?: listOfNotNull(item.year?.toString(), item.rating?.let { "★ %.1f".format(it) }).joinToString(" · ")
        if (sub.isNotEmpty()) Text(sub, fontSize = 12.sp, color = AppColors.TextDim, maxLines = 1)
    }
}

/** Posters are decoded small (the onn has 2GB of memory). */
@Composable
private fun PosterImage(url: String?, name: String, modifier: Modifier) {
    if (url == null) {
        Box(modifier.background(Color(0x22FFFFFF)).padding(12.dp), contentAlignment = Alignment.Center) {
            Text(name, fontSize = 15.sp, maxLines = 4, overflow = TextOverflow.Ellipsis, color = AppColors.TextDim)
        }
        return
    }
    val ctx = LocalContext.current
    val req = remember(url) { ImageRequest.Builder(ctx).data(url).size(300, 450).crossfade(false).build() }
    AsyncImage(model = req, contentDescription = name, contentScale = ContentScale.Crop, modifier = modifier)
}

// ---- Update details panel ----------------------------------------------------------------------

@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun VodSyncPanel(vm: AppViewModel, kind: VodKind) {
    val st = vm.vodStatus[kind] ?: AppViewModel.VodStatus()
    BackHandler { vm.vodPanel = null }
    val first = remember { FocusRequester() }
    LaunchedEffect(Unit) {
        delay(50)
        runCatching { first.requestFocus() }
    }
    // Closes by itself shortly after the update ends.
    LaunchedEffect(st.syncing) {
        if (!st.syncing) {
            delay(1_500)
            vm.vodPanel = null
        }
    }
    val current = when {
        st.syncing -> st.progress?.step?.ordinal ?: 0
        st.error != null -> -1
        else -> VodProgress.Step.DONE.ordinal
    }
    val steps = listOf("Getting categories", "Downloading the ${kind.noun} list", "Reading titles", "Saving for search")
    Box(Modifier.fillMaxSize().background(Color(0xB3000000)), contentAlignment = Alignment.Center) {
        Column(
            Modifier
                .width(600.dp)
                .clip(RoundedCornerShape(22.dp))
                .background(AppColors.Panel)
                .focusProperties { exit = { FocusRequester.Cancel } }
                .focusGroup()
                .padding(32.dp)
        ) {
            Text(
                if (st.syncing) "Updating ${kind.noun}" else if (st.error != null) "Update stopped" else "${kind.label} are up to date",
                fontSize = 22.sp, fontWeight = FontWeight.SemiBold, color = AppColors.Text,
            )
            Spacer(Modifier.height(6.dp))
            Text(
                "Keep browsing and watching while this runs. Live TV always comes first.",
                fontSize = 14.sp, color = AppColors.TextDim,
            )
            Spacer(Modifier.height(22.dp))
            steps.forEachIndexed { i, label ->
                val done = current > i
                val now = current == i
                Row(Modifier.padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        when { done -> "✓"; now -> "●"; else -> "○" },
                        fontSize = 16.sp,
                        color = when { done -> AppColors.Highlight; now -> AppColors.Accent; else -> AppColors.TextDim },
                        modifier = Modifier.width(30.dp),
                    )
                    Column {
                        Text(label, fontSize = 16.sp, color = if (done || now) AppColors.Text else AppColors.TextDim)
                        if (now) Text(vm.vodStatusLine(kind), fontSize = 13.sp, color = AppColors.TextDim)
                    }
                }
            }
            st.error?.let {
                Spacer(Modifier.height(8.dp))
                Text(it, fontSize = 14.sp, color = AppColors.Danger)
            }
            st.progress?.fraction?.let { f ->
                Spacer(Modifier.height(14.dp))
                ProgressLine(f, Modifier.fillMaxWidth(), 6.dp)
            }
            Spacer(Modifier.height(26.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                TvButton("Keep browsing", onClick = { vm.vodPanel = null }, modifier = Modifier.focusRequester(first))
                if (st.syncing) TvButton("Cancel update", onClick = { vm.cancelVod(kind); vm.vodPanel = null }, danger = true)
            }
        }
    }
}

// ---- A movie's or show's page ------------------------------------------------------------------

@Composable
fun VodDetailScreen(vm: AppViewModel) {
    val item = vm.vodDetail ?: return
    BackHandler { vm.vodDetail = null }
    var backdrop by remember(item.key) { mutableStateOf<String?>(null) }
    val endPad = if (vm.miniPlayerShowing) (MINI_PLAYER_WIDTH + MINI_PLAYER_MARGIN + 20).dp else 56.dp
    Box(Modifier.fillMaxSize()) {
        backdrop?.let { url ->
            val ctx = LocalContext.current
            val req = remember(url) { ImageRequest.Builder(ctx).data(url).size(1280, 720).build() }
            AsyncImage(
                model = req,
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize().graphicsLayer { alpha = 0.3f },
            )
            Box(
                Modifier.fillMaxSize().background(
                    Brush.horizontalGradient(listOf(AppColors.Bg, AppColors.Bg.copy(alpha = 0.6f), Color.Transparent))
                )
            )
        }
        Row(Modifier.fillMaxSize().padding(start = 56.dp, top = 48.dp, end = endPad, bottom = 24.dp)) {
            Box(Modifier.size(220.dp, 330.dp).clip(RoundedCornerShape(14.dp))) {
                PosterImage(item.poster, item.name, Modifier.fillMaxSize())
            }
            Spacer(Modifier.width(40.dp))
            Column(Modifier.weight(1f).fillMaxHeight()) {
                Text(
                    item.name, fontSize = 30.sp, fontWeight = FontWeight.SemiBold, color = AppColors.Text,
                    maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.height(8.dp))
                when (item.kind) {
                    VodKind.MOVIES -> MovieBody(vm, item) { backdrop = it }
                    VodKind.SERIES -> ShowBody(vm, item) { backdrop = it }
                }
            }
        }
        // While the player is full screen, it shows the picker itself.
        if (vm.currentChannel == null || vm.playerMini) vm.downloadTarget?.let { (dItem, dEp) -> DownloadPanel(vm, dItem, dEp) }
    }
}

private fun metaLine(vararg parts: String?) = parts.filterNotNull().filter { it.isNotBlank() }.joinToString("  ·  ")

private fun minutes(sec: Int?): String? = sec?.takeIf { it > 0 }?.let { s ->
    val m = s / 60
    if (m >= 60) "${m / 60} h ${m % 60} min" else "$m min"
}

fun clockTime(ms: Long): String {
    val s = (ms / 1000).coerceAtLeast(0)
    return if (s >= 3600) "%d:%02d:%02d".format(s / 3600, (s / 60) % 60, s % 60) else "%d:%02d".format(s / 60, s % 60)
}

@Composable
private fun MovieBody(vm: AppViewModel, item: VodItem, onBackdrop: (String) -> Unit) {
    var info by remember(item.key) { mutableStateOf<MovieInfo?>(null) }
    var error by remember(item.key) { mutableStateOf<String?>(null) }
    LaunchedEffect(item.key) {
        try {
            info = vm.movieInfo(item)
            info?.backdrop?.let(onBackdrop)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = vm.vodErrorText(e)
        }
    }
    val i = info
    Text(
        metaLine(item.year?.toString(), i?.genre, minutes(i?.durationSec), (i?.rating ?: item.rating)?.let { "★ %.1f".format(it) }),
        fontSize = 15.sp, color = AppColors.TextDim,
    )
    Spacer(Modifier.height(22.dp))
    // The extension the details give wins over the list's (some lists leave it out).
    val ch = remember(item.key, i?.ext) { vm.vodChannel(if (i?.ext != null) item.copy(ext = i.ext) else item, null) }
    val resume = ch?.let { vm.vodResumes[it.streamId] }
    val canResume = ch != null && vm.vodStartMs(ch) > 0
    val first = remember { FocusRequester() }
    LaunchedEffect(item.key) {
        delay(100)
        runCatching { first.requestFocus() }
    }
    Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        TvButton(
            if (canResume && resume != null) "Resume from ${clockTime(resume.positionMs)}" else "Play",
            onClick = { ch?.let { vm.playVod(listOf(it), 0) } },
            modifier = Modifier.focusRequester(first),
        )
        if (canResume) TvButton("Start over", onClick = { ch?.let { vm.playVod(listOf(it), 0, fromStart = true) } })
    }
    if (vm.vodSource?.isJellyfin == true) {
        Spacer(Modifier.height(14.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            DownloadButton(vm, item, null)
            val fav = vm.isJellyfinFavorite(item.itemId)
            TvButton(if (fav) "♥  Favorite" else "♡  Favorite", onClick = { vm.setJellyfinFavorite(item, !fav) })
            val watched = vm.isJellyfinPlayed(item.itemId)
            TvButton(if (watched) "✓  Watched" else "Mark watched", onClick = { vm.setJellyfinPlayed(item.itemId, !watched) })
        }
    }
    if (canResume && resume != null) {
        Spacer(Modifier.height(12.dp))
        ProgressLine(resume.fraction, Modifier.width(320.dp))
    }
    Spacer(Modifier.height(24.dp))
    when {
        i != null -> {
            i.plot?.let { Text(it, fontSize = 16.sp, color = AppColors.Text, maxLines = 7, overflow = TextOverflow.Ellipsis) }
            Spacer(Modifier.height(14.dp))
            i.director?.let { Text("Director: $it", fontSize = 14.sp, color = AppColors.TextDim, maxLines = 1) }
            i.cast?.let { Text("Cast: $it", fontSize = 14.sp, color = AppColors.TextDim, maxLines = 2, overflow = TextOverflow.Ellipsis) }
        }
        error != null -> DimText("Couldn't load the details: $error")
        else -> DimText("Loading details…")
    }
}

@Composable
private fun ColumnScope.ShowBody(vm: AppViewModel, item: VodItem, onBackdrop: (String) -> Unit) {
    var info by remember(item.key) { mutableStateOf<SeriesInfo?>(null) }
    var error by remember(item.key) { mutableStateOf<String?>(null) }
    var season by remember(item.key) { mutableStateOf<Int?>(null) }
    val firstFocus = remember { FocusRequester() }
    LaunchedEffect(item.key) {
        try {
            val loaded = vm.seriesInfo(item)
            season = vm.lastEpisode(item)?.episode?.season?.takeIf { it in loaded.seasons } ?: loaded.seasons.firstOrNull()
            info = loaded
            loaded.backdrop?.let(onBackdrop)
            delay(100)
            runCatching { firstFocus.requestFocus() }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = vm.vodErrorText(e)
        }
    }
    val i = info
    Text(
        metaLine(
            item.year?.toString(), i?.genre,
            i?.seasons?.size?.let { if (it == 1) "1 season" else "$it seasons" },
            (i?.rating ?: item.rating)?.let { "★ %.1f".format(it) },
        ),
        fontSize = 15.sp, color = AppColors.TextDim,
    )
    i?.plot?.let {
        Spacer(Modifier.height(12.dp))
        Text(it, fontSize = 15.sp, color = AppColors.Text, maxLines = 3, overflow = TextOverflow.Ellipsis)
    }
    Spacer(Modifier.height(18.dp))
    if (i == null) {
        DimText(error?.let { "Couldn't load the episodes: $it" } ?: "Loading episodes…")
        return
    }
    if (i.seasons.isEmpty()) {
        DimText("No episodes yet.")
        return
    }
    val last = vm.lastEpisode(item)
    val resumeEp = last?.episode
    val watchAgain = last?.finished == true
    Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
        if (resumeEp != null) {
            TvButton(
                "${if (watchAgain) "Watch again" else "Resume"} S${resumeEp.season} E${resumeEp.number}",
                onClick = {
                    val eps = i.episodes[resumeEp.season].orEmpty().distinctBy { it.id }
                    val queue = eps.mapNotNull { vm.vodChannel(item, it) }
                    val idx = eps.indexOfFirst { it.id == resumeEp.id }
                    if (idx >= 0) vm.playVod(queue, idx)
                },
                modifier = Modifier.focusRequester(firstFocus),
            )
        }
        // Shuffle (Alex): every episode of every season, in random order, from the start of each.
        TvButton(
            "⤨  Shuffle",
            onClick = {
                val all = i.seasons.flatMap { s -> i.episodes[s].orEmpty() }.distinctBy { it.id }.shuffled()
                val queue = all.mapNotNull { vm.vodChannel(item, it) }
                if (queue.isNotEmpty()) vm.playVod(queue, 0, fromStart = true)
            },
            modifier = if (resumeEp == null) Modifier.focusRequester(firstFocus) else Modifier,
        )
        if (vm.vodSource?.isJellyfin == true) {
            val fav = vm.isJellyfinFavorite(item.itemId)
            TvButton(if (fav) "♥" else "♡", onClick = { vm.setJellyfinFavorite(item, !fav) })
        }
        LazyRow(horizontalArrangement = Arrangement.spacedBy(10.dp), contentPadding = PaddingValues(6.dp)) {
            itemsIndexed(i.seasons) { idx, s ->
                SeasonChip("Season $s", selected = s == season, onClick = { season = s })
            }
        }
    }
    Spacer(Modifier.height(14.dp))
    val eps = remember(i, season) { i.episodes[season].orEmpty().distinctBy { it.id } }
    val queue = remember(eps) { eps.mapNotNull { vm.vodChannel(item, it) } }
    val jelly = vm.vodSource?.isJellyfin == true
    var menuFor by remember(item.key) { mutableStateOf<String?>(null) }
    LazyColumn(Modifier.fillMaxWidth().weight(1f), contentPadding = PaddingValues(vertical = 4.dp)) {
        itemsIndexed(eps, key = { _, e -> e.id }) { idx, e ->
            val r = vm.vodResumes["vod.e.${e.id}"]
            val dl = if (jelly) DownloadCenter.records.firstOrNull { it.playlistId == vm.vodSource?.id && it.itemId == e.id } else null
            val watched = jelly && vm.isJellyfinPlayed(e.id)
            Column {
            TvRow(
                onClick = { menuFor = null; vm.playVod(queue, idx) },
                // Hold OK: Download / Mark watched (Jellyfin).
                onLongClick = if (jelly) ({ menuFor = if (menuFor == e.id) null else e.id }) else null,
            ) {
                EpisodeThumb(e.image ?: i.backdrop, e.number)
                Spacer(Modifier.width(16.dp))
                Column(Modifier.weight(1f)) {
                    Text("${e.number}. ${e.title}", fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    e.plot?.let { Text(it, fontSize = 13.sp, color = AppColors.TextDim, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                    if (r != null) {
                        Spacer(Modifier.height(5.dp))
                        ProgressLine(r.fraction, Modifier.width(220.dp), 3.dp)
                    }
                }
                when {
                    dl != null -> Text(
                        if (dl.state == DownloadState.DONE) "↓ Downloaded · ${dl.quality.shortTitle}" else "↓ ${downloadStatus(dl)}",
                        fontSize = 13.sp, color = AppColors.Accent, maxLines = 1,
                    )
                    watched -> Text("✓ Watched", fontSize = 13.sp, color = AppColors.Highlight)
                    else -> minutes(e.durationSec)?.let { Text(it, fontSize = 14.sp, color = AppColors.TextDim) }
                }
            }
            if (menuFor == e.id) {
                Row(Modifier.padding(start = 160.dp, top = 4.dp, bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    if (dl == null) TvButton("↓  Download", onClick = { menuFor = null; vm.downloadTarget = item to e })
                    else if (dl.state == DownloadState.DONE) TvButton("Delete download", onClick = { menuFor = null; DownloadCenter.remove(dl.id) }, danger = true)
                    TvButton(if (watched) "Mark unwatched" else "Mark watched", onClick = { menuFor = null; vm.setJellyfinPlayed(e.id, !watched) })
                }
            }
            }
        }
    }
    if (jelly) DimText("Hold OK on an episode to download it or mark it watched.", Modifier.padding(top = 6.dp), size = 13)
}

/** A 16:9 still for an episode row (the episode's own image, else the show's backdrop, else its number). */
@Composable
private fun EpisodeThumb(url: String?, number: Int) {
    Box(
        Modifier.size(width = 128.dp, height = 72.dp).clip(RoundedCornerShape(8.dp)).background(AppColors.Card),
        contentAlignment = Alignment.Center,
    ) {
        Text("E$number", fontSize = 15.sp, color = AppColors.TextDim)
        if (url != null) {
            val ctx = LocalContext.current
            val req = remember(url) { ImageRequest.Builder(ctx).data(url).size(256, 144).crossfade(true).build() }
            AsyncImage(model = req, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        }
    }
}

@Composable
private fun SeasonChip(text: String, selected: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(percent = 50)
    var focused by remember { mutableStateOf(false) }
    Surface(
        onClick = onClick,
        modifier = modifier.onFocusChanged { focused = it.isFocused },
        shape = ClickableSurfaceDefaults.shape(shape),
        colors = glassColors(if (selected) AppColors.Accent.copy(alpha = 0.28f) else AppColors.Card),
        border = glassBorder(shape),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.05f),
    ) {
        Text(
            text,
            modifier = Modifier.glassSheen(focused, shape).padding(horizontal = 18.dp, vertical = 8.dp),
            fontSize = 15.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
        )
    }
}
