package io.github.isochromic.tv.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.focusGroup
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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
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
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.ClickableSurfaceDefaults
import androidx.tv.material3.Icon
import androidx.tv.material3.Surface
import androidx.tv.material3.Text
import coil.compose.AsyncImage
import coil.request.ImageRequest
import io.github.isochromic.tv.AppViewModel
import io.github.isochromic.tv.Section
import io.github.isochromic.tv.data.Channel
import io.github.isochromic.tv.data.DownloadCenter
import io.github.isochromic.tv.data.DownloadState
import io.github.isochromic.tv.data.Episode
import io.github.isochromic.tv.data.MovieInfo
import io.github.isochromic.tv.data.Person
import io.github.isochromic.tv.data.SeriesInfo
import io.github.isochromic.tv.data.VodItem
import io.github.isochromic.tv.ui.player.PlayerIcons
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

// A show's page, laid out like Wholphin (Alex, Dec 2026): the backdrop fills the screen; the show's
// title art (or name), facts, summary and round buttons sit top left; below are Seasons, Cast and
// More like this. Opening a season shows its page: season tabs on top, the focused episode's details,
// a row of wide episode stills, and that episode's buttons.

@Composable
fun ShowPage(vm: AppViewModel, item: VodItem) {
    var info by remember(item.key) { mutableStateOf<SeriesInfo?>(null) }
    var error by remember(item.key) { mutableStateOf<String?>(null) }
    var similar by remember(item.key) { mutableStateOf<List<VodItem>>(emptyList()) }
    /** The open season page; null = the show's page. */
    var season by remember(item.key) { mutableStateOf<Int?>(null) }
    /** The season the show's page refocuses when coming back from a season page. */
    var lastSeason by remember(item.key) { mutableStateOf<Int?>(null) }
    /** False while moving along the season tabs: the remote stays on the tabs. */
    var focusEpisodes by remember(item.key) { mutableStateOf(true) }
    val overviewList = remember(item.key) { LazyListState() }
    val seasonsRow = remember(item.key) { LazyListState() }
    LaunchedEffect(item.key) {
        try {
            info = vm.seriesInfo(item)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = vm.vodErrorText(e)
        }
        similar = vm.similarTitles(item)
    }
    BackHandler(enabled = season != null) { season = null }
    val endPad = if (vm.miniPlayerShowing) (MINI_PLAYER_WIDTH + MINI_PLAYER_MARGIN + 20).dp else 48.dp
    Box(Modifier.fillMaxSize().background(AppColors.Bg)) {
        Backdrop(info?.backdrop ?: item.poster)
        val i = info
        val s = season
        when {
            i == null -> Column(Modifier.padding(start = 56.dp, top = 48.dp)) {
                TitleArt(null, item.name, 90.dp)
                Spacer(Modifier.height(16.dp))
                DimText(error?.let { "Couldn't load the episodes: $it" } ?: "Loading…", size = 16)
            }
            s != null && s in i.seasons -> SeasonPage(vm, item, i, s, endPad, focusEpisodes, onSeason = { focusEpisodes = false; season = it; lastSeason = it })
            else -> ShowOverview(vm, item, i, similar, endPad, overviewList, seasonsRow, lastSeason) {
                focusEpisodes = true
                season = it
                lastSeason = it
            }
        }
    }
}

/** The show's backdrop, bright on the right, fading into the page on the left and at the bottom. */
@Composable
private fun Backdrop(url: String?) {
    if (url == null) return
    val ctx = LocalContext.current
    val req = remember(url) { ImageRequest.Builder(ctx).data(url).size(1280, 720).crossfade(true).build() }
    Box(Modifier.fillMaxSize()) {
        AsyncImage(
            model = req, contentDescription = null, contentScale = ContentScale.Crop,
            modifier = Modifier.fillMaxSize().graphicsLayer { alpha = 0.75f },
        )
        Box(
            Modifier.fillMaxSize().background(
                Brush.horizontalGradient(
                    0f to AppColors.Bg.copy(alpha = 0.94f), 0.45f to AppColors.Bg.copy(alpha = 0.7f), 1f to Color.Transparent,
                )
            )
        )
        Box(
            Modifier.fillMaxSize().background(
                Brush.verticalGradient(0.45f to Color.Transparent, 1f to AppColors.Bg.copy(alpha = 0.9f))
            )
        )
    }
}

/** The show's logo art when the server has one, else its name in large type. */
@Composable
private fun TitleArt(logo: String?, name: String, height: Dp) {
    var failed by remember(logo) { mutableStateOf(false) }
    if (logo != null && !failed) {
        val ctx = LocalContext.current
        val req = remember(logo) { ImageRequest.Builder(ctx).data(logo).size(600, 240).build() }
        AsyncImage(
            model = req, contentDescription = name, contentScale = ContentScale.Fit, alignment = Alignment.CenterStart,
            onError = { failed = true },
            modifier = Modifier.height(height).widthIn(max = height * 3.6f),
        )
    } else {
        Text(
            name, fontSize = if (height > 70.dp) 34.sp else 26.sp, fontWeight = FontWeight.SemiBold,
            maxLines = 2, overflow = TextOverflow.Ellipsis, color = AppColors.Text,
        )
    }
}

