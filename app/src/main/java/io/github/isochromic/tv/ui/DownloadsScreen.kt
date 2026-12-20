package io.github.isochromic.tv.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.ClickableSurfaceDefaults
import androidx.tv.material3.Surface
import androidx.tv.material3.Text
import coil.compose.AsyncImage
import coil.request.ImageRequest
import io.github.isochromic.tv.AppViewModel
import io.github.isochromic.tv.Section
import io.github.isochromic.tv.data.ByteText
import io.github.isochromic.tv.data.DownloadCenter
import io.github.isochromic.tv.data.DownloadQuality
import io.github.isochromic.tv.data.DownloadRecord
import io.github.isochromic.tv.data.DownloadState
import io.github.isochromic.tv.data.Episode
import io.github.isochromic.tv.data.JellyfinMediaInfo
import io.github.isochromic.tv.data.SeasonDownload
import io.github.isochromic.tv.data.VodItem
import io.github.isochromic.tv.data.VodKind
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

// Downloads (Jellyfin): the picker on a movie or episode, the Downloads screen, and Settings > Downloads.
// Same design as the iPhone app; on the TV and the kids' tablets. Rules in data/Downloads.kt.

/** One line for a download's state ("Downloading 45% · 96 of 210 MB"). */
fun downloadStatus(r: DownloadRecord, waitingForWifi: Boolean = false): String = when (r.state) {
    DownloadState.DONE -> "${r.quality.shortTitle} · ${ByteText.string(r.bytesWritten)}"
    DownloadState.DOWNLOADING -> {
        val f = r.fraction
        val sizes = r.bytesExpected?.let { "${ByteText.string(r.bytesWritten)} of ${ByteText.string(it)}" } ?: ByteText.string(r.bytesWritten)
        (if (f != null) "Downloading ${(f * 100).toInt()}% · " else "Downloading · ") + sizes
    }
    DownloadState.QUEUED -> if (waitingForWifi && r.wifiOnly) "Waiting for Wi-Fi" else "Waiting"
    DownloadState.PAUSED -> "Paused · ${ByteText.string(r.bytesWritten)}"
    DownloadState.FAILED -> "Didn't finish" + (r.error?.let { ": $it" } ?: "")
}

/** The movie page's Download button: shows the download's state; OK picks a size, resumes, or opens Downloads. */
@Composable
fun DownloadButton(vm: AppViewModel, item: VodItem, episode: Episode?) {
    val r = DownloadCenter.records.firstOrNull { it.playlistId == vm.vodSource?.id && it.itemId == (episode?.id ?: item.itemId) }
    when (r?.state) {
        null -> TvButton("↓  Download", onClick = { vm.downloadTarget = item to episode })
        DownloadState.DONE -> TvButton("✓  Downloaded · ${r.quality.shortTitle}", onClick = { vm.vodDetail = null; vm.section = Section.DOWNLOADS })
        DownloadState.PAUSED, DownloadState.FAILED -> TvButton("↓  ${downloadStatus(r)} · OK to resume", onClick = { vm.resumeDownload(r) })
        else -> TvButton("↓  ${downloadStatus(r)}", onClick = { vm.vodDetail = null; vm.section = Section.DOWNLOADS })
    }
}

