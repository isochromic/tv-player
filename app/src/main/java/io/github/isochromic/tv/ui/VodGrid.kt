package io.github.isochromic.tv.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.ClickableSurfaceDefaults
import androidx.tv.material3.Icon
import androidx.tv.material3.Surface
import androidx.tv.material3.Text
import io.github.isochromic.tv.AppViewModel
import io.github.isochromic.tv.AppViewModel.GridPanel
import io.github.isochromic.tv.AppViewModel.PosterSize
import io.github.isochromic.tv.AppViewModel.VodLayout
import io.github.isochromic.tv.data.JellyfinEntry
import io.github.isochromic.tv.data.JellyfinLibraryQuery
import io.github.isochromic.tv.data.JellyfinPosterMark
import io.github.isochromic.tv.data.JellyfinSort
import io.github.isochromic.tv.data.VodKind
import kotlinx.coroutines.delay

// The grid view of Movies and Shows on a Jellyfin server (the iPhone app's, made for the remote):
// six posters across (or 8 / 4, the Size chip), Genres / Years / Sort by chips, and a side panel to pick from.

/** Rows | Grid switch beside the Movies/Shows title (Jellyfin servers). */
@Composable
fun VodLayoutSwitch(vm: AppViewModel, kind: VodKind) {
    val current = vm.vodLayout(kind)
    Row(
        Modifier.clip(CircleShape).background(AppColors.Card).border(1.dp, Color(0xFF2A2A36), CircleShape).padding(3.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        // The screen below is rebuilt on a switch, so the pressed button takes focus again afterwards.
        val rowsKey = "layout:${kind.key}:rows"
        val gridKey = "layout:${kind.key}:grid"
        LayoutButton(vm, rowsKey, OrkaIcons.Rows, "Rows", current == VodLayout.ROWS) {
            vm.vodFocusKey = rowsKey
            vm.setVodLayout(kind, VodLayout.ROWS)
        }
        LayoutButton(vm, gridKey, OrkaIcons.Grid, "Grid", current == VodLayout.GRID) {
            vm.vodFocusKey = gridKey
            vm.setVodLayout(kind, VodLayout.GRID)
        }
    }
}

@Composable
private fun LayoutButton(
    vm: AppViewModel, focusKey: String, icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, on: Boolean, onClick: () -> Unit,
) {
    val shape = CircleShape
    val fr = remember { FocusRequester() }
    if (vm.vodFocusKey == focusKey) {
        LaunchedEffect(Unit) {
            delay(60)
            runCatching { fr.requestFocus() }
            vm.vodFocusKey = null
        }
    }
    Surface(
        onClick = onClick,
        modifier = Modifier.size(44.dp, 30.dp).focusRequester(fr),
        shape = ClickableSurfaceDefaults.shape(shape),
        colors = ClickableSurfaceDefaults.colors(
            containerColor = if (on) AppColors.Accent else Color.Transparent,
            contentColor = if (on) AppColors.OnFocused else AppColors.TextDim,
            focusedContainerColor = if (on) AppColors.Accent else AppColors.Accent.copy(alpha = 0.2f),
            focusedContentColor = if (on) AppColors.OnFocused else AppColors.Text,
        ),
        border = glassBorder(shape, if (on) AppColors.Text else AppColors.Accent),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.06f),
    ) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Icon(icon, contentDescription = label, modifier = Modifier.size(16.dp))
        }
    }
}

/** "1,248 movies · Recently added ↓", at the end of the title row. */
fun gridCountLine(vm: AppViewModel, kind: VodKind): String? {
    val g = vm.vodGrids[kind] ?: return null
    val total = g.total ?: return null
    val q = vm.gridQuery(kind)
    val noun = if (kind == VodKind.SERIES) (if (total == 1) "show" else "shows") else (if (total == 1) "movie" else "movies")
    val arrow = if (q.sort == JellyfinSort.RANDOM) "" else if (q.descending) " ↓" else " ↑"
    return "%,d %s · %s%s".format(total, noun, q.sort.title, arrow)
}

