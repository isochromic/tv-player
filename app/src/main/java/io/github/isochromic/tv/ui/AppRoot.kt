package io.github.isochromic.tv.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.animation.core.tween
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.imageResource
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.FilterQuality
import io.github.isochromic.tv.R
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.tv.material3.Icon
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.ui.graphics.Brush
import androidx.tv.material3.Border
import androidx.tv.material3.ClickableSurfaceDefaults
import androidx.tv.material3.Surface
import androidx.tv.material3.LocalContentColor
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import io.github.isochromic.tv.AppViewModel
import io.github.isochromic.tv.Section
import io.github.isochromic.tv.data.VodKind
import io.github.isochromic.tv.data.JellyfinMediaLibrary
import androidx.compose.ui.graphics.vector.ImageVector
import io.github.isochromic.tv.ui.player.PlayerScreen
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.withFrameNanos
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** How long the menu rests on an item before its screen opens behind it. */
private const val MENU_SWITCH_DELAY_MS = 280L

const val MINI_PLAYER_WIDTH = 320
const val MINI_PLAYER_HEIGHT = 180
/**
 * Gap between the small player window and the screen's right edge. Kept inside the TV "safe area"
 * (48dp sides, 27dp top/bottom): many TVs crop the picture's edges (overscan), which cut the window off.
 */
const val MINI_PLAYER_MARGIN = 48
/** Gap between the small player window and the screen's top edge. */
const val MINI_PLAYER_TOP = 32

/** True while the small player window is on screen (something plays and Back shrank it). */
val AppViewModel.miniPlayerShowing: Boolean get() = playerMini && currentChannel != null
internal val SIDEBAR_COLLAPSED = 76.dp
internal val SIDEBAR_EXPANDED = 240.dp