/** The Download picker: Original or a smaller copy the server makes while sending. Slides in on the right. */
@Composable
fun DownloadPanel(vm: AppViewModel, item: VodItem, episode: Episode?) {
    BackHandler { vm.downloadTarget = null }
    var choice by remember(item.key, episode?.id) { mutableStateOf<AppViewModel.DownloadChoice?>(null) }
    var error by remember(item.key, episode?.id) { mutableStateOf<String?>(null) }
    val first = remember { FocusRequester() }
    LaunchedEffect(item.key, episode?.id) {
        try {
            choice = vm.downloadChoice(item, episode)
            delay(80)
            runCatching { first.requestFocus() }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = vm.vodErrorText(e)
        }
    }
    Box(Modifier.fillMaxSize().background(Color(0x66000000)), contentAlignment = Alignment.CenterEnd) {
        Column(
            Modifier
                .width(440.dp)
                .fillMaxHeight()
                .background(AppColors.Panel)
                // Scrolls when the sizes don't all fit (the focused row is brought into view).
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 28.dp, vertical = 32.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text("Download", fontSize = 22.sp, fontWeight = FontWeight.SemiBold)
            Text(
                episode?.let { "${item.name} · S${it.season} E${it.number}" } ?: item.name,
                fontSize = 15.sp, color = AppColors.TextDim, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            DimText("Smaller copies are made by your server while they download.", size = 13)
            Spacer(Modifier.height(6.dp))
            val c = choice
            when {
                c != null -> {
                    c.qualities.forEachIndexed { i, q ->
                        TvRow(
                            onClick = {
                                vm.startDownload(item, episode, q, c)
                                vm.downloadTarget = null
                            },
                            modifier = if (i == 0) Modifier.focusRequester(first) else Modifier,
                            selected = q == DownloadQuality.MEDIUM,
                        ) {
                            Column(Modifier.weight(1f)) {
                                Text(q.title, fontSize = 16.sp, fontWeight = FontWeight.Medium)
                                DimText(c.sizeText(q), size = 13)
                            }
                        }
                    }
                    Spacer(Modifier.height(6.dp))
                    TvRow(onClick = { vm.updateDownloadWifiOnly(!vm.downloadWifiOnly) }) {
                        Text("Wi-Fi only", fontSize = 15.sp, modifier = Modifier.weight(1f))
                        Text(if (vm.downloadWifiOnly) "On" else "Off", fontSize = 15.sp, color = AppColors.TextDim)
                    }
                    DimText("Saves to: ${c.storage.label} · ${ByteText.string(c.storage.freeBytes)} free", Modifier.padding(start = 16.dp), size = 13)
                }
                error != null -> DimText("Couldn't ask the server about this file: $error")
                else -> DimText("Asking the server about the file…")
            }
        }
    }
}

/**
 * Download season: every episode of a season at one size, queued in order (they download one at a
 * time). Episodes already downloaded or downloading are skipped; "Only ones not watched" skips watched ones.
 */
@Composable
fun SeasonDownloadPanel(vm: AppViewModel, t: AppViewModel.SeasonTarget) {
    BackHandler { vm.seasonDownloadTarget = null }
    val key = t.item.key + ":" + t.season
    var infos by remember(key) { mutableStateOf<Map<String, JellyfinMediaInfo?>?>(null) }
    var storage by remember(key) { mutableStateOf<DownloadCenter.Storage?>(null) }
    var error by remember(key) { mutableStateOf<String?>(null) }
    var unwatchedOnly by remember(key) { mutableStateOf(false) }
    val already = remember(key, DownloadCenter.records) { vm.seasonAlreadyIds(t.episodes) }
    val watched = remember(key) { vm.seasonWatchedIds(t.episodes) }
    val first = remember { FocusRequester() }
    val ctx = LocalContext.current
    LaunchedEffect(key) {
        try {
            storage = vm.currentDownloadStorage()
            val todo = SeasonDownload.pick(t.episodes, already, emptySet(), false)
            infos = vm.seasonFileInfo(todo)
            delay(80)
            runCatching { first.requestFocus() }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = vm.vodErrorText(e)
        }
    }
    val eps = SeasonDownload.pick(t.episodes, already, watched, unwatchedOnly)
    val someWatched = SeasonDownload.pick(t.episodes, already, emptySet(), false).any { it.id in watched }
    Box(Modifier.fillMaxSize().background(Color(0x66000000)), contentAlignment = Alignment.CenterEnd) {
        Column(
            Modifier
                .width(460.dp)
                .fillMaxHeight()
                .background(AppColors.Panel)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 28.dp, vertical = 32.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text("Download ${t.seasonName}", fontSize = 22.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(t.item.name, fontSize = 15.sp, color = AppColors.TextDim, maxLines = 1, overflow = TextOverflow.Ellipsis)
            val skipped = already.size
            DimText(
                "Every episode downloads in order, one at a time." +
                    if (skipped > 0) " $skipped already downloaded or on the way, so they're skipped." else "",
                size = 13,
            )
            Spacer(Modifier.height(6.dp))
            val i = infos
            val st = storage
            when {
                i != null && st != null -> {
                    if (someWatched) {
                        TvRow(onClick = { unwatchedOnly = !unwatchedOnly }) {
                            Text("Only ones not watched", fontSize = 15.sp, modifier = Modifier.weight(1f))
                            Text(if (unwatchedOnly) "On" else "Off", fontSize = 15.sp, color = AppColors.TextDim)
                        }
                    }
                    if (eps.isEmpty()) {
                        DimText(if (skipped > 0 && !unwatchedOnly) "Every episode of this season is already downloaded or downloading."
                            else "Nothing left to download here.")
                    } else {
                        val offered = SeasonDownload.offered(eps.map { i[it.id] })
                        offered.forEachIndexed { n, q ->
                            val (bytes, unknown) = SeasonDownload.total(q, eps, i)
                            val size = when {
                                bytes == 0L -> "size not known yet"
                                unknown -> "at least " + ByteText.string(bytes)
                                q == DownloadQuality.ORIGINAL -> ByteText.string(bytes)
                                else -> "about " + ByteText.string(bytes)
                            }
                            val tooBig = bytes > st.freeBytes
                            TvRow(
                                onClick = {
                                    vm.startSeasonDownload(t.item, eps, q, i)
                                    vm.seasonDownloadTarget = null
                                },
                                modifier = if (n == 0) Modifier.focusRequester(first) else Modifier,
                                selected = q == DownloadQuality.MEDIUM,
                            ) {
                                Column(Modifier.weight(1f)) {
                                    Text(q.title, fontSize = 16.sp, fontWeight = FontWeight.Medium)
                                    DimText(
                                        "${eps.size} episode${if (eps.size == 1) "" else "s"} · $size" + if (tooBig) " · more than the free space" else "",
                                        size = 13,
                                    )
                                }
                            }
                        }
                    }
                    Spacer(Modifier.height(6.dp))
                    TvRow(onClick = { vm.updateDownloadWifiOnly(!vm.downloadWifiOnly) }) {
                        Text("Wi-Fi only", fontSize = 15.sp, modifier = Modifier.weight(1f))
                        Text(if (vm.downloadWifiOnly) "On" else "Off", fontSize = 15.sp, color = AppColors.TextDim)
                    }
                    DimText("Saves to: ${st.label} · ${ByteText.string(st.freeBytes)} free", Modifier.padding(start = 16.dp), size = 13)
                }
                error != null -> DimText("Couldn't ask the server about the episodes: $error")
                else -> DimText("Asking the server about ${t.episodes.size - already.size} episodes…")
            }
        }
    }
}

// ---- The Downloads screen ---------------------------------------------------------------------

@Composable
fun DownloadsScreen(vm: AppViewModel) {
    val ctx = LocalContext.current
    LaunchedEffect(Unit) { vm.openDownloads() }
    val all = DownloadCenter.records
    val active = all.filter { it.state != DownloadState.DONE }.sortedBy { it.addedMs }
    val done = all.filter { it.state == DownloadState.DONE }
    val movies = done.filter { it.episode == null }.sortedByDescending { it.finishedMs ?: it.addedMs }
    val shows = done.filter { it.episode != null }.groupBy { it.playlistId + ":" + it.item.itemId }.values
        .sortedByDescending { list -> list.maxOf { it.finishedMs ?: it.addedMs } }
    val wifiWait = remember(all) { DownloadCenter.waitingForWifi(ctx) }
    val storage = remember(vm.downloadStorageVersion) { vm.currentDownloadStorage() }
    val used = remember(all) { DownloadCenter.usedBytes() }
    var openShow by remember { mutableStateOf<String?>(null) }

    val showEpisodes = openShow?.let { key -> shows.firstOrNull { it.first().let { r -> r.playlistId + ":" + r.item.itemId } == key } }
    if (showEpisodes != null) {
        DownloadedShow(vm, showEpisodes) { openShow = null }
        return
    }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 48.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        item {
            ScreenTitle(
                "Downloads",
                if (all.isEmpty()) null
                else "${done.size} title${if (done.size == 1) "" else "s"} · ${ByteText.string(used)} · ${ByteText.string(storage.freeBytes)} free on ${storage.label.lowercase()}",
            )
        }
        val pending = DownloadCenter.pending.size
        if (pending > 0) item {
            DimText("$pending watch update${if (pending == 1) "" else "s"} waiting to reach your server. They're sent when it answers.",
                Modifier.padding(start = 4.dp, bottom = 6.dp))
        }
        if (all.isEmpty()) {
            item {
                CenterMessage(
                    "Nothing downloaded yet",
                    "Open a movie or show from your Jellyfin server and choose Download. Downloads play with no internet, like in the car.",
                )
            }
            return@LazyColumn
        }
        if (active.isNotEmpty()) {
            item { SectionLabel("Downloading") }
            items(active, key = { "a:" + it.id }) { r ->
                TvRow(
                    onClick = {
                        when (r.state) {
                            DownloadState.DOWNLOADING, DownloadState.QUEUED -> DownloadCenter.pause(r.id)
                            else -> vm.resumeDownload(r)
                        }
                    },
                    onLongClick = { DownloadCenter.remove(r.id) },
                    modifier = Modifier.width(820.dp),
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(r.displayName, fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        DimText("${r.quality.shortTitle} · ${downloadStatus(r, wifiWait)}", size = 13)
                        r.fraction?.let {
                            Spacer(Modifier.height(6.dp))
                            Bar(it, Modifier.width(420.dp))
                        }
                    }
                    DimText(
                        if (r.state == DownloadState.DOWNLOADING || r.state == DownloadState.QUEUED) "OK pause · hold OK cancel"
                        else "OK resume · hold OK cancel",
                        size = 13,
                    )
                }
            }
        }
        if (shows.isNotEmpty()) item {
            SectionLabel("Shows")
            LazyRow(horizontalArrangement = Arrangement.spacedBy(16.dp), contentPadding = PaddingValues(vertical = 10.dp, horizontal = 12.dp)) {
                items(shows, key = { it.first().id }) { eps ->
                    val r = eps.first()
                    val size = eps.sumOf { it.bytesWritten }
                    DownloadPoster(r.item, "${eps.size} episode${if (eps.size == 1) "" else "s"} · ${ByteText.string(size)}") {
                        openShow = r.playlistId + ":" + r.item.itemId
                    }
                }
            }
        }
        if (movies.isNotEmpty()) item {
            SectionLabel("Movies")
            LazyRow(horizontalArrangement = Arrangement.spacedBy(16.dp), contentPadding = PaddingValues(vertical = 10.dp, horizontal = 12.dp)) {
                items(movies, key = { it.id }) { r ->
                    DownloadPoster(r.item, "${r.quality.shortTitle} · ${ByteText.string(r.bytesWritten)}",
                        onLongClick = { DownloadCenter.remove(r.id) }) { vm.playDownload(r) }
                }
            }
            DimText("OK plays · hold OK deletes the download", Modifier.padding(start = 12.dp), size = 13)
        }
    }
}

/** A downloaded show's episodes: OK plays, hold OK deletes. */
@Composable
private fun DownloadedShow(vm: AppViewModel, eps: List<DownloadRecord>, onBack: () -> Unit) {
    BackHandler { onBack() }
    val first = remember { FocusRequester() }
    LaunchedEffect(Unit) {
        delay(80)
        runCatching { first.requestFocus() }
    }
    val sorted = eps.sortedWith(compareBy({ it.episode?.season ?: 0 }, { it.episode?.number ?: 0 }))
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 48.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        item { ScreenTitle(eps.first().item.name, "Downloaded episodes · OK plays · hold OK deletes") }
        items(sorted, key = { it.id }) { r ->
            val e = r.episode!!
            val resume = vm.vodResumes[r.streamId]
            TvRow(
                onClick = { vm.playDownload(r) },
                onLongClick = { DownloadCenter.remove(r.id) },
                modifier = (if (r === sorted.first()) Modifier.focusRequester(first) else Modifier).width(820.dp),
            ) {
                Text("S${e.season} E${e.number}", fontSize = 15.sp, color = AppColors.TextDim, modifier = Modifier.width(90.dp))
                Column(Modifier.weight(1f)) {
                    Text(e.title, fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (resume != null && !resume.finished) {
                        Spacer(Modifier.height(5.dp))
                        Bar(resume.fraction, Modifier.width(220.dp))
                    }
                }
                DimText("${r.quality.shortTitle} · ${ByteText.string(r.bytesWritten)}", size = 13)
            }
        }
    }
}

@Composable
private fun SectionLabel(text: String) {
    Text(text, fontSize = 18.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 4.dp, top = 12.dp, bottom = 2.dp))
}