@Composable
fun VodGridBody(vm: AppViewModel, kind: VodKind) {
    LaunchedEffect(kind, vm.vodSource?.id) {
        delay(500)
        vm.openGrid(kind)
    }
    val q = vm.gridQuery(kind)
    val options = vm.filterOptions(kind)
    val g = vm.vodGrids[kind]?.takeIf { it.playlistId == vm.vodSource?.id }
    // Closing the side panel puts focus back on the chip that opened it.
    val chipFocus = remember { GridPanel.entries.associateWith { FocusRequester() } }
    var lastPanel by remember { mutableStateOf<GridPanel?>(null) }
    val panel = vm.vodGridPanel?.takeIf { it.first == kind }?.second
    LaunchedEffect(panel) {
        if (panel != null) lastPanel = panel
        else lastPanel?.let { p ->
            delay(60)
            runCatching { chipFocus.getValue(p).requestFocus() }
            lastPanel = null
        }
    }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.padding(bottom = 10.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            if (!q.isDefault) {
                GridChip("✕", on = false, withArrow = false) { vm.setGridQuery(kind, JellyfinLibraryQuery()) }
            }
            GridChip(chipLabel("Genres", q.genres), on = q.genres.isNotEmpty(), focus = chipFocus.getValue(GridPanel.GENRES)) { vm.vodGridPanel = kind to GridPanel.GENRES }
            GridChip(chipLabel("Years", q.years.map { it.toString() }), on = q.years.isNotEmpty(), focus = chipFocus.getValue(GridPanel.YEARS)) { vm.vodGridPanel = kind to GridPanel.YEARS }
            GridChip("Sort by", on = q.sortChanged || q.unwatched || q.favorites || q.downloaded, focus = chipFocus.getValue(GridPanel.SORT)) { vm.vodGridPanel = kind to GridPanel.SORT }
            // Not a filter, so ✕ leaves it alone.
            GridChip("Size", on = false, focus = chipFocus.getValue(GridPanel.SIZE)) { vm.vodGridPanel = kind to GridPanel.SIZE }
            // No Tags chip (Alex, Dec 2026: it added nothing).
        }
        when {
            g == null || (g.entries.isEmpty() && g.loading) -> DimText("Loading ${kind.noun}…", Modifier.padding(top = 16.dp))
            g.entries.isEmpty() && g.error != null -> CenterMessage("Couldn't load ${kind.noun}", g.error) {
                TvButton("Try again", onClick = { vm.setGridQuery(kind, q) })
            }
            g.entries.isEmpty() -> CenterMessage("Nothing matches", "No ${kind.noun} on this server match these filters.") {
                TvButton("Clear filters", onClick = { vm.setGridQuery(kind, JellyfinLibraryQuery()) })
            }
            else -> PosterGrid(vm, kind, g.entries)
        }
    }
}

private fun chipLabel(title: String, picked: List<String>): String = when (picked.size) {
    0 -> title
    1 -> picked[0]
    else -> "$title · ${picked.size}"
}

@Composable
private fun GridChip(text: String, on: Boolean, withArrow: Boolean = true, focus: FocusRequester? = null, onClick: () -> Unit) {
    val shape = RoundedCornerShape(percent = 50)
    var focused by remember { mutableStateOf(false) }
    Surface(
        onClick = onClick,
        modifier = (if (focus != null) Modifier.focusRequester(focus) else Modifier).onFocusChanged { focused = it.isFocused },
        shape = ClickableSurfaceDefaults.shape(shape),
        colors = glassColors(if (on) AppColors.Accent.copy(alpha = 0.12f) else AppColors.Card),
        border = glassBorder(shape),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.04f),
    ) {
        Row(
            Modifier.glassSheen(focused, shape).padding(horizontal = 16.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(text, fontSize = 13.sp, maxLines = 1, color = if (on && !focused) AppColors.Accent else AppColors.Text)
            if (withArrow) {
                Spacer(Modifier.width(6.dp))
                Text("⌄", fontSize = 12.sp, color = AppColors.TextDim)
            }
        }
    }
}

