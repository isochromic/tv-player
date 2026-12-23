package io.github.isochromic.tv.ui

import androidx.compose.animation.Crossfade
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.gestures.BringIntoViewSpec
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.runtime.CompositionLocalProvider
import kotlin.math.abs
import androidx.compose.foundation.background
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
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.BiasAlignment
import androidx.compose.foundation.layout.offset
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Border
import androidx.tv.material3.ClickableSurfaceDefaults
import androidx.tv.material3.Icon
import androidx.tv.material3.Surface
import androidx.tv.material3.Text
import coil.compose.AsyncImage
import coil.request.ImageRequest
import androidx.compose.ui.platform.LocalContext
import io.github.isochromic.tv.data.VodKind
import io.github.isochromic.tv.AppViewModel
import io.github.isochromic.tv.data.Channel
import io.github.isochromic.tv.data.FeaturedItem
import io.github.isochromic.tv.data.FeaturedKind
import io.github.isochromic.tv.data.FeaturedSettings
import io.github.isochromic.tv.data.FeaturedStyle
import io.github.isochromic.tv.data.Game
import io.github.isochromic.tv.data.GameState
import io.github.isochromic.tv.data.Program
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

// Home: the featured slider on top (Settings > Home > Featured: Spotlight or Compact, Sports or Live TV),
// then the games row, Recently watched and Favorites. Same layout and choices as the iPhone app,
// adapted for the remote: ◀ ▶ on the Watch button moves between slides.