private fun seasonName(i: SeriesInfo, s: Int): String =
    i.seasonInfo[s]?.name?.takeIf { it.isNotBlank() } ?: if (s == 0) "Specials" else "Season $s"

private fun dotLine(vararg parts: String?) = parts.filterNotNull().filter { it.isNotBlank() }.joinToString("  •  ")

private fun shortMinutes(sec: Int?): String? = sec?.takeIf { it > 0 }?.let { s ->
    val m = s / 60
    if (m >= 60) "${m / 60}h ${m % 60}m" else "${m}m"
}

// ---- The show's page ----------------------------------------------------------------------------

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ShowOverview(
    vm: AppViewModel,
    item: VodItem,
    i: SeriesInfo,
    similar: List<VodItem>,
    endPad: Dp,
    listState: LazyListState,
    seasonsRow: LazyListState,
    lastSeason: Int?,
    openSeason: (Int) -> Unit,
) {
    val jelly = vm.vodSource?.isJellyfin == true
    val playFocus = remember { FocusRequester() }
    val seasonFocus = remember(i) { i.seasons.associateWith { FocusRequester() } }
    val scope = rememberCoroutineScope()
    LaunchedEffect(i) {
        delay(100)
        val back = lastSeason?.let { seasonFocus[it] }
        runCatching { (back ?: playFocus).requestFocus() }
    }
    // Scroll only as far as needed (the TV default re-centres every focused item, so the page
    // jumped a little moving from Play to Shuffle or Favorite).
    CompositionLocalProvider(LocalBringIntoViewSpec provides MinimalScroll) {
    LazyColumn(
        state = listState,
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(top = 40.dp, bottom = 48.dp),
        verticalArrangement = Arrangement.spacedBy(26.dp),
    ) {
        item(key = "header") {
            Column(Modifier.padding(start = 56.dp, end = endPad)) {
                TitleArt(i.logo, i.name, 90.dp)
                Spacer(Modifier.height(14.dp))
                val facts = dotLine(
                    i.years ?: item.year?.toString(),
                    i.runtimeMin?.let { "${it}m" },
                    i.officialRating,
                    (i.rating ?: item.rating)?.let { "★ %.1f".format(it) },
                )
                if (facts.isNotEmpty()) Text(facts, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = AppColors.Text)
                i.studio?.let { Text(it, fontSize = 16.sp, color = AppColors.Text, modifier = Modifier.padding(top = 4.dp)) }
                i.genre?.let { Text(it, fontSize = 15.sp, color = AppColors.TextDim, modifier = Modifier.padding(top = 2.dp)) }
                i.plot?.let {
                    Text(
                        it, fontSize = 15.sp, lineHeight = 22.sp, color = AppColors.Text, maxLines = 3, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(top = 14.dp).widthIn(max = 640.dp),
                    )
                }
                Spacer(Modifier.height(20.dp))
                // Back on the buttons: scroll all the way up so the logo and summary show again
                // (the list only scrolled far enough to show the buttons).
                Box(Modifier.onFocusChanged { if (it.hasFocus) scope.launch { listState.animateScrollToItem(0) } }) {
                    ShowButtons(vm, item, i, jelly, playFocus)
                }
            }
        }
        if (i.seasons.isEmpty()) {
            item(key = "none") { DimText("No episodes yet.", Modifier.padding(start = 56.dp), size = 16) }
        } else {
            item(key = "seasons") {
                Column {
                    SectionTitle(if (i.seasons.size == 1) "Season" else "Seasons (${i.seasons.size})")
                    LazyRow(
                        state = seasonsRow,
                        contentPadding = PaddingValues(start = 56.dp, end = endPad, top = 8.dp, bottom = 8.dp),
                        horizontalArrangement = Arrangement.spacedBy(18.dp),
                    ) {
                        items(i.seasons, key = { it }) { s ->
                            SeasonPoster(vm, item, i, s, seasonFocus[s]) { openSeason(s) }
                        }
                    }
                }
            }
        }
        if (i.people.isNotEmpty()) item(key = "people") { PeopleRow(i.people, endPad) }
        if (similar.isNotEmpty()) item(key = "similar") { SimilarRow(vm, similar, endPad) }
    }
    }
}

