package io.github.isochromic.tv.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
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
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.ClickableSurfaceDefaults
import androidx.tv.material3.Icon
import androidx.tv.material3.Surface
import androidx.tv.material3.Text
import coil.compose.AsyncImage
import coil.request.ImageRequest
import io.github.isochromic.tv.AppViewModel
import io.github.isochromic.tv.data.JellyfinEntry
import io.github.isochromic.tv.data.JellyfinFolder
import io.github.isochromic.tv.data.JellyfinFolderSort
import io.github.isochromic.tv.data.JellyfinPosterMark
import io.github.isochromic.tv.data.VodKind
import kotlinx.coroutines.delay

// A Jellyfin library that isn't Movies or Shows (home videos, music videos, mixed folders): its own side menu
// item and this page. Continue watching (top level), Folders | All videos, A–Z | Newest first, then folders and
// videos as wide cards. OK on a folder opens it (Back goes up one); OK on a video opens its page (as a movie).

private const val LIBRARY_COLUMNS = 4

@Composable
fun LibraryScreen(vm: AppViewModel) {
    val lib = vm.openLibrary ?: return
    val p = vm.vodSource
    val folder = vm.libraryPath.lastOrNull()
    BackHandler(enabled = vm.libraryPath.isNotEmpty()) { vm.libraryBack() }
    // Waits a moment, so passing over the menu item on the way somewhere else starts nothing.
    LaunchedEffect(lib.id, p?.id) {
        if (vm.libraryPage == null && !vm.libraryLoading) {
            delay(300)
            vm.loadLibrary()
        }
    }

    val page = vm.libraryPage
    val gridKey = "${folder?.id ?: lib.id}|${vm.libraryAll}|${vm.librarySort}"
    val state = vm.libraryGridStates.getOrPut(gridKey) { LazyGridState() }
    LaunchedEffect(state, page?.videos?.size, page?.folders?.size) {
        val count = (page?.folders?.size ?: 0) + (page?.videos?.size ?: 0)
        snapshotFlow { state.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0 }
            .collect { last -> if (count > 0 && last >= count - LIBRARY_COLUMNS * 2) vm.loadMoreLibrary() }
    }
    val full: (androidx.compose.foundation.lazy.grid.LazyGridItemSpanScope.() -> GridItemSpan) = { GridItemSpan(maxLineSpan) }

    LazyVerticalGrid(
        columns = GridCells.Fixed(LIBRARY_COLUMNS),
        state = state,
        modifier = Modifier.fillMaxSize(),
        horizontalArrangement = Arrangement.spacedBy(18.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
        contentPadding = PaddingValues(start = 4.dp, end = 4.dp, bottom = 48.dp),
    ) {
        item(key = "title", span = full) {
            Column {
                ScreenTitle(
                    lib.name,
                    subtitle = listOfNotNull(p?.name, *vm.libraryPath.map { it.name }.toTypedArray()).joinToString("  ›  "),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LibraryChip("Folders", on = !vm.libraryAll) { vm.setLibraryView(all = false) }
                    LibraryChip("All videos", on = vm.libraryAll) { vm.setLibraryView(all = true) }
                    val next = if (vm.librarySort == JellyfinFolderSort.NAME) JellyfinFolderSort.NEWEST else JellyfinFolderSort.NAME
                    LibraryChip("Sort: ${vm.librarySort.title}", on = false) { vm.setLibraryView(vm.libraryAll, next) }
                }
                lib.unsupportedText?.takeIf { folder == null }?.let {
                    Spacer(Modifier.height(10.dp))
                    DimText(it)
                }
            }
        }
        if (folder == null && vm.libraryResume.isNotEmpty()) {
            item(key = "continue", span = full) {
                SectionBlock("Continue watching") {
                    LazyRow(
                        horizontalArrangement = Arrangement.spacedBy(18.dp),
                        contentPadding = PaddingValues(vertical = 10.dp, horizontal = 4.dp),
                    ) {
                        items(vm.libraryResume, key = { "r:" + it.item.key + (it.episode?.id ?: "") }) { e ->
                            LibraryVideoCard(vm, e, "libr", Modifier.width(300.dp))
                        }
                    }
                }
            }
        }
        val folders = if (vm.libraryAll) emptyList() else page?.folders.orEmpty()
        if (folders.isNotEmpty()) {
            item(key = "folders-title", span = full) { SectionTitle("Folders") }
            items(folders, key = { "f:" + it.id }) { LibraryFolderCard(vm, it) }
        }
        val videos = page?.videos.orEmpty().distinctBy { it.item.key }
        if (videos.isNotEmpty()) {
            if (folders.isNotEmpty()) item(key = "videos-title", span = full) { SectionTitle("Videos") }
            items(videos, key = { "v:" + it.item.key }) { LibraryVideoCard(vm, it, "lib", Modifier.fillMaxWidth()) }
        }
        when {
            page == null && vm.libraryError != null -> item(key = "error", span = full) {
                CenterMessage("Couldn't open ${lib.name}", vm.libraryError) { TvButton("Try again", onClick = { vm.loadLibrary() }) }
            }
            page == null -> item(key = "loading", span = full) { DimText("Loading…") }
            folders.isEmpty() && videos.isEmpty() -> item(key = "empty", span = full) {
                CenterMessage(if (vm.libraryAll) "No videos here" else "Nothing here Kroma can play")
            }
            vm.libraryLoading -> item(key = "more", span = full) { DimText("Loading more…") }
        }
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(text, fontSize = 20.sp, fontWeight = FontWeight.SemiBold, color = AppColors.Text, modifier = Modifier.padding(top = 6.dp))
}

@Composable
private fun LibraryChip(text: String, on: Boolean, onClick: () -> Unit) {
    val shape = RoundedCornerShape(percent = 50)
    var focused by remember { mutableStateOf(false) }
    Surface(
        onClick = onClick,
        modifier = Modifier.onFocusChanged { focused = it.isFocused },
        shape = ClickableSurfaceDefaults.shape(shape),
        colors = glassColors(if (on) AppColors.Accent.copy(alpha = 0.12f) else AppColors.Card),
        border = glassBorder(shape),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.04f),
    ) {
        Text(
            text,
            fontSize = 13.sp,
            maxLines = 1,
            color = if (on && !focused) AppColors.Accent else AppColors.Text,
            modifier = Modifier.glassSheen(focused, shape).padding(horizontal = 16.dp, vertical = 7.dp),
        )
    }
}

/** A folder: its picture when the server has one, else a folder icon; name and how many things are in it. */
@Composable
private fun LibraryFolderCard(vm: AppViewModel, f: JellyfinFolder) {
    val shape = RoundedCornerShape(12.dp)
    Surface(
        onClick = { vm.openLibraryFolder(f) },
        modifier = Modifier.fillMaxWidth().height(110.dp),
        shape = ClickableSurfaceDefaults.shape(shape),
        colors = glassColors(AppColors.Card),
        border = glassBorder(shape),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.05f),
    ) {
        Box(Modifier.fillMaxSize()) {
            if (f.image != null) {
                WideImage(f.image, f.name, Modifier.fillMaxSize())
                Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.8f)))))
            } else {
                Icon(OrkaIcons.Library, contentDescription = null, tint = AppColors.Accent, modifier = Modifier.padding(14.dp).size(22.dp))
            }
            Column(Modifier.align(Alignment.BottomStart).padding(14.dp)) {
                Text(f.name, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
                f.childCount?.let { Text(if (it == 1) "1 item" else "$it items", fontSize = 12.sp, color = Color(0xFFC8CCD6)) }
            }
        }
    }
}