private val SlideBg = Color(0xFF10131F)
private val ChannelGlow = Color(0xFF5A78FF)
private val VodGlow = Color(0xFFB48CFF)
private val SPOTLIGHT_HEIGHT = 300.dp
private val COMPACT_HEIGHT = 186.dp
private val COMPACT_WIDTH = 560.dp

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun HomeScreen(vm: AppViewModel) {
    // Scores stay fresh while Home is open (the Sports screen runs the same loop while it's open instead).
    LaunchedEffect(Unit) {
        while (true) {
            vm.refreshSports()
            delay(if (vm.anyLive) 30_000 else 120_000)
        }
    }
    // Live TV slides: ask the guide about the candidates so "on now" is known (max 4 requests at once).
    val livePool by remember {
        derivedStateOf {
            if (vm.featured.enabled && FeaturedKind.LIVE in vm.featuredKindsInUse) vm.featuredChannelPool() else emptyList()
        }
    }
    LaunchedEffect(livePool.map { it.key }) {
        livePool.forEach { ch -> launch { vm.ensureEpg(ch) } }
    }
    val items by remember { derivedStateOf { vm.featuredItems() } }
    // Movies/Shows slides read the saved catalog a few seconds after Home opens, so live channels and
    // scores come first. Never the network, never a sync.
    val vodKinds = if (vm.featured.enabled) vm.featuredKindsInUse.mapNotNull { it.vodKind } else emptyList()
    LaunchedEffect(vodKinds, vm.vodSource?.id) {
        if (vodKinds.isEmpty()) return@LaunchedEffect
        delay(3_000)
        vodKinds.forEach { vm.loadTopForHome(it) }
    }
    val actions = remember(vm) { FeaturedActions(vm) }

    // Tablet menu: Home starts beside the always-open menu (MainScreen pads it), so no room for icons here.
    val startPad = if (vm.tabletMenu) 28.dp else SIDEBAR_COLLAPSED + 28.dp
    // Rows stop short of the small player window on the right, like the other screens.
    val endPad = if (vm.miniPlayerShowing) (MINI_PLAYER_WIDTH + MINI_PLAYER_MARGIN + 20).dp else 40.dp
    val (gamesTitle, homeGames) = vm.homeGames()
    val recents = remember(vm.recents, vm.channelIndex) { vm.recentChannels() }
    val favorites = remember(vm.favorites, vm.channelIndex) { vm.favoriteChannels() }

    val listState = rememberLazyListState()
    // Coming back up to the slider scrolls Home to the very top, so the "Home" title shows again.
    // Done a moment after focus lands: the focus change's own scroll (just enough to show the card)
    // runs first and would otherwise cut this one off, which left Compact stuck below the title.
    var featuredFocused by remember { mutableStateOf(false) }
    LaunchedEffect(featuredFocused) {
        if (!featuredFocused) return@LaunchedEffect
        delay(150)
        if (listState.firstVisibleItemIndex != 0 || listState.firstVisibleItemScrollOffset != 0) listState.animateScrollToItem(0)
    }
    // TVs scroll the focused item up to a third of the screen by default, which cut the slider's top off.
    // Home scrolls only as far as needed, and all the way up whenever the slider takes focus.
    CompositionLocalProvider(LocalBringIntoViewSpec provides MinimalScroll) {
    LazyColumn(
        state = listState,
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(bottom = 40.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        item(key = "featured") {
            Box(Modifier.onFocusChanged { featuredFocused = it.hasFocus }) {
            when {
                !vm.featured.enabled -> Box(Modifier.padding(start = startPad, top = 32.dp)) { ScreenTitle("Home") }
                vm.featured.style == FeaturedStyle.SPOTLIGHT ->
                    FeaturedSpotlight(vm, items, actions, startPad, endPad)
                else -> Column(Modifier.padding(start = startPad, top = 32.dp)) {
                    ScreenTitle("Home")
                    FeaturedCompact(vm, items, actions, endPad)
                }
            }
            }
        }

        item(key = "games") {
            Column(Modifier.padding(start = startPad, end = endPad)) {
                SectionBlock(gamesTitle) {
                    when {
                        homeGames.isNotEmpty() -> LazyRow(
                            horizontalArrangement = Arrangement.spacedBy(16.dp),
                            contentPadding = PaddingValues(vertical = 12.dp, horizontal = 12.dp),
                        ) {
                            itemsIndexed(homeGames, key = { _, g -> g.league.name + g.id }) { _, g -> GameCard(g, vm) }
                        }
                        vm.sportsUpdatedMs == 0L || vm.sportsLoading && vm.games.isEmpty() -> DimText("Loading scores…")
                        else -> DimText(vm.sportsError ?: "No games right now.")
                    }
                }
            }
        }

        if (vm.playlists.isEmpty()) {
            item(key = "start") {
                Column(Modifier.padding(start = startPad, end = endPad)) {
                    SectionBlock("Get started") {
                        DimText("Add an Xtream login or an M3U playlist link, or send them from Kroma on your iPhone.")
                        Spacer(Modifier.height(12.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            TvButton("Import from phone", onClick = { vm.openPhoneImport() })
                            TvButton("Add playlist", onClick = { vm.showAddPlaylist = true })
                        }
                    }
                }
            }
        } else {
            if (vm.vodSource != null) item(key = "continue") {
                LaunchedEffect(vm.vodSource?.id) {
                    delay(2_000)
                    vm.loadContinueForHome()
                }
                val list = remember(vm.vodResumes, vm.jfResume) { vm.homeContinue() }
                if (list.isNotEmpty()) ContinueSection(vm, list, vm.vodSource?.isJellyfin == true, startPad, endPad)
            }
            item(key = "recents") {
                ChannelSection(vm, "Recently watched", recents, "Channels you watch show up here so you can jump back in.", startPad, endPad)
            }
            item(key = "favorites") {
                ChannelSection(vm, "Favorites", favorites, "On any channel, hold OK to add it to your favorites.", startPad, endPad)
            }
        }
    }
    }
}

/** Scrolls just enough to show the focused item (the phone behavior), instead of the TV's pivot. */
@OptIn(ExperimentalFoundationApi::class)
internal val MinimalScroll = object : BringIntoViewSpec {
    override fun calculateScrollDistance(offset: Float, size: Float, containerSize: Float): Float {
        // A little room at the edges, so a focused card's grown size and outline stay on screen.
        val margin = minOf(48f, containerSize / 10)
        val leading = offset - margin
        val trailing = offset + size + margin
        return when {
            leading >= 0 && trailing <= containerSize -> 0f
            leading < 0 && trailing > containerSize -> 0f
            abs(leading) < abs(trailing - containerSize) -> leading
            else -> trailing - containerSize
        }
    }
}

/** What OK on a slide does. */
private class FeaturedActions(val vm: AppViewModel) {
    fun watch(item: FeaturedItem, queue: List<Channel>) {
        when (item) {
            is FeaturedItem.GameSlide -> {
                val chs = vm.matchesFor(item.game)
                if (chs.isNotEmpty()) vm.play(chs, 0) else vm.gameDetail = item.game
            }
            is FeaturedItem.ChannelSlide -> {
                val q = queue.ifEmpty { listOf(item.channel) }
                vm.play(q, q.indexOfFirst { it.key == item.channel.key }.coerceAtLeast(0))
            }
            is FeaturedItem.VodSlide -> {
                // Movies start right away (from where you stopped); shows open their page.
                val ch = if (item.item.kind == VodKind.MOVIES) vm.vodChannel(item.item, null) else null
                if (ch != null) vm.playVod(listOf(ch), 0) else details(item)
            }
        }
    }

    /** Games that have channels, and movies, get a second button for their page. */
    fun hasDetails(item: FeaturedItem?) = when (item) {
        is FeaturedItem.GameSlide -> vm.matchesFor(item.game).isNotEmpty()
        is FeaturedItem.VodSlide -> item.item.kind == VodKind.MOVIES
        else -> false
    }

    fun details(item: FeaturedItem) {
        when (item) {
            is FeaturedItem.GameSlide -> vm.gameDetail = item.game
            is FeaturedItem.VodSlide -> {
                vm.vodFocusKey = null
                vm.vodDetail = item.item
            }
            else -> Unit
        }
    }

    fun detailsTitle(item: FeaturedItem?): String = if (item is FeaturedItem.VodSlide) "Details" else "Game details"

    fun watchTitle(item: FeaturedItem): String = when (item) {
        is FeaturedItem.GameSlide -> {
            val g = item.game
            when {
                vm.matchesFor(g).isEmpty() -> "Game details"
                g.networks.firstOrNull()?.isNotEmpty() == true -> "Watch on ${g.networks.first()}"
                else -> "Watch"
            }
        }
        is FeaturedItem.ChannelSlide -> "Watch"
        is FeaturedItem.VodSlide -> if (item.item.kind == VodKind.MOVIES) "Play" else "Open show"
    }
}

private fun channelQueue(items: List<FeaturedItem>) =
    items.mapNotNull { (it as? FeaturedItem.ChannelSlide)?.channel }

// ---- Spotlight -------------------------------------------------------------------------------

/** Full-width slides whose picture fills the whole slide; no "Home" title (owner's pick, "option 4"),
 *  a kind chip (SPORTS, LIVE TV, MOVIES, SHOWS) leads the text instead. ◀ ▶ on the buttons move between slides. */
@Composable
private fun FeaturedSpotlight(
    vm: AppViewModel,
    items: List<FeaturedItem>,
    actions: FeaturedActions,
    startPad: Dp,
    endPad: Dp,
) {
    var currentId by remember { mutableStateOf<String?>(null) }
    // Any press on the slider restarts the wait before it moves on by itself.
    var touched by remember { mutableIntStateOf(0) }
    val ids = items.map { it.id }
    val index = ids.indexOf(currentId).coerceAtLeast(0)
    val item = items.getOrNull(index)
    val queue = channelQueue(items)
    val watchFocus = remember { FocusRequester() }
    var watchFocused by remember { mutableStateOf(false) }
    var detailsFocused by remember { mutableStateOf(false) }
    val details = actions.hasDetails(item)

    fun go(to: Int) {
        currentId = ids[to]
        touched++
    }

    LaunchedEffect(index, ids, vm.featured.autoAdvance, touched) {
        if (!vm.featured.autoAdvance || ids.size < 2) return@LaunchedEffect
        delay(FeaturedSettings.ADVANCE_MS)
        val next = (index + 1) % ids.size
        // The details button goes away on slides without one: keep the highlight on Watch.
        if (detailsFocused && !actions.hasDetails(items[next])) runCatching { watchFocus.requestFocus() }
        currentId = ids[next]
    }

    Box(Modifier.fillMaxWidth().height(SPOTLIGHT_HEIGHT)) {
        // Keyed by the slide's id, so a score change doesn't fade the whole slide.
        Crossfade(targetState = item?.id, animationSpec = tween(600), label = "slide") { id ->
            val shown = items.firstOrNull { it.id == id }
            if (shown == null) EmptyArt() else SpotlightArt(vm, shown)
        }
        // Keeps the text readable on any picture.
        Box(
            Modifier.fillMaxSize().background(
                Brush.verticalGradient(
                    0f to AppColors.Bg.copy(alpha = 0.45f),
                    0.28f to Color.Transparent,
                    0.55f to AppColors.Bg.copy(alpha = 0.35f),
                    0.84f to AppColors.Bg.copy(alpha = 0.92f),
                    1f to AppColors.Bg,
                )
            )
        )
        Box(
            Modifier.fillMaxSize().background(
                Brush.horizontalGradient(0f to AppColors.Bg.copy(alpha = 0.7f), 0.5f to Color.Transparent)
            )
        )

        Column(
            Modifier
                .align(Alignment.BottomStart)
                .padding(start = startPad, bottom = 16.dp)
                .width(560.dp)
        ) {
            if (item == null) {
                EmptyText(vm)
            } else {
                Crossfade(targetState = item.id, animationSpec = tween(400), label = "text") { id ->
                    items.firstOrNull { it.id == id }?.let { SlideText(vm, it, big = true) }
                }
                Spacer(Modifier.height(14.dp))
                Row(
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    modifier = Modifier.onPreviewKeyEvent { e ->
                        if (e.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                        touched++
                        when (e.key) {
                            // ◀ on Watch: previous slide (on the first one it goes to the menu as usual).
                            Key.DirectionLeft -> if (watchFocused && index > 0) {
                                go(index - 1); true
                            } else false
                            // ▶ on the last button: next slide, back round to the first after the last.
                            Key.DirectionRight -> if (ids.size > 1 && (detailsFocused || (watchFocused && !details))) {
                                go((index + 1) % ids.size)
                                runCatching { watchFocus.requestFocus() }
                                true
                            } else false
                            else -> false
                        }
                    },
                ) {
                    WatchButton(
                        actions.watchTitle(item),
                        onClick = { actions.watch(item, queue) },
                        modifier = Modifier
                            .focusRequester(watchFocus)
                            .onFocusChanged { watchFocused = it.isFocused },
                    )
                    if (details) {
                        TvButton(
                            actions.detailsTitle(item),
                            onClick = { actions.details(item) },
                            modifier = Modifier.onFocusChanged { detailsFocused = it.isFocused },
                        )
                    }
                }
            }
        }
        SliderDots(
            count = ids.size,
            index = index,
            modifier = Modifier.align(Alignment.BottomEnd).padding(end = endPad, bottom = 30.dp),
        )
    }
}

// ---- Compact ---------------------------------------------------------------------------------

/** Smaller cards in a row, the next one peeking in. OK watches; hold OK on a game for its page. */
@Composable
private fun FeaturedCompact(
    vm: AppViewModel,
    items: List<FeaturedItem>,
    actions: FeaturedActions,
    endPad: Dp,
) {
    val listState = rememberLazyListState()
    var autoIndex by remember { mutableIntStateOf(0) }
    var focusedIndex by remember { mutableIntStateOf(-1) }
    val index = (if (focusedIndex >= 0) focusedIndex else autoIndex).coerceIn(0, maxOf(0, items.size - 1))
    val queue = channelQueue(items)

    // Moves on by itself only while you're not on the cards (it would pull the row out from under you).
    LaunchedEffect(autoIndex, items.size, focusedIndex >= 0, vm.featured.autoAdvance) {
        if (!vm.featured.autoAdvance || items.size < 2 || focusedIndex >= 0) return@LaunchedEffect
        delay(FeaturedSettings.ADVANCE_MS)
        val next = (autoIndex + 1) % items.size
        autoIndex = next
        listState.animateScrollToItem(next)
    }

    Column(Modifier.fillMaxWidth()) {
        Row(Modifier.padding(end = endPad), verticalAlignment = Alignment.CenterVertically) {
            Text(
                "FEATURED · ${vm.featuredKindsTitle.uppercase()}",
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = AppColors.TextDim,
            )
            Spacer(Modifier.weight(1f))
            if (items.any { actions.hasDetails(it) }) {
                DimText("Hold OK for game details", size = 13)
                Spacer(Modifier.width(16.dp))
            }
            if (items.size > 1) DimText("${index + 1} of ${items.size}", size = 13)
        }
        if (items.isEmpty()) {
            Box(Modifier.fillMaxWidth().height(COMPACT_HEIGHT).padding(end = endPad), contentAlignment = Alignment.CenterStart) {
                EmptyText(vm)
            }
        } else {
            LazyRow(
                state = listState,
                horizontalArrangement = Arrangement.spacedBy(16.dp),
                contentPadding = PaddingValues(start = 8.dp, end = endPad, top = 12.dp, bottom = 10.dp),
            ) {
                itemsIndexed(items, key = { _, it -> it.id }) { i, item ->
                    CompactCard(
                        vm, item, actions,
                        onWatch = { actions.watch(item, queue) },
                        modifier = Modifier.onFocusChanged {
                            if (it.isFocused) focusedIndex = i
                            else if (focusedIndex == i) { focusedIndex = -1; autoIndex = i }
                        },
                    )
                }
            }
            SliderDots(items.size, index, Modifier.fillMaxWidth().padding(end = endPad), center = true)
        }
    }
}

@Composable
private fun CompactCard(
    vm: AppViewModel,
    item: FeaturedItem,
    actions: FeaturedActions,
    onWatch: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val shape = RoundedCornerShape(20.dp)
    var focused by remember { mutableStateOf(false) }
    Surface(
        onClick = onWatch,
        onLongClick = if (item is FeaturedItem.GameSlide || item is FeaturedItem.VodSlide) ({ actions.details(item) }) else null,
        modifier = modifier
            .width(COMPACT_WIDTH)
            .height(COMPACT_HEIGHT)
            .onFocusChanged { focused = it.isFocused },
        shape = ClickableSurfaceDefaults.shape(shape),
        colors = ClickableSurfaceDefaults.colors(
            containerColor = SlideBg,
            contentColor = AppColors.Text,
            focusedContainerColor = SlideBg,
            focusedContentColor = AppColors.Text,
            pressedContainerColor = SlideBg,
            pressedContentColor = AppColors.Text,
        ),
        border = ClickableSurfaceDefaults.border(
            border = Border(BorderStroke(1.dp, Color.White.copy(alpha = 0.14f)), shape = shape),
            focusedBorder = Border(BorderStroke(2.dp, AppColors.Accent), shape = shape),
            pressedBorder = Border(BorderStroke(2.dp, AppColors.Accent), shape = shape),
        ),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.03f),
    ) {
        Box(Modifier.fillMaxSize()) {
            SlideArt(vm, item, big = false, logoEnd = 18.dp)
            Box(
                Modifier.fillMaxSize().background(
                    Brush.horizontalGradient(listOf(AppColors.Bg.copy(alpha = 0.85f), AppColors.Bg.copy(alpha = 0.3f)))
                )
            )
            Row(
                Modifier.align(Alignment.BottomStart).fillMaxWidth().padding(16.dp),
                verticalAlignment = Alignment.Bottom,
            ) {
                Box(Modifier.weight(1f)) { SlideText(vm, item, big = false) }
                Spacer(Modifier.width(12.dp))
                Box(
                    Modifier
                        .size(44.dp)
                        .clip(CircleShape)
                        .background(AppColors.Accent)
                        .then(if (focused) Modifier.background(Color.White.copy(alpha = 0.15f)) else Modifier),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(OrkaIcons.PlayFilled, contentDescription = actions.watchTitle(item), tint = Color.Black, modifier = Modifier.size(18.dp))
                }
            }
        }
    }
}

// ---- Shared pieces ---------------------------------------------------------------------------

/** What fills a whole Spotlight slide: the movie's or show's wide picture (else its poster), the two
 *  teams' colors with big logos, or the channel's logo on a color glow. Same as the iPhone. */
@Composable
private fun SpotlightArt(vm: AppViewModel, item: FeaturedItem) {
    when (item) {
        is FeaturedItem.VodSlide -> {
            val v = item.item
            LaunchedEffect(v.key) { vm.loadBackdrop(v) }
            val wide = vm.vodBackdrops[v.key]
            val ctx = LocalContext.current
            // Decoded at most 1280×720 (the 2GB onn); the poster stands in, softened, until the wide one is known.
            val req = remember(wide, v.poster) {
                val url = wide?.takeIf { it.isNotEmpty() } ?: v.poster
                ImageRequest.Builder(ctx).data(url).size(if (wide.isNullOrEmpty()) 480 else 1280, 720).crossfade(true).build()
            }
            Box(Modifier.fillMaxSize().background(SlideBg)) {
                AsyncImage(
                    model = req,
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    alignment = if (wide.isNullOrEmpty()) Alignment.TopCenter else Alignment.Center,
                    modifier = Modifier.fillMaxSize().then(if (wide == null) Modifier.blur(24.dp) else Modifier),
                )
            }
        }
        is FeaturedItem.GameSlide -> {
            val g = item.game
            val away = teamColor(g.away.team.color) ?: AppColors.Accent.copy(alpha = 0.55f)
            val home = teamColor(g.home.team.color) ?: AppColors.Highlight.copy(alpha = 0.55f)
            Box(
                Modifier.fillMaxSize().drawBehind {
                    drawRect(
                        Brush.linearGradient(
                            0f to away, 0.496f to away, 0.504f to home, 1f to home,
                            start = Offset(0f, size.height * 0.1f),
                            end = Offset(size.width, size.height * 0.9f),
                        )
                    )
                }
            ) {
                Box(Modifier.align(Alignment.CenterStart).offset(x = (-60).dp).alpha(0.4f)) { TeamLogo(g.away.team.logo, 260.dp) }
                Box(Modifier.align(Alignment.CenterEnd).offset(x = 60.dp).alpha(0.4f)) { TeamLogo(g.home.team.logo, 260.dp) }
            }
        }
        is FeaturedItem.ChannelSlide -> {
            val c = item.channel
            val accent = AppColors.Accent
            Box(
                Modifier.fillMaxSize().drawBehind {
                    drawRect(Color(0xFF141A33))
                    drawRect(Brush.radialGradient(listOf(ChannelGlow.copy(alpha = 0.75f), Color.Transparent),
                        center = Offset(size.width * 0.62f, size.height * 0.4f), radius = size.width * 0.35f))
                    drawRect(Brush.radialGradient(listOf(accent.copy(alpha = 0.35f), Color.Transparent),
                        center = Offset(size.width * 0.1f, size.height * 0.1f), radius = size.width * 0.3f))
                }
            ) {
                Box(
                    Modifier
                        .align(BiasAlignment(0.25f, -0.35f))
                        .size(240.dp, 150.dp)
                        .clip(RoundedCornerShape(30.dp))
                        .background(Color.White.copy(alpha = 0.10f)),
                    contentAlignment = Alignment.Center,
                ) {
                    if (c.logo != null) {
                        AsyncImage(model = c.logo, contentDescription = null, contentScale = ContentScale.Fit,
                            modifier = Modifier.fillMaxSize().padding(22.dp))
                    } else {
                        Text(c.name.take(2).uppercase(), fontSize = 44.sp, fontWeight = FontWeight.Bold)
                    }
                }
            }
        }
    }
}

private fun teamColor(hex: String?): Color? =
    hex?.toLongOrNull(16)?.let { Color(0xFF000000 or it) }

/** The picture behind a Compact card: soft accent glows plus the team logos or the channel logo. */
@Composable
private fun SlideArt(vm: AppViewModel, item: FeaturedItem, big: Boolean, logoEnd: Dp) {
    val accent = AppColors.Accent
    val glow = when (item) {
        is FeaturedItem.GameSlide -> if (item.game.state == GameState.LIVE) LiveRed.copy(alpha = 0.7f) else AppColors.Highlight
        is FeaturedItem.ChannelSlide -> ChannelGlow
        is FeaturedItem.VodSlide -> VodGlow
    }
    Box(
        Modifier.fillMaxSize().drawBehind {
            drawRect(SlideBg)
            drawRect(
                Brush.radialGradient(
                    listOf(accent.copy(alpha = 0.42f), Color.Transparent),
                    center = Offset.Zero,
                    radius = size.width * (if (big) 0.45f else 0.6f),
                )
            )
            drawRect(
                Brush.radialGradient(
                    listOf(glow.copy(alpha = 0.5f), Color.Transparent),
                    center = Offset(size.width * 0.8f, size.height * 0.35f),
                    radius = size.width * (if (big) 0.26f else 0.35f),
                )
            )
        }
    ) {
        Box(Modifier.align(Alignment.TopEnd).padding(top = if (big) 64.dp else 16.dp, end = logoEnd)) {
            when (item) {
                is FeaturedItem.GameSlide -> {
                    val g = item.game
                    val showScore = vm.showScores && g.state != GameState.PRE
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        TeamLogo(g.away.team.logo, if (big) 84.dp else 52.dp)
                        Spacer(Modifier.width(if (big) 18.dp else 12.dp))
                        if (showScore) {
                            Text(
                                "${g.away.score ?: "0"}  ${g.home.score ?: "0"}",
                                fontSize = if (big) 40.sp else 26.sp,
                                fontWeight = FontWeight.ExtraBold,
                            )
                        } else {
                            Text("vs", fontSize = if (big) 20.sp else 15.sp, color = AppColors.TextDim)
                        }
                        Spacer(Modifier.width(if (big) 18.dp else 12.dp))
                        TeamLogo(g.home.team.logo, if (big) 84.dp else 52.dp)
                    }
                }
                is FeaturedItem.ChannelSlide -> {
                    val c = item.channel
                    Box(
                        Modifier
                            .size(if (big) 190.dp else 110.dp, if (big) 124.dp else 72.dp)
                            .clip(RoundedCornerShape(14.dp))
                            .background(Color.White.copy(alpha = 0.06f)),
                        contentAlignment = Alignment.Center,
                    ) {
                        if (c.logo != null) {
                            AsyncImage(
                                model = c.logo,
                                contentDescription = null,
                                contentScale = ContentScale.Fit,
                                modifier = Modifier.fillMaxSize().padding(if (big) 16.dp else 10.dp),
                            )
                        } else {
                            Text(c.name.take(2).uppercase(), fontSize = if (big) 34.sp else 22.sp, fontWeight = FontWeight.Bold)
                        }
                    }
                }
                is FeaturedItem.VodSlide -> {
                    // The poster, kept small in memory for the 2GB onn.
                    val ctx = LocalContext.current
                    val req = remember(item.item.poster) {
                        ImageRequest.Builder(ctx).data(item.item.poster).size(300, 450).crossfade(false).build()
                    }
                    AsyncImage(
                        model = req,
                        contentDescription = null,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier
                            .size(if (big) 140.dp else 64.dp, if (big) 210.dp else 96.dp)
                            .clip(RoundedCornerShape(12.dp)),
                    )
                }
            }
        }
    }
}

@Composable
private fun TeamLogo(url: String?, size: Dp) {
    Box(Modifier.size(size), contentAlignment = Alignment.Center) {
        if (url != null) AsyncImage(model = url, contentDescription = null, contentScale = ContentScale.Fit)
    }
}

@Composable
private fun EmptyArt() {
    val accent = AppColors.Accent
    Box(
        Modifier.fillMaxSize().drawBehind {
            drawRect(SlideBg)
            drawRect(Brush.radialGradient(listOf(accent.copy(alpha = 0.35f), Color.Transparent), center = Offset.Zero, radius = size.width * 0.45f))
        }
    )
}

/** Shown in place of slides: loading, or why there's nothing to feature. */
@Composable
private fun EmptyText(vm: AppViewModel) {
    Column {
        when {
            vm.featuredLoading -> Text("Loading scores…", fontSize = 18.sp, color = AppColors.TextDim)
            vm.featuredKindsInUse.all { it.vodKind != null } -> {
                Text("Nothing to feature yet", fontSize = 22.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(6.dp))
                DimText("Open Movies or Shows once; this week's top titles show up here after that.")
            }
            FeaturedKind.LIVE in vm.featuredKindsInUse -> {
                Text("Nothing to feature yet", fontSize = 22.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(6.dp))
                DimText("Pick channel groups in Settings › Home › Featured, or add favorites (hold OK on a channel).")
            }
            else -> {
                Text("No games right now", fontSize = 22.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(6.dp))
                DimText(vm.sportsError ?: "Live and upcoming games show up here.")
            }
        }
        if (!vm.featuredLoading) {
            Spacer(Modifier.height(12.dp))
            TvButton("Featured settings", onClick = { vm.showFeaturedSettings = true })
        }
    }
}

@Composable
private fun Chip(text: String, bg: Color, fg: Color = Color.White) {
    Text(
        text,
        fontSize = 12.sp,
        fontWeight = FontWeight.Bold,
        color = fg,
        maxLines = 1,
        modifier = Modifier.clip(RoundedCornerShape(50)).background(bg).padding(horizontal = 10.dp, vertical = 4.dp),
    )
}

/** Status chips, title, subtitle (and a progress bar for what's on now) for one slide. */
@Composable
private fun SlideText(vm: AppViewModel, item: FeaturedItem, big: Boolean) {
    val now: Program? = (item as? FeaturedItem.ChannelSlide)?.let { vm.nowAndNext(it.channel).first }
    Column(Modifier.animateContentSize()) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            // The kind stands in for a screen title on the Spotlight.
            val kindLabel = when (item) {
                is FeaturedItem.GameSlide -> "SPORTS"
                is FeaturedItem.ChannelSlide -> "LIVE TV"
                is FeaturedItem.VodSlide -> if (item.item.kind == VodKind.SERIES) "SHOWS" else "MOVIES"
            }
            if (big || item is FeaturedItem.VodSlide) Chip(kindLabel, Color.Black.copy(alpha = 0.45f))
            when (item) {
                is FeaturedItem.GameSlide -> {
                    val g = item.game
                    if (g.state == GameState.LIVE) {
                        Chip("● LIVE" + if (g.detail.isEmpty()) "" else "  ${g.detail}", LiveRed.copy(alpha = 0.92f))
                    } else {
                        Chip(startLabel(g.startMs), Color.Black.copy(alpha = 0.45f))
                    }
                    if (g.involves(vm.favoriteTeams)) Chip("♥ My team", Color.Black.copy(alpha = 0.45f), AppColors.Danger)
                }
                is FeaturedItem.ChannelSlide -> {
                    if (now != null) {
                        Chip("● ON NOW", LiveRed.copy(alpha = 0.92f))
                        Text(timeRange(now), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Color.White.copy(alpha = 0.75f))
                    } else {
                        Chip(vm.categoryName(item.channel.categoryId) ?: "Live TV", Color.Black.copy(alpha = 0.45f))
                    }
                }
                is FeaturedItem.VodSlide -> {
                    val v = item.item
                    v.rating?.takeIf { it > 0 }?.let { Chip("★ %.1f".format(it), Color.Black.copy(alpha = 0.45f), AppColors.Star) }
                    vm.vodTrendRank[v.key]?.let { Chip("#$it this week", Color.Black.copy(alpha = 0.45f)) }
                }
            }
        }
        Spacer(Modifier.height(if (big) 8.dp else 6.dp))
        val title = when (item) {
            is FeaturedItem.GameSlide -> item.game.title
            is FeaturedItem.ChannelSlide -> now?.title ?: item.channel.name
            is FeaturedItem.VodSlide -> item.item.name
        }
        Text(
            title,
            fontSize = if (big) 30.sp else 19.sp,
            fontWeight = FontWeight.ExtraBold,
            lineHeight = if (big) 34.sp else 23.sp,
            maxLines = if (big) 2 else 1,
            overflow = TextOverflow.Ellipsis,
        )
        val subtitle = when (item) {
            is FeaturedItem.GameSlide -> gameSubtitle(vm, item.game)
            is FeaturedItem.ChannelSlide -> if (now == null) "" else item.channel.name
            is FeaturedItem.VodSlide -> listOfNotNull(
                if (item.item.kind == VodKind.SERIES) "Show" else "Movie",
                item.item.year?.toString(),
            ).joinToString(" · ")
        }
        if (subtitle.isNotEmpty()) {
            Spacer(Modifier.height(4.dp))
            Text(subtitle, fontSize = if (big) 16.sp else 13.sp, color = Color.White.copy(alpha = 0.75f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (now != null) {
            Spacer(Modifier.height(8.dp))
            val total = (now.endMs - now.startMs).coerceAtLeast(1)
            val done = ((System.currentTimeMillis() - now.startMs).toFloat() / total).coerceIn(0f, 1f)
            Box(Modifier.width(if (big) 280.dp else 200.dp).height(4.dp).clip(RoundedCornerShape(2.dp)).background(Color.White.copy(alpha = 0.18f))) {
                Box(Modifier.fillMaxWidth(done).fillMaxHeight().background(Brush.horizontalGradient(listOf(AppColors.Accent, AppColors.Highlight))))
            }
        }
    }
}

private fun gameSubtitle(vm: AppViewModel, g: Game): String {
    val parts = mutableListOf(g.league.label)
    g.networks.firstOrNull()?.takeIf { it.isNotEmpty() }?.let { parts += it }
    if (vm.channels.isNotEmpty()) {
        val n = vm.matchesFor(g).size
        if (n > 0) parts += if (n == 1) "1 channel" else "$n channels"
    }
    return parts.joinToString(" · ")
}

private fun timeRange(p: Program): String {
    val f = SimpleDateFormat("h:mm", Locale.US)
    return f.format(Date(p.startMs)) + "–" + f.format(Date(p.endMs))
}

/** Watch: the accent-colored button on a Spotlight slide. */
@Composable
internal fun WatchButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(percent = 50)
    val accent = AppColors.Accent
    Surface(
        onClick = onClick,
        modifier = modifier,
        shape = ClickableSurfaceDefaults.shape(shape),
        colors = ClickableSurfaceDefaults.colors(
            containerColor = accent,
            contentColor = Color.Black,
            focusedContainerColor = accent,
            focusedContentColor = Color.Black,
            pressedContainerColor = accent.copy(alpha = 0.8f),
            pressedContentColor = Color.Black,
        ),
        border = ClickableSurfaceDefaults.border(
            focusedBorder = Border(BorderStroke(2.dp, Color.White), shape = shape),
            pressedBorder = Border(BorderStroke(2.dp, Color.White), shape = shape),
        ),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.06f),
    ) {
        Row(Modifier.padding(horizontal = 22.dp, vertical = 11.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(OrkaIcons.PlayFilled, contentDescription = null, tint = Color.Black, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(8.dp))
            Text(text, fontSize = 16.sp, fontWeight = FontWeight.Bold, maxLines = 1)
        }
    }
}

/** Page dots; the current one is a wider accent pill. */
@Composable
private fun SliderDots(count: Int, index: Int, modifier: Modifier = Modifier, center: Boolean = false) {
    if (count < 2) return
    Row(modifier, horizontalArrangement = if (center) Arrangement.Center else Arrangement.End) {
        repeat(count) { i ->
            val on = i == index
            Box(
                Modifier
                    .padding(horizontal = 3.dp)
                    .size(width = if (on) 22.dp else 7.dp, height = 7.dp)
                    .clip(RoundedCornerShape(50))
                    .background(if (on) AppColors.Accent else Color.White.copy(alpha = 0.4f))
            )
        }
    }
}

// ---- Continue watching (movies and episodes) ----

@Composable
private fun ContinueSection(vm: AppViewModel, list: List<AppViewModel.VodResume>, jellyfin: Boolean, startPad: Dp, endPad: Dp) {
    Column(Modifier.padding(start = startPad, end = endPad)) {
        SectionBlock("Continue watching") {
            LazyRow(
                horizontalArrangement = Arrangement.spacedBy(14.dp),
                contentPadding = PaddingValues(vertical = 10.dp, horizontal = 12.dp),
            ) {
                items(list, key = { it.streamId }) { r -> ContinueCard(vm, r, jellyfin) }
            }
        }
    }
}

/** A started movie or episode: picture, progress, and a small Jellyfin badge when it's from the server. */
@Composable
private fun ContinueCard(vm: AppViewModel, r: AppViewModel.VodResume, jellyfin: Boolean) {
    val shape = RoundedCornerShape(14.dp)
    var focused by remember { mutableStateOf(false) }
    Column(Modifier.width(250.dp)) {
        Surface(
            onClick = { vm.vodChannel(r.item, r.episode)?.let { vm.playVod(listOf(it), 0) } },
            onLongClick = { vm.vodDetail = r.item },
            modifier = Modifier.width(250.dp).height(140.dp).onFocusChanged { focused = it.isFocused },
            shape = ClickableSurfaceDefaults.shape(shape),
            colors = glassColors(AppColors.Card),
            border = glassBorder(shape),
            scale = ClickableSurfaceDefaults.scale(focusedScale = 1.05f),
        ) {
            Box(Modifier.fillMaxSize()) {
                val url = r.episode?.image ?: r.item.poster
                if (url != null) {
                    AsyncImage(model = url, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                }
                Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color.Transparent, Color(0xAA000000)))))
                if (jellyfin) JellyfinBadge(Modifier.align(Alignment.TopEnd).padding(8.dp))
                Box(
                    Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(10.dp).height(4.dp)
                        .clip(RoundedCornerShape(2.dp)).background(Color(0x44FFFFFF)),
                ) {
                    Box(Modifier.fillMaxWidth(r.fraction).fillMaxHeight().background(AppColors.Highlight))
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        Text(r.item.name, fontSize = 14.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
        val left = ((r.durationMs - r.positionMs) / 60_000).coerceAtLeast(1)
        Text((r.episode?.let { "S${it.season} E${it.number} · " } ?: "") + "$left min left", fontSize = 12.sp, color = AppColors.TextDim, maxLines = 1)
    }
}

/** Jellyfin's mark (a small purple triangle on a dark disc), so server titles stand out on Home. */
@Composable
fun JellyfinBadge(modifier: Modifier = Modifier) {
    Box(modifier.size(24.dp).clip(CircleShape).background(Color(0xCC0B0B10)), contentAlignment = Alignment.Center) {
        androidx.compose.foundation.Canvas(Modifier.size(12.dp)) {
            val path = androidx.compose.ui.graphics.Path().apply {
                moveTo(size.width / 2, 0f)
                lineTo(size.width, size.height * 0.85f)
                lineTo(0f, size.height * 0.85f)
                close()
            }
            drawPath(path, Color(0xFFB57BE0), style = androidx.compose.ui.graphics.drawscope.Stroke(width = 2.2f * density))
        }
    }
}

// ---- Channel rows ----------------------------------------------------------------------------

@Composable
private fun ChannelSection(
    vm: AppViewModel,
    title: String,
    channels: List<Channel>,
    emptyText: String,
    startPad: Dp,
    endPad: Dp,
) {
    Column(Modifier.padding(start = startPad, end = endPad)) {
        SectionBlock(title) {
            if (channels.isEmpty()) {
                DimText(emptyText)
            } else {
                LazyRow(
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                    contentPadding = PaddingValues(vertical = 10.dp, horizontal = 12.dp),
                ) {
                    itemsIndexed(channels, key = { _, c -> c.key }) { i, ch -> ChannelCard(vm, ch, channels, i) }
                }
            }
        }
    }
}

/** A channel tile: logo, name and what's on now. OK plays; hold OK adds or removes a favorite. */
@Composable
private fun ChannelCard(vm: AppViewModel, ch: Channel, queue: List<Channel>, index: Int) {
    LaunchedEffect(ch.key) { vm.ensureEpg(ch) }
    val now = vm.nowAndNext(ch).first
    val shape = RoundedCornerShape(14.dp)
    var focused by remember { mutableStateOf(false) }
    Surface(
        onClick = { vm.play(queue, index) },
        onLongClick = { vm.toggleFavorite(ch) },
        modifier = Modifier.width(210.dp).height(148.dp).onFocusChanged { focused = it.isFocused },
        shape = ClickableSurfaceDefaults.shape(shape),
        colors = glassColors(AppColors.Card),
        border = glassBorder(shape),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.05f),
    ) {
        Column(Modifier.fillMaxSize().glassSheen(focused, shape).padding(12.dp)) {
            Box(
                Modifier.fillMaxWidth().height(66.dp).clip(RoundedCornerShape(8.dp)).background(Color(0x22FFFFFF)),
                contentAlignment = Alignment.Center,
            ) {
                if (ch.logo != null) {
                    AsyncImage(model = ch.logo, contentDescription = null, contentScale = ContentScale.Fit, modifier = Modifier.fillMaxSize().padding(8.dp))
                } else {
                    Text(ch.name.take(2).uppercase(), fontSize = 18.sp, fontWeight = FontWeight.Bold)
                }
            }
            Spacer(Modifier.height(8.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(ch.name, fontSize = 15.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                if (vm.isFavorite(ch)) Text("♥", fontSize = 14.sp, color = AppColors.Danger)
            }
            if (now != null) {
                Text(now.title, fontSize = 12.sp, color = AppColors.TextDim, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}