@Composable
private fun PosterGrid(vm: AppViewModel, kind: VodKind, entries: List<JellyfinEntry>) {
    val state = vm.vodGridStates.getOrPut(kind) { LazyGridState() }
    // The next page loads as the last rows come into view.
    LaunchedEffect(state, entries.size) {
        snapshotFlow { state.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0 }
            .collect { last -> if (last >= entries.size - 18) vm.loadMoreGrid(kind) }
    }
    val size = vm.posterSize
    val unique = remember(entries) { entries.distinctBy { it.item.key } }
    LazyVerticalGrid(
        columns = GridCells.Fixed(size.columns),
        state = state,
        modifier = Modifier.fillMaxSize(),
        horizontalArrangement = Arrangement.spacedBy(16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
        contentPadding = PaddingValues(start = 4.dp, end = 4.dp, top = 8.dp, bottom = 48.dp),
    ) {
        items(unique, key = { it.item.key }) { GridPoster(vm, kind, it, size) }
    }
}

/** Poster with the title and year over the bottom of the art, a corner mark and a progress bar. */
@Composable
private fun GridPoster(vm: AppViewModel, kind: VodKind, e: JellyfinEntry, size: PosterSize) {
    val item = e.item
    val focusKey = "grid:${kind.key}|${item.key}"
    val fr = remember { FocusRequester() }
    if (vm.vodFocusKey == focusKey) {
        LaunchedEffect(Unit) {
            delay(150)
            runCatching { fr.requestFocus() }
            vm.vodFocusKey = null
        }
    }
    // Watched marks change from the title's page too.
    val ud = vm.jfUserData[item.itemId]
    val entry = if (ud != null && e.userData != null) e.copy(userData = e.userData.copy(played = ud.played, favorite = ud.favorite)) else e
    val mark = JellyfinPosterMark.of(entry)
    val progress = JellyfinPosterMark.progress(entry)
    val shape = RoundedCornerShape(10.dp)
    Surface(
        onClick = {
            vm.vodFocusKey = focusKey
            vm.vodDetail = item
        },
        modifier = Modifier.fillMaxWidth().aspectRatio(2f / 3f).focusRequester(fr),
        shape = ClickableSurfaceDefaults.shape(shape),
        colors = glassColors(AppColors.Card),
        border = glassBorder(shape),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.06f),
    ) {
        Box(Modifier.fillMaxSize()) {
            GridPosterImage(item.poster, item.name, size == PosterSize.LARGE, Modifier.fillMaxSize())
            Box(
                Modifier.align(Alignment.BottomCenter).fillMaxWidth().fillMaxHeight(0.42f)
                    .background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.85f))))
            )
            Column(Modifier.align(Alignment.BottomStart).padding(start = 9.dp, end = 9.dp, bottom = if (progress != null) 16.dp else 9.dp)) {
                Text(item.name, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = Color.White, maxLines = 2, overflow = TextOverflow.Ellipsis, lineHeight = 14.sp)
                item.year?.let { Text(it.toString(), fontSize = 11.sp, color = Color(0xFFC8CCD6), maxLines = 1) }
            }
            if (progress != null) {
                Box(
                    Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(horizontal = 9.dp, vertical = 8.dp)
                        .height(3.dp).clip(RoundedCornerShape(2.dp)).background(Color(0x40FFFFFF))
                ) {
                    Box(Modifier.fillMaxWidth(progress).fillMaxHeight().background(AppColors.Highlight))
                }
            }
            PosterMark(mark, Modifier.align(Alignment.TopEnd).padding(8.dp))
        }
    }
}

@Composable
private fun PosterMark(mark: JellyfinPosterMark, modifier: Modifier) {
    when (mark) {
        JellyfinPosterMark.Unwatched -> Box(modifier.size(10.dp).clip(CircleShape).background(AppColors.Accent))
        is JellyfinPosterMark.EpisodesLeft -> Box(
            modifier.clip(RoundedCornerShape(percent = 50)).background(AppColors.Accent).padding(horizontal = 7.dp, vertical = 1.dp),
        ) { Text(mark.count.toString(), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = AppColors.OnFocused) }
        JellyfinPosterMark.AllWatched -> Box(
            modifier.size(20.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.6f)),
            contentAlignment = Alignment.Center,
        ) { Text("✓", fontSize = 12.sp, color = AppColors.Accent) }
        JellyfinPosterMark.None -> Unit
    }
}