@Composable
private fun PeopleRow(people: List<Person>, endPad: Dp) {
    // A server can list someone twice with the same role, and a row's keys must differ.
    val list = remember(people) { people.distinctBy { it.name to it.role } }
    Column {
        SectionTitle("Cast & Crew")
        LazyRow(
            contentPadding = PaddingValues(start = 56.dp, end = endPad, top = 8.dp, bottom = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(18.dp),
        ) {
            items(list, key = { "${it.name}|${it.role}" }) { PersonCard(it) }
        }
    }
}

@Composable
private fun SimilarRow(vm: AppViewModel, similar: List<VodItem>, endPad: Dp) {
    Column {
        SectionTitle("More like this")
        LazyRow(
            contentPadding = PaddingValues(start = 56.dp, end = endPad, top = 8.dp, bottom = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(18.dp),
        ) {
            items(similar, key = { it.key }) { PosterCard(vm, it, "similar") }
        }
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(text, fontSize = 22.sp, fontWeight = FontWeight.SemiBold, color = AppColors.Text, modifier = Modifier.padding(start = 56.dp))
}

/** Play / Resume, then round buttons: Shuffle, Watched and Favorite (the last two on Jellyfin). */
@Composable
private fun ShowButtons(vm: AppViewModel, item: VodItem, i: SeriesInfo, jelly: Boolean, playFocus: FocusRequester) {
    val last = vm.lastEpisode(item)
    val resumeEp = last?.episode?.takeIf { e -> i.episodes[e.season].orEmpty().any { it.id == e.id } }
    // Without a spot to resume: the first episode not watched yet (Jellyfin), else the very first.
    val firstEp = remember(i, vm.jfUserData) {
        val all = i.seasons.filter { it != 0 }.ifEmpty { i.seasons }.flatMap { i.episodes[it].orEmpty() }
        (if (jelly) all.firstOrNull { !vm.isJellyfinPlayed(it.id) } else null) ?: all.firstOrNull()
    }
    val target = resumeEp ?: firstEp
    val hint = remember { Hint() }
    Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
        val label = when {
            resumeEp != null && last?.finished == true -> "Watch again S${resumeEp.season} E${resumeEp.number}"
            resumeEp != null -> "Resume S${resumeEp.season} E${resumeEp.number}"
            target != null && (target.season != i.seasons.firstOrNull() || target.number > 1) -> "Play S${target.season} E${target.number}"
            else -> "Play"
        }
        WatchButton(
            label,
            onClick = {
                val e = target ?: return@WatchButton
                // Resume goes on the way the show was being watched (in order, or shuffled).
                if (resumeEp != null && last?.finished != true) { vm.resumeVod(item, e); return@WatchButton }
                val eps = i.episodes[e.season].orEmpty().distinctBy { it.id }
                val idx = eps.indexOfFirst { it.id == e.id }
                if (idx >= 0) vm.playVod(eps.mapNotNull { vm.vodChannel(item, it) }, idx)
            },
            modifier = Modifier.focusRequester(playFocus),
        )
        // Shuffle (Alex): every episode of every season, in random order. Continue watching goes on with that order.
        RoundButton(PlayerIcons.Shuffle, "Shuffle", hint) {
            val all = i.seasons.flatMap { s -> i.episodes[s].orEmpty() }.distinctBy { it.id }
            val queue = vm.startShuffle(item, all).mapNotNull { vm.vodChannel(item, it) }
            if (queue.isNotEmpty()) vm.playVod(queue, 0, fromStart = true, shuffled = true)
        }
        if (jelly) {
            val allWatched = i.episodes.values.flatten().let { eps -> eps.isNotEmpty() && eps.all { vm.isJellyfinPlayed(it.id) } }
            RoundButton(
                if (allWatched) PlayerIcons.Done else PlayerIcons.Eye,
                if (allWatched) "Watched" else "Mark watched",
                hint,
                tint = if (allWatched) AppColors.Highlight else AppColors.Text,
            ) { vm.setShowPlayed(item, i, !allWatched) }
            val fav = vm.isJellyfinFavorite(item.itemId)
            RoundButton(
                if (fav) PlayerIcons.HeartFilled else PlayerIcons.Heart,
                if (fav) "Favorite" else "Add to favorites",
                hint,
                tint = if (fav) AppColors.Danger else AppColors.Text,
            ) { vm.setJellyfinFavorite(item, !fav) }
        }
        HintText(hint)
    }
}

/** Download, or how the download is going (OK resumes it, or opens Downloads). */
@Composable
private fun DownloadRound(vm: AppViewModel, item: VodItem, episode: Episode?, hint: Hint) {
    val id = episode?.id ?: item.itemId
    val dl = DownloadCenter.records.firstOrNull { it.playlistId == vm.vodSource?.id && it.itemId == id }
    when (dl?.state) {
        null -> RoundButton(PlayerIcons.Download, "Download", hint) { vm.downloadTarget = item to episode }
        DownloadState.PAUSED, DownloadState.FAILED ->
            RoundButton(PlayerIcons.Download, "${downloadStatus(dl)} · OK to resume", hint) { vm.resumeDownload(dl) }
        DownloadState.DONE -> RoundButton(PlayerIcons.Done, "Downloaded · ${dl.quality.shortTitle}", hint, tint = AppColors.Accent) {
            vm.vodDetail = null; vm.section = Section.DOWNLOADS
        }
        else -> RoundButton(PlayerIcons.Download, downloadStatus(dl), hint, tint = AppColors.Accent) {
            vm.vodDetail = null; vm.section = Section.DOWNLOADS
        }
    }
}

/** The name of the focused round button, shown at the end of its row (the icons alone can be cryptic). */
private class Hint {
    var text by mutableStateOf<String?>(null)
}

@Composable
private fun HintText(hint: Hint) {
    hint.text?.let { Text(it, fontSize = 14.sp, color = AppColors.TextDim, maxLines = 1, modifier = Modifier.padding(start = 6.dp)) }
}

/** A round icon button; its name shows in the row's [hint] while focused. */
@Composable
private fun RoundButton(
    icon: ImageVector,
    label: String,
    hint: Hint,
    modifier: Modifier = Modifier,
    tint: Color = AppColors.Text,
    onClick: () -> Unit,
) {
    var focused by remember { mutableStateOf(false) }
    // The label can change while focused (Mark watched -> Watched).
    if (focused) SideEffect { hint.text = label }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Surface(
            onClick = onClick,
            modifier = modifier.size(46.dp).onFocusChanged {
                focused = it.isFocused
                if (it.isFocused) hint.text = label else if (hint.text == label) hint.text = null
            },
            shape = ClickableSurfaceDefaults.shape(CircleShape),
            colors = glassColors(AppColors.Card.copy(alpha = 0.85f)),
            border = glassBorder(CircleShape),
            scale = ClickableSurfaceDefaults.scale(focusedScale = 1.1f),
        ) {
            Box(Modifier.fillMaxSize().glassSheen(focused, CircleShape), contentAlignment = Alignment.Center) {
                Icon(icon, contentDescription = label, tint = tint, modifier = Modifier.size(21.dp))
            }
        }
    }
}

/** A season's poster (its own, else the show's) with the number of episodes left, or a check once all are watched. */
@Composable
private fun SeasonPoster(vm: AppViewModel, item: VodItem, i: SeriesInfo, s: Int, focus: FocusRequester?, onClick: () -> Unit) {
    val shape = RoundedCornerShape(10.dp)
    val eps = i.episodes[s].orEmpty()
    val jelly = vm.vodSource?.isJellyfin == true
    val left = if (jelly) eps.count { !vm.isJellyfinPlayed(it.id) } else null
    val name = i.seasonInfo[s]?.name?.takeIf { it.isNotBlank() } ?: if (s == 0) "Specials" else "Season $s"
    Column(Modifier.width(140.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Surface(
            onClick = onClick,
            modifier = Modifier.size(140.dp, 210.dp).then(if (focus != null) Modifier.focusRequester(focus) else Modifier),
            shape = ClickableSurfaceDefaults.shape(shape),
            colors = glassColors(AppColors.Card),
            border = glassBorder(shape),
            scale = ClickableSurfaceDefaults.scale(focusedScale = 1.06f),
        ) {
            Box(Modifier.fillMaxSize()) {
                val url = i.seasonInfo[s]?.poster ?: item.poster
                if (url != null) {
                    val ctx = LocalContext.current
                    val req = remember(url) { ImageRequest.Builder(ctx).data(url).size(280, 420).crossfade(true).build() }
                    AsyncImage(model = req, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                } else {
                    Text(name, fontSize = 16.sp, color = AppColors.TextDim, modifier = Modifier.align(Alignment.Center))
                }
                when {
                    left == 0 && eps.isNotEmpty() -> CheckBadge(Modifier.align(Alignment.TopEnd).padding(7.dp))
                    left != null -> CountBadge("$left", Modifier.align(Alignment.TopEnd).padding(7.dp))
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        Text(name, fontSize = 15.sp, color = AppColors.Text, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun CheckBadge(modifier: Modifier = Modifier) {
    Box(
        modifier.size(26.dp).clip(CircleShape).background(AppColors.Accent),
        contentAlignment = Alignment.Center,
    ) {
        Icon(PlayerIcons.Done, contentDescription = "Watched", tint = Color.Black, modifier = Modifier.size(16.dp))
    }
}

@Composable
private fun CountBadge(text: String, modifier: Modifier = Modifier) {
    Box(
        modifier.clip(RoundedCornerShape(6.dp)).background(Color.Black.copy(alpha = 0.65f)).padding(horizontal = 7.dp, vertical = 2.dp),
    ) {
        Text(text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
    }
}

/** A cast member: round photo (or initials), name, character. */
@Composable
private fun PersonCard(p: Person) {
    var focused by remember { mutableStateOf(false) }
    Column(Modifier.width(112.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        // Focusable only so the remote can scroll along the row.
        Surface(
            onClick = {},
            modifier = Modifier.size(96.dp).onFocusChanged { focused = it.isFocused },
            shape = ClickableSurfaceDefaults.shape(CircleShape),
            colors = glassColors(AppColors.Card),
            border = glassBorder(CircleShape),
            scale = ClickableSurfaceDefaults.scale(focusedScale = 1.08f),
        ) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                val initials = p.name.split(" ").filter { it.isNotEmpty() }.take(2).joinToString("") { it.take(1) }
                Text(initials, fontSize = 24.sp, color = AppColors.TextDim)
                p.image?.let { url ->
                    val ctx = LocalContext.current
                    val req = remember(url) { ImageRequest.Builder(ctx).data(url).size(192, 192).crossfade(true).build() }
                    AsyncImage(model = req, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        Text(p.name, fontSize = 13.sp, color = AppColors.Text, maxLines = 1, overflow = TextOverflow.Ellipsis)
        p.role?.let { Text(it, fontSize = 12.sp, color = AppColors.TextDim, maxLines = 1, overflow = TextOverflow.Ellipsis) }
    }
}

// ---- A movie's page (the same look, without seasons; Alex, Dec 2026) ----------------------------

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun MoviePage(vm: AppViewModel, item: VodItem) {
    var info by remember(item.key) { mutableStateOf<MovieInfo?>(null) }
    var error by remember(item.key) { mutableStateOf<String?>(null) }
    var similar by remember(item.key) { mutableStateOf<List<VodItem>>(emptyList()) }
    /** The plain name only stands in on a slow load, so it isn't swapped for the title art on a quick one. */
    var slow by remember(item.key) { mutableStateOf(false) }
    val listState = remember(item.key) { LazyListState() }
    LaunchedEffect(item.key) {
        delay(600)
        slow = true
    }
    LaunchedEffect(item.key) {
        try {
            info = vm.movieInfo(item)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // The movie can still play without its details.
            error = vm.vodErrorText(e)
            info = MovieInfo(item.itemId, item.name, null, null, null, null, null, item.rating, null, item.ext)
        }
        similar = vm.similarTitles(item)
    }
    val endPad = if (vm.miniPlayerShowing) (MINI_PLAYER_WIDTH + MINI_PLAYER_MARGIN + 20).dp else 48.dp
    Box(Modifier.fillMaxSize().background(AppColors.Bg)) {
        val i = info
        if (i == null) {
            if (slow) {
                Column(Modifier.padding(start = 56.dp, top = 48.dp)) {
                    TitleArt(null, item.name, 90.dp)
                    Spacer(Modifier.height(16.dp))
                    DimText("Loading…", size = 16)
                }
            }
            return@Box
        }
        Backdrop(i.backdrop ?: item.poster)
        val playFocus = remember(item.key) { FocusRequester() }
        val scope = rememberCoroutineScope()
        LaunchedEffect(i) {
            delay(100)
            runCatching { playFocus.requestFocus() }
        }
        CompositionLocalProvider(LocalBringIntoViewSpec provides MinimalScroll) {
            LazyColumn(
                state = listState,
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(top = 40.dp, bottom = 48.dp),
                verticalArrangement = Arrangement.spacedBy(26.dp),
            ) {
                item(key = "header") {
                    Column(Modifier.padding(start = 56.dp, end = endPad)) {
                        TitleArt(i.logo, i.name, 90.dp)
                        Spacer(Modifier.height(14.dp))
                        val facts = dotLine(
                            item.year?.toString(),
                            shortMinutes(i.durationSec),
                            i.officialRating,
                            (i.rating ?: item.rating)?.let { "★ %.1f".format(it) },
                        )
                        if (facts.isNotEmpty()) Text(facts, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = AppColors.Text)
                        i.genre?.let { Text(it, fontSize = 15.sp, color = AppColors.TextDim, modifier = Modifier.padding(top = 2.dp)) }
                        i.plot?.let {
                            // Two lines more than a show's: there is no Seasons row to leave room for.
                            Text(
                                it, fontSize = 15.sp, lineHeight = 22.sp, color = AppColors.Text, maxLines = 5, overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.padding(top = 14.dp).widthIn(max = 640.dp),
                            )
                        }
                        error?.let { DimText("Couldn't load the details: $it", Modifier.padding(top = 14.dp)) }
                        Spacer(Modifier.height(20.dp))
                        // Back on the buttons: scroll all the way up so the logo and summary show again.
                        Box(Modifier.onFocusChanged { if (it.hasFocus) scope.launch { listState.animateScrollToItem(0) } }) {
                            MovieButtons(vm, item, i, playFocus)
                        }
                    }
                }
                if (i.people.isNotEmpty()) item(key = "people") { PeopleRow(i.people, endPad) }
                if (similar.isNotEmpty()) item(key = "similar") { SimilarRow(vm, similar, endPad) }
            }
        }
    }
}

/** Play / Resume, then round buttons: Start over, and on Jellyfin Watched, Favorite and Download. */
@Composable
private fun MovieButtons(vm: AppViewModel, item: VodItem, i: MovieInfo, playFocus: FocusRequester) {
    // The extension the details give wins over the list's (some lists leave it out).
    val ch = remember(item.key, i.ext) { vm.vodChannel(if (i.ext != null) item.copy(ext = i.ext) else item, null) }
    val resume = ch?.let { vm.vodResumes[it.streamId] }
    val canResume = ch != null && vm.vodStartMs(ch) > 0
    val hint = remember { Hint() }
    Column {
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
            WatchButton(
                if (canResume && resume != null) "Resume from ${clockTime(resume.positionMs)}" else "Play",
                onClick = { ch?.let { vm.playVod(listOf(it), 0) } },
                modifier = Modifier.focusRequester(playFocus),
            )
            if (canResume) RoundButton(PlayerIcons.Restart, "Start over", hint) { ch?.let { vm.playVod(listOf(it), 0, fromStart = true) } }
            if (vm.vodSource?.isJellyfin == true) {
                val watched = vm.isJellyfinPlayed(item.itemId)
                RoundButton(
                    if (watched) PlayerIcons.Done else PlayerIcons.Eye,
                    if (watched) "Watched" else "Mark watched",
                    hint,
                    tint = if (watched) AppColors.Highlight else AppColors.Text,
                ) { vm.setJellyfinPlayed(item.itemId, !watched) }
                val fav = vm.isJellyfinFavorite(item.itemId)
                RoundButton(
                    if (fav) PlayerIcons.HeartFilled else PlayerIcons.Heart,
                    if (fav) "Favorite" else "Add to favorites",
                    hint,
                    tint = if (fav) AppColors.Danger else AppColors.Text,
                ) { vm.setJellyfinFavorite(item, !fav) }
                DownloadRound(vm, item, null, hint)
            }
            HintText(hint)
        }
        if (canResume && resume != null) {
            Spacer(Modifier.height(14.dp))
            ProgressLine(resume.fraction, Modifier.width(320.dp))
        }
    }
}

// ---- A season's page -----------------------------------------------------------------------------

private val EP_W = 264.dp
private val EP_H = 148.dp

@Composable
private fun SeasonPage(
    vm: AppViewModel,
    item: VodItem,
    i: SeriesInfo,
    season: Int,
    endPad: Dp,
    focusEpisodes: Boolean,
    onSeason: (Int) -> Unit,
) {
    val jelly = vm.vodSource?.isJellyfin == true
    val eps = remember(i, season) { i.episodes[season].orEmpty().distinctBy { it.id } }
    val queue = remember(eps) { eps.mapNotNull { vm.vodChannel(item, it) } }
    // Start on the episode to resume, else the first one not watched, else the first.
    val start = remember(i, season) {
        val resumeId = vm.lastEpisode(item)?.episode?.id
        eps.indexOfFirst { it.id == resumeId }.takeIf { it >= 0 }
            ?: (if (jelly) eps.indexOfFirst { !vm.isJellyfinPlayed(it.id) }.takeIf { it >= 0 } else null)
            ?: 0
    }
    // The focused episode lives in a State read only by the details and buttons, so moving along the
    // row doesn't redraw the whole page (same rule as the guide).
    val current = remember(i, season) { mutableStateOf(start) }
    val rowState = remember(i, season) { LazyListState(firstVisibleItemIndex = (start - 1).coerceAtLeast(0)) }
    val epFocus = remember(i, season) { eps.map { FocusRequester() } }
    val tabFocus = remember(i) { i.seasons.associateWith { FocusRequester() } }
    LaunchedEffect(i, season) {
        if (!focusEpisodes) return@LaunchedEffect
        delay(120)
        runCatching { epFocus.getOrNull(start)?.requestFocus() }
    }
    Column(Modifier.fillMaxSize().padding(top = 16.dp, bottom = 14.dp)) {
        SeasonTabs(i, season, tabFocus, Modifier.padding(start = 48.dp, end = endPad), onSeason)
        Spacer(Modifier.height(8.dp))
        Column(Modifier.padding(start = 56.dp, end = endPad).weight(1f)) {
            TitleArt(i.logo, i.name, 54.dp)
            Spacer(Modifier.height(8.dp))
            EpisodeDetails(vm, eps, current)
        }
        LazyRow(
            state = rowState,
            contentPadding = PaddingValues(start = 56.dp, end = endPad, top = 10.dp, bottom = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            itemsIndexed(eps, key = { _, e -> e.id }) { idx, e ->
                EpisodeCard(vm, i, e, jelly, epFocus[idx], onFocus = { current.value = idx }) { vm.playVod(queue, idx) }
            }
        }
        Spacer(Modifier.height(6.dp))
        EpisodeButtons(vm, item, eps, queue, current, jelly, seasonName(i, season), Modifier.padding(start = 56.dp))
    }
}

/** Season 1 · Season 2 ...: moving onto a tab opens that season. Coming up from the episodes lands on the open one. */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun SeasonTabs(i: SeriesInfo, season: Int, focus: Map<Int, FocusRequester>, modifier: Modifier, onSeason: (Int) -> Unit) {
    val listState = rememberLazyListState(initialFirstVisibleItemIndex = (i.seasons.indexOf(season) - 2).coerceAtLeast(0))
    LazyRow(
        state = listState,
        modifier = modifier
            .focusProperties { enter = { focus[season] ?: FocusRequester.Default } }
            .focusGroup(),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        items(i.seasons, key = { it }) { s ->
            val selected = s == season
            var focused by remember { mutableStateOf(false) }
            val shape = RoundedCornerShape(8.dp)
            Surface(
                onClick = { onSeason(s) },
                modifier = Modifier
                    .then(focus[s]?.let { Modifier.focusRequester(it) } ?: Modifier)
                    .onFocusChanged {
                        focused = it.isFocused
                        if (it.isFocused && !selected) onSeason(s)
                    },
                shape = ClickableSurfaceDefaults.shape(shape),
                colors = ClickableSurfaceDefaults.colors(
                    containerColor = Color.Transparent, contentColor = AppColors.Text,
                    focusedContainerColor = Color.White.copy(alpha = 0.12f), focusedContentColor = AppColors.Text,
                ),
                scale = ClickableSurfaceDefaults.scale(focusedScale = 1f),
            ) {
                Column(Modifier.padding(horizontal = 12.dp, vertical = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(
                        i.seasonInfo[s]?.name?.takeIf { it.isNotBlank() } ?: if (s == 0) "Specials" else "Season $s",
                        fontSize = 16.sp,
                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                        color = if (selected || focused) AppColors.Text else AppColors.TextDim,
                    )
                    Spacer(Modifier.height(4.dp))
                    Box(
                        Modifier.width(28.dp).height(3.dp).clip(RoundedCornerShape(2.dp))
                            .background(if (selected) AppColors.Accent else Color.Transparent)
                    )
                }
            }
        }
    }
}

/** Title, "S1 E1 • Dec 7, 2021 • 22m • Ends at 4:04 PM", file chips and summary of the focused episode. */
@Composable
private fun EpisodeDetails(vm: AppViewModel, eps: List<Episode>, current: MutableState<Int>) {
    val e = eps.getOrNull(current.value) ?: return
    Text(e.title, fontSize = 22.sp, fontWeight = FontWeight.SemiBold, color = AppColors.Text, maxLines = 1, overflow = TextOverflow.Ellipsis)
    Spacer(Modifier.height(4.dp))
    val r = vm.vodResumes["vod.e.${e.id}"]
    val leftSec = e.durationSec?.let { d -> if (r != null && !r.finished) (d - (r.positionMs / 1000).toInt()).coerceAtLeast(0) else d }
    val ends = leftSec?.takeIf { it > 0 }?.let {
        val fmt = java.text.DateFormat.getTimeInstance(java.text.DateFormat.SHORT)
        "Ends at " + fmt.format(java.util.Date(System.currentTimeMillis() + it * 1000L))
    }
    val left = if (r != null && !r.finished && leftSec != null) shortMinutes(leftSec)?.let { "$it left" } else null
    Text(
        dotLine(if (e.season == 0) "Special ${e.number}" else "S${e.season} E${e.number}", e.airDate, shortMinutes(e.durationSec), left, ends),
        fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = AppColors.Text, maxLines = 1,
    )
    val chips = e.videoTags + listOfNotNull(e.audio?.let { "♪ $it" }, e.subtitle?.let { "CC  $it" })
    if (chips.isNotEmpty()) {
        Spacer(Modifier.height(6.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            chips.forEach { c ->
                Text(
                    c, fontSize = 12.sp, fontWeight = FontWeight.Medium, color = AppColors.Text, maxLines = 1,
                    modifier = Modifier.clip(RoundedCornerShape(5.dp)).background(Color.White.copy(alpha = 0.14f))
                        .padding(horizontal = 8.dp, vertical = 3.dp),
                )
            }
        }
    }
    e.plot?.let {
        Spacer(Modifier.height(8.dp))
        Text(
            it, fontSize = 14.sp, lineHeight = 20.sp, color = AppColors.Text, maxLines = 3, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.widthIn(max = 640.dp),
        )
    }
}

/** A wide still: check once watched, "E1" in the corner, progress along the bottom. */
@Composable
private fun EpisodeCard(
    vm: AppViewModel,
    i: SeriesInfo,
    e: Episode,
    jelly: Boolean,
    focus: FocusRequester,
    onFocus: () -> Unit,
    onClick: () -> Unit,
) {
    val shape = RoundedCornerShape(10.dp)
    val r = vm.vodResumes["vod.e.${e.id}"]
    val watched = jelly && vm.isJellyfinPlayed(e.id)
    val dl = if (jelly) DownloadCenter.records.firstOrNull { it.playlistId == vm.vodSource?.id && it.itemId == e.id } else null
    Surface(
        onClick = onClick,
        modifier = Modifier.size(EP_W, EP_H).focusRequester(focus).onFocusChanged { if (it.isFocused) onFocus() },
        shape = ClickableSurfaceDefaults.shape(shape),
        colors = glassColors(AppColors.Card),
        border = ClickableSurfaceDefaults.border(
            focusedBorder = androidx.tv.material3.Border(BorderStroke(3.dp, AppColors.Accent), shape = shape),
        ),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.05f),
    ) {
        Box(Modifier.fillMaxSize()) {
            Text(
                if (e.season == 0) "Special ${e.number}" else "Episode ${e.number}",
                fontSize = 15.sp, color = AppColors.TextDim, modifier = Modifier.align(Alignment.Center),
            )
            (e.image ?: i.backdrop)?.let { url ->
                val ctx = LocalContext.current
                val req = remember(url) { ImageRequest.Builder(ctx).data(url).size(400, 225).crossfade(true).build() }
                AsyncImage(model = req, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
            }
            Row(
                Modifier.align(Alignment.TopEnd).padding(7.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (dl?.state == DownloadState.DONE) CountBadge("↓")
                if (watched) CheckBadge()
                CountBadge("E${e.number}")
            }
            if (r != null && !r.finished && !watched) {
                Box(
                    Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(horizontal = 10.dp, vertical = 8.dp)
                        .height(4.dp).clip(RoundedCornerShape(2.dp)).background(Color.White.copy(alpha = 0.3f))
                ) {
                    Box(Modifier.fillMaxHeight().fillMaxWidth(r.fraction.coerceIn(0f, 1f)).background(AppColors.Accent))
                }
            }
        }
    }
}

/** Buttons for the focused episode: Play (resume), Start over, Watched, Favorite, Download. */
@Composable
private fun EpisodeButtons(
    vm: AppViewModel,
    item: VodItem,
    eps: List<Episode>,
    queue: List<Channel>,
    current: MutableState<Int>,
    jelly: Boolean,
    seasonName: String,
    modifier: Modifier,
) {
    val idx = current.value
    val e = eps.getOrNull(idx) ?: return
    val ch = queue.getOrNull(idx)
    val canResume = ch != null && vm.vodStartMs(ch) > 0
    val hint = remember { Hint() }
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        RoundButton(PlayerIcons.Play, if (canResume) "Resume" else "Play", hint) { vm.playVod(queue, idx) }
        if (canResume) RoundButton(PlayerIcons.Restart, "Start over", hint) { vm.playVod(queue, idx, fromStart = true) }
        if (jelly) {
            val watched = vm.isJellyfinPlayed(e.id)
            RoundButton(
                if (watched) PlayerIcons.Done else PlayerIcons.Eye,
                if (watched) "Watched" else "Mark watched",
                hint,
                tint = if (watched) AppColors.Highlight else AppColors.Text,
            ) { vm.setJellyfinPlayed(e.id, !watched) }
            val fav = vm.isJellyfinFavorite(e.id)
            RoundButton(
                if (fav) PlayerIcons.HeartFilled else PlayerIcons.Heart,
                if (fav) "Favorite episode" else "Favorite this episode",
                hint,
                tint = if (fav) AppColors.Danger else AppColors.Text,
            ) { vm.setJellyfinItemFavorite(e.id, !fav) }
            DownloadRound(vm, item, e, hint)
            // The whole season at once (kids' tablets in the car).
            val ids = remember(eps) { eps.map { it.id }.toSet() }
            val mine = DownloadCenter.records.filter { it.playlistId == vm.vodSource?.id && it.itemId in ids }
            val done = mine.count { it.state == DownloadState.DONE }
            val all = eps.isNotEmpty() && mine.size >= eps.size
            RoundButton(
                if (all && done == mine.size) PlayerIcons.Done else PlayerIcons.DownloadSeason,
                when {
                    all && done == mine.size -> "$seasonName downloaded"
                    all -> "$seasonName: $done of ${eps.size} downloaded"
                    mine.isNotEmpty() -> "Download the rest of $seasonName ($done of ${eps.size} downloaded)"
                    else -> "Download all of $seasonName (${eps.size} episode${if (eps.size == 1) "" else "s"})"
                },
                hint,
                tint = if (all) AppColors.Accent else AppColors.Text,
            ) {
                if (all) { vm.vodDetail = null; vm.section = Section.DOWNLOADS }
                else vm.seasonDownloadTarget = AppViewModel.SeasonTarget(item, eps.firstOrNull()?.season ?: 0, seasonName, eps)
            }
        }
        HintText(hint)
    }
}