@Composable
private fun Bar(fraction: Float, modifier: Modifier) {
    Box(modifier.height(4.dp).clip(RoundedCornerShape(2.dp)).background(Color(0x33FFFFFF))) {
        Box(Modifier.fillMaxWidth(fraction.coerceIn(0f, 1f)).fillMaxHeight().background(AppColors.Accent))
    }
}

@Composable
private fun DownloadPoster(item: VodItem, sub: String, onLongClick: (() -> Unit)? = null, onClick: () -> Unit) {
    val shape = RoundedCornerShape(10.dp)
    Column(Modifier.width(130.dp)) {
        Surface(
            onClick = onClick,
            onLongClick = onLongClick,
            modifier = Modifier.size(130.dp, 195.dp),
            shape = ClickableSurfaceDefaults.shape(shape),
            colors = glassColors(AppColors.Card),
            border = glassBorder(shape),
            scale = ClickableSurfaceDefaults.scale(focusedScale = 1.06f),
        ) {
            val url = item.poster
            if (url != null) {
                val ctx = LocalContext.current
                val req = remember(url) { ImageRequest.Builder(ctx).data(url).size(260, 390).crossfade(false).build() }
                AsyncImage(model = req, contentDescription = item.name, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
            } else {
                Box(Modifier.fillMaxSize().padding(10.dp), contentAlignment = Alignment.Center) {
                    Text(item.name, fontSize = 14.sp, color = AppColors.TextDim, maxLines = 4)
                }
            }
        }
        Spacer(Modifier.height(6.dp))
        Text(item.name, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(sub, fontSize = 12.sp, color = AppColors.TextDim, maxLines = 1)
    }
}

// ---- Settings > Downloads ----------------------------------------------------------------------

/** The Downloads rows in Settings (only when there's a Jellyfin server or something downloaded). */
fun LazyListScope.downloadSettings(vm: AppViewModel) {
    item {
        val ctx = LocalContext.current
        LaunchedEffect(Unit) { DownloadCenter.load(ctx) }
        SettingHeader("Downloads")
    }
    item(key = "dl_storage") {
        var open by remember { mutableStateOf(false) }
        val current = remember(vm.downloadStorageVersion) { vm.currentDownloadStorage() }
        val all = remember(open, vm.downloadStorageVersion) { vm.downloadStorages() }
        Column {
            SettingToggle(
                title = "Save downloads to",
                value = "${current.label} (${ByteText.string(current.freeBytes)} free)",
                hint = if (all.size > 1) "This device or the SD card. Finished downloads stay where they are." else "An SD card shows here when one is in.",
                onClick = { if (all.size > 1) open = !open },
            )
            if (open) all.forEach { s ->
                TvRow(onClick = { vm.setDownloadStorage(s); open = false }, selected = s.root.path == current.root.path,
                    modifier = Modifier.padding(start = 32.dp).width(520.dp)) {
                    Text(s.label, fontSize = 15.sp, modifier = Modifier.weight(1f))
                    DimText("${ByteText.string(s.freeBytes)} free", size = 13)
                }
            }
        }
    }
    item(key = "dl_wifi") {
        SettingToggle(
            title = "Download on Wi-Fi only",
            value = if (vm.downloadWifiOnly) "On" else "Off",
            hint = "New downloads wait for Wi-Fi instead of using mobile data or a hotspot.",
            onClick = { vm.updateDownloadWifiOnly(!vm.downloadWifiOnly) },
        )
    }
    item(key = "dl_delete_watched") {
        SettingToggle(
            title = "Delete episodes after watching",
            value = if (vm.deleteWatchedDownloads) "On" else "Off",
            hint = "Frees space on its own once an episode is watched to the end.",
            onClick = { vm.updateDeleteWatchedDownloads(!vm.deleteWatchedDownloads) },
        )
    }
    item(key = "dl_all") {
        val n = DownloadCenter.records.size
        ClearRow(
            title = "Delete all downloads",
            count = n,
            noun = "download",
            hint = "${ByteText.string(DownloadCenter.usedBytes())}. Press OK twice to delete them all.",
            onClear = { DownloadCenter.removeAll() },
        )
    }
}