@Composable
private fun GridPosterImage(url: String?, name: String, large: Boolean, modifier: Modifier) {
    if (url == null) {
        Box(modifier.background(Color(0x22FFFFFF)))
        return
    }
    val ctx = androidx.compose.ui.platform.LocalContext.current
    // Lists ask the server for 400 pixels across; smaller tiles keep less in memory (2GB onn).
    val req = remember(url, large) { coil.request.ImageRequest.Builder(ctx).data(url).size(if (large) 400 else 240, if (large) 600 else 360).crossfade(false).build() }
    coil.compose.AsyncImage(model = req, contentDescription = name, contentScale = androidx.compose.ui.layout.ContentScale.Crop, modifier = modifier)
}

// ---- Side panel: Genres, Years, Tags, Sort by, Size ----------------------------------------------------

/** Dims the grid and shows the picker on the right. OK picks (applies at once), Back closes. */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun GridSidePanel(vm: AppViewModel, kind: VodKind, panel: GridPanel) {
    val first = remember { FocusRequester() }
    LaunchedEffect(panel) {
        delay(80)
        runCatching { first.requestFocus() }
    }
    // The size list opens on the size in use.
    val startSize = remember { vm.posterSize }
    BackHandler { vm.vodGridPanel = null }
    val q = vm.gridQuery(kind)
    val options = vm.filterOptions(kind)
    val set: (JellyfinLibraryQuery) -> Unit = { vm.setGridQuery(kind, it) }
    Box(Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.55f)))
        Column(
            Modifier
                .align(Alignment.CenterEnd)
                .width(340.dp)
                .fillMaxHeight()
                .clip(RoundedCornerShape(16.dp))
                .background(AppColors.Panel)
                .focusProperties { exit = { FocusRequester.Cancel } }
                .focusGroup()
                .padding(horizontal = 16.dp, vertical = 18.dp),
        ) {
            val title = when (panel) {
                GridPanel.GENRES -> "Genres"
                GridPanel.YEARS -> "Years"
                GridPanel.TAGS -> "Tags"
                GridPanel.SORT -> "Sort by"
                GridPanel.SIZE -> "Poster size"
            }
            Text(title, fontSize = 18.sp, fontFamily = KronaOne, color = AppColors.Text, modifier = Modifier.padding(start = 8.dp, bottom = 10.dp))
            LazyColumn(Modifier.weight(1f)) {
                when (panel) {
                    GridPanel.SORT -> {
                        item { PanelHeader("Sort by") }
                        items(JellyfinSort.entries.toList()) { s ->
                            PanelRow(
                                s.title,
                                if (q.sort == s) PanelEnd.CHECK else PanelEnd.NONE,
                                modifier = if (s == JellyfinSort.entries.first()) Modifier.focusRequester(first) else Modifier,
                            ) { if (q.sort != s) set(q.copy(sort = s, descending = s.startsDescending)) }
                        }
                        if (q.sort != JellyfinSort.RANDOM) {
                            item { PanelHeader("Order") }
                            item { PanelRow(q.sort.orderTitles.second, if (q.descending) PanelEnd.CHECK else PanelEnd.NONE) { set(q.copy(descending = true)) } }
                            item { PanelRow(q.sort.orderTitles.first, if (!q.descending) PanelEnd.CHECK else PanelEnd.NONE) { set(q.copy(descending = false)) } }
                        }
                        item { PanelHeader("Show only") }
                        item {
                            PanelRow(if (kind == VodKind.SERIES) "Not finished" else "Unwatched", if (q.unwatched) PanelEnd.ON else PanelEnd.OFF) {
                                set(q.copy(unwatched = !q.unwatched))
                            }
                        }
                        item { PanelRow("Favorites", if (q.favorites) PanelEnd.ON else PanelEnd.OFF) { set(q.copy(favorites = !q.favorites)) } }
                        item { PanelRow("Downloaded", if (q.downloaded) PanelEnd.ON else PanelEnd.OFF) { set(q.copy(downloaded = !q.downloaded)) } }
                    }
                    GridPanel.SIZE -> items(PosterSize.entries.toList()) { s ->
                        PanelRow(
                            "${s.label} · ${s.columns} across",
                            if (s == vm.posterSize) PanelEnd.CHECK else PanelEnd.NONE,
                            modifier = if (s == startSize) Modifier.focusRequester(first) else Modifier,
                        ) { vm.posterSize = s }
                    }
                    else -> {
                        val choices: List<String> = when (panel) {
                            GridPanel.GENRES -> options?.genres.orEmpty()
                            GridPanel.YEARS -> options?.years.orEmpty().map { it.toString() }
                            else -> options?.tags.orEmpty()
                        }
                        val picked: List<String> = when (panel) {
                            GridPanel.GENRES -> q.genres
                            GridPanel.YEARS -> q.years.map { it.toString() }
                            else -> q.tags
                        }
                        // Picks the server no longer lists stay visible, so they can be taken off.
                        val all = (picked.filterNot { it in choices } + choices)
                        fun toggled(v: String) = if (v in picked) picked - v else picked + v
                        fun apply(list: List<String>) = set(when (panel) {
                            GridPanel.GENRES -> q.copy(genres = list)
                            GridPanel.YEARS -> q.copy(years = list.mapNotNull { it.toIntOrNull() })
                            else -> q.copy(tags = list)
                        })
                        if (all.isEmpty()) item {
                            Text(
                                if (options == null) "Loading…" else "This server has no ${title.lowercase()} for ${kind.noun}.",
                                fontSize = 13.sp, color = AppColors.TextDim, modifier = Modifier.padding(8.dp),
                            )
                        }
                        items(all, key = { it }) { v ->
                            PanelRow(
                                v,
                                if (v in picked) PanelEnd.BOX_ON else PanelEnd.BOX_OFF,
                                modifier = if (v == all.first()) Modifier.focusRequester(first) else Modifier,
                            ) { apply(toggled(v)) }
                        }
                        if (picked.isNotEmpty()) item { PanelRow("Clear all", PanelEnd.NONE) { apply(emptyList()) } }
                    }
                }
            }
            Text(
                if (panel == GridPanel.SORT || panel == GridPanel.SIZE) "OK picks · Back closes"
                else "Pick any: ${if (kind == VodKind.SERIES) "a show" else "a movie"} with any picked one shows · Back closes",
                fontSize = 11.sp, color = AppColors.TextDim, modifier = Modifier.padding(start = 8.dp, top = 8.dp),
            )
        }
    }
}