/** A video: wide picture with progress, title and a short line under it. OK opens its page. */
@Composable
private fun LibraryVideoCard(vm: AppViewModel, e: JellyfinEntry, rowKey: String, modifier: Modifier) {
    val item = e.item
    val focusKey = "$rowKey|${item.key}"
    val fr = remember { FocusRequester() }
    if (vm.vodFocusKey == focusKey) {
        LaunchedEffect(Unit) {
            delay(150)
            runCatching { fr.requestFocus() }
            vm.vodFocusKey = null
        }
    }
    val ud = vm.jfUserData[item.itemId]
    val entry = if (ud != null && e.userData != null) e.copy(userData = e.userData.copy(played = ud.played, favorite = ud.favorite)) else e
    val progress = JellyfinPosterMark.progress(entry)
    val shape = RoundedCornerShape(10.dp)
    Column(modifier) {
        Surface(
            onClick = {
                vm.vodFocusKey = focusKey
                vm.vodDetail = item
            },
            modifier = Modifier.fillMaxWidth().aspectRatio(16f / 9f).focusRequester(fr),
            shape = ClickableSurfaceDefaults.shape(shape),
            colors = glassColors(AppColors.Card),
            border = glassBorder(shape),
            scale = ClickableSurfaceDefaults.scale(focusedScale = 1.05f),
        ) {
            Box(Modifier.fillMaxSize()) {
                WideImage(item.poster, item.name, Modifier.fillMaxSize())
                if (progress != null) {
                    Box(
                        Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(horizontal = 10.dp, vertical = 9.dp)
                            .height(3.dp).clip(RoundedCornerShape(2.dp)).background(Color(0x40FFFFFF))
                    ) {
                        Box(Modifier.fillMaxWidth(progress).fillMaxHeight().background(AppColors.Highlight))
                    }
                }
                if (entry.userData?.played == true) {
                    Box(
                        Modifier.align(Alignment.TopEnd).padding(8.dp).size(20.dp).clip(RoundedCornerShape(percent = 50))
                            .background(Color.Black.copy(alpha = 0.6f)),
                        contentAlignment = Alignment.Center,
                    ) { Text("✓", fontSize = 12.sp, color = AppColors.Accent) }
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        Text(e.episode?.title ?: item.name, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, color = AppColors.Text)
        val sub = listOfNotNull(
            e.episode?.let { "${item.name} · S${it.season} E${it.number}" },
            item.year?.takeIf { e.episode == null }?.toString(),
            e.duration?.takeIf { it >= 60 }?.let { "${(it / 60).toInt()} min" },
            if (item.kind == VodKind.SERIES) "Show" else null,
        ).joinToString(" · ")
        if (sub.isNotEmpty()) Text(sub, fontSize = 12.sp, color = AppColors.TextDim, maxLines = 1)
    }
}

/** Pictures are decoded small (the onn has 2GB of memory). */
@Composable
private fun WideImage(url: String?, name: String, modifier: Modifier) {
    if (url == null) {
        Box(modifier.background(Color(0x22FFFFFF)), contentAlignment = Alignment.Center) {
            Icon(OrkaIcons.Shows, contentDescription = null, tint = AppColors.TextDim, modifier = Modifier.size(28.dp))
        }
        return
    }
    val ctx = LocalContext.current
    val req = remember(url) { ImageRequest.Builder(ctx).data(url).size(480, 270).crossfade(false).build() }
    AsyncImage(model = req, contentDescription = name, contentScale = ContentScale.Crop, modifier = modifier)
}