@Composable
fun AppRoot(vm: AppViewModel) {
    // Back while the small player window is showing stops it. Registered first so
    // screens below (game detail, dialogs) handle Back before this does.
    BackHandler(enabled = vm.currentChannel != null && vm.playerMini) { vm.stopPlayback() }

    Box(Modifier.fillMaxSize().background(AppColors.Bg)) {
        when {
            vm.showUpdatePrompt && vm.update != null && vm.currentChannel == null -> UpdateScreen(vm)
            vm.showAddPlaylist -> AddPlaylistScreen(vm)
            vm.showPhoneImport -> PhoneImportScreen(vm)
            vm.showTeamPicker -> TeamPickerScreen(vm)
            vm.showGroupPicker -> ChannelGroupsScreen(vm)
            vm.showVodCategories != null -> VodCategoriesScreen(vm, vm.showVodCategories!!)
            vm.showFeaturedSettings -> FeaturedSettingsScreen(vm)
            vm.gameDetail != null -> GameDetailScreen(vm)
            vm.vodDetail != null -> VodDetailScreen(vm)
            else -> MainScreen(vm)
        }
        if (vm.currentChannel != null && !vm.showAddPlaylist && !vm.showPhoneImport && !vm.showTeamPicker && !vm.showGroupPicker && vm.showVodCategories == null) {
            val mod = if (vm.playerMini) {
                // On a game's page it sits on top of the "Watch on" column, which moves down to make room;
                // everywhere else it's the top-right corner, and the screens keep their lists clear of it.
                val (top, end) = if (vm.gameDetail != null) 40.dp to 56.dp else MINI_PLAYER_TOP.dp to MINI_PLAYER_MARGIN.dp
                Modifier
                    .align(Alignment.TopEnd)
                    .padding(top = top, end = end)
                    .size(MINI_PLAYER_WIDTH.dp, MINI_PLAYER_HEIGHT.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .border(2.dp, AppColors.Accent.copy(alpha = 0.7f), RoundedCornerShape(12.dp))
            } else {
                Modifier.fillMaxSize()
            }
            PlayerScreen(vm, mod)
        }
        // Update details for Movies/Shows, over everything but the full-screen player.
        val panel = vm.vodPanel
        if (panel != null && (vm.currentChannel == null || vm.playerMini)) VodSyncPanel(vm, panel)
    }
}

@Composable
private fun MainScreen(vm: AppViewModel) {
    val contentFocus = remember { FocusRequester() }
    val menuFocus = remember { FocusRequester() }
    var sidebarOpen by remember { mutableStateOf(vm.vodFocusKey == null) }
    // Back with nothing else to close opens the side menu; Back again from the menu leaves Kroma
    // (this handler is off while the menu has focus, so Android closes the app as usual).
    // Registered before the screens below, so their own Back steps (guide groups, game details,
    // the player...) come first.
    BackHandler(enabled = !sidebarOpen) { runCatching { menuFocus.requestFocus() } }
    val isGuide = vm.section == Section.GUIDE
    // Home lays itself out: the Spotlight slider runs full width behind the menu and the title.
    val isHome = vm.section == Section.HOME
    // TV Guide, TiviMate-style: inside the channels the menu slides away and the guide uses the full
    // width; otherwise the guide sits beside the collapsed menu. Done as a slide (read only while
    // drawing), so the guide isn't re-laid out on every animation frame.
    // Tablet menu (Settings > Appearance > Menu; on by itself on touch tablets): the menu stays open beside
    // every screen and never slides away, so the screens simply start to its right.
    val pinned = vm.tabletMenu
    val guideHidesMenu = isGuide && vm.guideImmersive && !pinned
    val contentShift by animateDpAsState(
        if (isGuide && !guideHidesMenu && !pinned) SIDEBAR_COLLAPSED + 4.dp else 0.dp,
        animationSpec = tween(220),
        label = "content",
    )
    // The TV Guide makes room for the small player in its header. The other screens (Favorites,
    // Search, Sports, Settings) stop short of it on the right, so no row or button sits underneath.
    val contentEnd = when {
        isGuide -> 24.dp
        isHome -> 0.dp
        vm.miniPlayerShowing -> (MINI_PLAYER_WIDTH + MINI_PLAYER_MARGIN + 20).dp
        else -> 40.dp
    }
    Box(Modifier.fillMaxSize()) {
        Box(
            Modifier
                .fillMaxSize()
                .padding(
                    start = when {
                        pinned && isHome -> SIDEBAR_EXPANDED
                        pinned && isGuide -> SIDEBAR_EXPANDED + 8.dp
                        pinned -> SIDEBAR_EXPANDED + 28.dp
                        isHome -> 0.dp
                        isGuide -> 24.dp
                        else -> SIDEBAR_COLLAPSED + 28.dp
                    },
                    top = if (isHome) 0.dp else 32.dp,
                    end = contentEnd,
                )
                .graphicsLayer { translationX = contentShift.toPx() }
                .focusRequester(contentFocus)
                .focusGroup()
        ) {
            when (vm.section) {
                Section.HOME -> HomeScreen(vm)
                Section.GUIDE -> GuideScreen(vm)
                Section.SPORTS -> SportsScreen(vm)
                Section.MOVIES -> VodScreen(vm, VodKind.MOVIES)
                Section.SHOWS -> VodScreen(vm, VodKind.SERIES)
                Section.LIBRARY -> LibraryScreen(vm)
                Section.DOWNLOADS -> DownloadsScreen(vm)
                Section.FAVORITES -> FavoritesScreen(vm)
                Section.SEARCH -> SearchScreen(vm)
                Section.SETTINGS -> SettingsScreen(vm)
            }
        }
        MenuDim(sidebarOpen && !pinned)
        Sidebar(
            vm,
            open = sidebarOpen,
            pinned = pinned,
            hidden = guideHidesMenu,
            onOpenChange = { sidebarOpen = it },
            toContent = { runCatching { contentFocus.requestFocus() } },
            firstFocus = menuFocus,
        )
    }
}

/** Dims the screen behind the open menu. Its own composable so the fade doesn't redraw the screen behind it. */
@Composable
private fun MenuDim(open: Boolean) {
    val dim by animateFloatAsState(if (open) 0.55f else 0f, label = "dim")
    Box(Modifier.fillMaxSize().graphicsLayer { alpha = dim }.background(Color.Black))
}

@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun Sidebar(
    vm: AppViewModel,
    open: Boolean,
    pinned: Boolean,
    hidden: Boolean,
    onOpenChange: (Boolean) -> Unit,
    toContent: () -> Unit,
    firstFocus: FocusRequester,
) {
    LaunchedEffect(Unit) {
        delay(100)
        // Coming back from a movie's or show's page, its poster takes focus instead.
        if (vm.vodFocusKey == null) runCatching { firstFocus.requestFocus() }
    }
    // Moving through the menu doesn't build each screen you pass over (that made every press slow):
    // the screen switches once you rest on an item for a moment, or at once on OK / ▶.
    var pending by remember { mutableStateOf<MenuTarget?>(null) }
    LaunchedEffect(pending) {
        val s = pending ?: return@LaunchedEffect
        delay(MENU_SWITCH_DELAY_MS)
        s.select(vm)
        pending = null
    }
    val scope = rememberCoroutineScope()
    val enterContent: () -> Unit = {
        val s = pending
        pending = null
        if (s != null && !s.isCurrent(vm)) {
            s.select(vm)
            // Let the new screen appear before handing it focus.
            scope.launch {
                withFrameNanos { }
                withFrameNanos { }
                toContent()
            }
        } else {
            toContent()
        }
    }
    // Tablet menu: always shown open (focus still decides `open`, which Back uses), with bigger, roomier items.
    @Suppress("NAME_SHADOWING")
    val open = open || pinned
    val itemGap = if (pinned) 10.dp else 4.dp
    val iconSize = if (pinned) 22.dp else 18.dp
    val labelSize = if (pinned) 16.sp else 14.sp
    val width by animateDpAsState(if (open) SIDEBAR_EXPANDED else SIDEBAR_COLLAPSED, label = "sidebar")
    // Slides off to the left while you're inside the TV Guide's channels.
    val slide by animateDpAsState(if (hidden && !open) -(SIDEBAR_COLLAPSED + 12.dp) else 0.dp, tween(220), label = "slide")
    // Room between the highlight and the menu's edges (a bit more once the menu opens).
    val inset by animateDpAsState(if (open) 18.dp else 13.dp, label = "inset")
    // Collapsed, the menu is just its icons over the screen (no panel), so backgrounds run to the edge.
    // Open, the panel is slightly see-through.
    val panel by animateFloatAsState(if (pinned) 1f else if (open) 0.88f else 0f, label = "panel")
    Column(
        Modifier
            .graphicsLayer { translationX = slide.toPx() }
            .onFocusChanged { onOpenChange(it.hasFocus) }
            // Entering the menu from the right always lands on the current section.
            .focusProperties { enter = { firstFocus } }
            .focusGroup()
            .onPreviewKeyEvent { e ->
                if (e.type == KeyEventType.KeyDown && e.key == Key.DirectionRight) { enterContent(); true } else false
            }
            .width(width)
            .fillMaxHeight()
            .drawBehind { drawRect(AppColors.Panel.copy(alpha = panel)) }
            // Bottom kept inside the TV safe area, so TVs that crop the edges don't cut off the last item.
            .padding(start = inset, end = inset, top = 24.dp, bottom = 32.dp)
    ) {
        Row(Modifier.height(48.dp).padding(start = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            // A copy made at the exact size (68px xhdpi / 102px xxhdpi, smooth downscale of kroma_mark):
            // shrinking the 256px badge on the fly left its round edge jagged.
            Image(
                ImageBitmap.imageResource(R.drawable.kroma_mark_menu),
                contentDescription = "Kroma",
                modifier = Modifier.size(34.dp),
                filterQuality = FilterQuality.High,
            )
            if (open) {
                Spacer(Modifier.width(12.dp))
                Column {
                    Text("Kroma", fontSize = 17.sp, fontFamily = KronaOne, color = AppColors.Text, maxLines = 1)
                    Text(vm.active?.name ?: "", fontSize = 11.sp, color = AppColors.TextDim, maxLines = 1)
                }
            }
        }
        Spacer(Modifier.height(24.dp))
        // The items scroll if they ever don't fit (small screens, big font settings); the
        // "Now playing" shortcut below stays put.
        // It fills the space above "Now playing" (so that sits at the bottom), with padding inside the scrolling
        // area so a focused item (which grows a little) isn't trimmed at the top or bottom.
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(vertical = 4.dp)) {
        // The Movies/Shows server's other libraries (home videos, music videos...) sit right after Shows, one item each.
        val targets = buildList {
            Section.entries.filter { it != Section.LIBRARY && (it != Section.DOWNLOADS || vm.showDownloadsMenu) }.forEach { s ->
                add(MenuTarget(s))
                if (s == Section.SHOWS) vm.otherLibraries.forEach { add(MenuTarget(Section.LIBRARY, it)) }
            }
        }
        targets.forEach { t ->
            val current = t.isCurrent(vm)
            val mod = if (current) Modifier.focusRequester(firstFocus) else Modifier
            SidebarItem(
                onClick = { pending = if (!current) t else null; enterContent() },
                selected = current,
                roomy = pinned,
                modifier = mod.onFocusChanged { if (it.isFocused) pending = if (t.isCurrent(vm)) null else t },
            ) { focused ->
                Icon(
                    t.icon,
                    contentDescription = t.label,
                    // The current section's icon carries the accent so you can tell where you are when collapsed.
                    tint = if (current && !focused) AppColors.Accent else LocalContentColor.current,
                    modifier = Modifier.size(iconSize),
                )
                if (open) {
                    Spacer(Modifier.width(14.dp))
                    Text(t.label, fontSize = labelSize, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis)
                }
            }
            Spacer(Modifier.height(itemGap))
        }
        }

        // While something plays in the small window, a shortcut back to full screen.
        val playing = vm.currentChannel
        if (playing != null && vm.playerMini) {
            SidebarItem(onClick = { vm.maximizePlayer() }, selected = false, roomy = pinned) {
                Icon(OrkaIcons.NowPlaying, contentDescription = "Now playing", tint = AppColors.Highlight, modifier = Modifier.size(18.dp))
                if (open) {
                    Spacer(Modifier.width(14.dp))
                    Column {
                        Text("Now playing", fontSize = 11.sp, color = LocalContentColor.current.copy(alpha = 0.6f), maxLines = 1)
                        Text(playing.name, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
    }
}

/**
 * Side menu item. Highlighted = a pill with a 2px accent border over a faint, glassy
 * tint of the accent (translucent fill plus a soft light sheen at the top).
 */
@Composable
private fun SidebarItem(
    onClick: () -> Unit,
    selected: Boolean,
    modifier: Modifier = Modifier,
    /** Tablet menu: taller items (about 48dp, a comfortable finger target). */
    roomy: Boolean = false,
    content: @Composable RowScope.(focused: Boolean) -> Unit,
) {
    val pill = RoundedCornerShape(percent = 50)
    val accent = AppColors.Accent
    var focused by remember { mutableStateOf(false) }
    Surface(
        onClick = onClick,
        modifier = modifier.fillMaxWidth().onFocusChanged { focused = it.isFocused },
        shape = ClickableSurfaceDefaults.shape(pill),
        colors = ClickableSurfaceDefaults.colors(
            containerColor = if (selected) AppColors.Card else Color.Transparent,
            contentColor = AppColors.Text,
            focusedContainerColor = accent.copy(alpha = 0.16f),
            focusedContentColor = AppColors.Text,
            pressedContainerColor = accent.copy(alpha = 0.28f),
            pressedContentColor = AppColors.Text,
        ),
        border = ClickableSurfaceDefaults.border(
            focusedBorder = Border(BorderStroke(2.dp, accent), shape = pill),
            pressedBorder = Border(BorderStroke(2.dp, accent), shape = pill),
        ),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.03f),
    ) {
        Row(
            Modifier
                .fillMaxWidth()
                .then(
                    if (focused) Modifier.background(
                        Brush.verticalGradient(listOf(Color.White.copy(alpha = 0.12f), Color.Transparent)),
                        pill,
                    ) else Modifier
                )
                .padding(horizontal = 16.dp, vertical = if (roomy) 13.dp else 7.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) { content(focused) }
    }
}

/** A side menu item: a section, or one of the Jellyfin server's other libraries. */
private data class MenuTarget(val section: Section, val library: JellyfinMediaLibrary? = null) {
    val label: String get() = library?.name ?: section.label
    val icon: ImageVector get() = library?.let { OrkaIcons.library(it.collectionType) } ?: OrkaIcons.of(section)
    fun isCurrent(vm: AppViewModel): Boolean =
        vm.section == section && (library == null || vm.openLibrary?.id == library.id)
    fun select(vm: AppViewModel) {
        if (library != null) vm.selectLibrary(library) else vm.section = section
    }
}