private enum class PanelEnd { NONE, CHECK, ON, OFF, BOX_ON, BOX_OFF }

@Composable
private fun PanelHeader(text: String) {
    Text(
        text.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 1.sp, color = AppColors.Accent,
        modifier = Modifier.padding(start = 12.dp, top = 10.dp, bottom = 4.dp),
    )
}

@Composable
private fun PanelRow(label: String, end: PanelEnd, modifier: Modifier = Modifier, onClick: () -> Unit) {
    TvRow(onClick = onClick, modifier = modifier, verticalPadding = 7) {
        Text(label, fontSize = 14.sp, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        when (end) {
            PanelEnd.CHECK -> Text("✓", fontSize = 15.sp, color = AppColors.Accent)
            PanelEnd.ON, PanelEnd.OFF -> {
                val on = end == PanelEnd.ON
                Box(
                    Modifier.size(34.dp, 20.dp).clip(RoundedCornerShape(percent = 50))
                        .background(if (on) AppColors.Accent else Color(0xFF3A3A46)).padding(2.dp),
                    contentAlignment = if (on) Alignment.CenterEnd else Alignment.CenterStart,
                ) { Box(Modifier.size(16.dp).clip(CircleShape).background(Color(0xFFF2F2F5))) }
            }
            PanelEnd.BOX_ON, PanelEnd.BOX_OFF -> {
                val on = end == PanelEnd.BOX_ON
                Box(
                    Modifier.size(18.dp).clip(RoundedCornerShape(5.dp))
                        .background(if (on) AppColors.Accent else Color.Transparent)
                        .border(2.dp, if (on) AppColors.Accent else Color(0xFF5A5A68), RoundedCornerShape(5.dp)),
                    contentAlignment = Alignment.Center,
                ) { if (on) Text("✓", fontSize = 12.sp, fontWeight = FontWeight.Bold, color = AppColors.OnFocused) }
            }
            PanelEnd.NONE -> Unit
        }
    }
}
