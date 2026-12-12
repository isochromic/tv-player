package io.github.isochromic.tv.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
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
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Border
import androidx.tv.material3.ClickableSurfaceDefaults
import androidx.tv.material3.Surface
import androidx.tv.material3.Text
import io.github.isochromic.tv.AppViewModel
import io.github.isochromic.tv.data.FeaturedKind
import io.github.isochromic.tv.data.FeaturedSettings
import io.github.isochromic.tv.data.FeaturedStyle
import io.github.isochromic.tv.data.League
import kotlinx.coroutines.delay

/** Settings > Home > Featured: what the slider at the top of Home shows, and how. Same options as the iPhone app. */
@Composable
fun FeaturedSettingsScreen(vm: AppViewModel) {
    var pickingGroups by remember { mutableStateOf(false) }
    val firstFocus = remember { FocusRequester() }
    BackHandler { if (pickingGroups) pickingGroups = false else vm.showFeaturedSettings = false }
    LaunchedEffect(pickingGroups) {
        delay(80)
        runCatching { firstFocus.requestFocus() }
    }
    val end = if (vm.miniPlayerShowing) (MINI_PLAYER_WIDTH + MINI_PLAYER_MARGIN + 20).dp else 40.dp
    Box(Modifier.fillMaxSize().background(AppColors.Bg).padding(start = 56.dp, top = 32.dp, end = end)) {
        if (pickingGroups) GroupPicker(vm, firstFocus) { pickingGroups = false }
        else FeaturedOptions(vm, firstFocus) { pickingGroups = true }
    }
}

@Composable
private fun FeaturedOptions(vm: AppViewModel, firstFocus: FocusRequester, openGroups: () -> Unit) {
    val s = vm.featured
    fun set(value: FeaturedSettings) = vm.updateFeatured(value)
    fun onOff(b: Boolean) = if (b) "On" else "Off"

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(bottom = 40.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        item { ScreenTitle("Featured", "The slider at the top of Home") }
        item {
            Box(Modifier.focusRequester(firstFocus)) {
                SettingToggle(
                    title = "Show featured on Home",
                    value = onOff(s.enabled),
                    hint = "Turn it off to start Home with the games row.",
                    onClick = { set(s.copy(enabled = !s.enabled)) },
                )
            }
        }
        if (!s.enabled) {
            item {
                Column(Modifier.padding(top = 16.dp)) { TvButton("Done", onClick = { vm.showFeaturedSettings = false }) }
            }
            return@LazyColumn
        }

        item { SettingHeader("Style") }
        item {
            Row(Modifier.padding(start = 8.dp, top = 4.dp, bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                FeaturedStyle.entries.forEach { style ->
                    StyleCard(style, selected = s.style == style) { set(s.copy(style = style)) }
                }
            }
        }

        item { SettingHeader("Feature  ·  pick one or more, they take turns") }
        items(FeaturedKind.entries.toList(), key = { "kind_" + it.name }) { kind ->
            val selected = kind in vm.featuredKindsInUse
            TvRow(onClick = {
                // Toggles it; the last one picked can't be turned off.
                if (kind.isAvailable) {
                    val cur = vm.featuredKindsInUse
                    val next = if (kind in cur) (if (cur.size > 1) cur - kind else cur) else cur + kind
                    set(s.copy(kinds = FeaturedKind.entries.filter { it in next }))
                }
            }, selected = selected) {
                Column(Modifier.weight(1f)) {
                    val color = if (kind.isAvailable) AppColors.Text else AppColors.TextDim
                    Text(kind.title, fontSize = 17.sp, color = color)
                    DimText(kind.note, size = 13)
                }
                if (selected) Text("✓", fontSize = 18.sp, fontWeight = FontWeight.Bold, color = AppColors.Accent)
            }
        }

        val kinds = vm.featuredKindsInUse
        val several = kinds.size > 1
        if (FeaturedKind.SPORTS in kinds) {
            item { SettingHeader(if (several) "Sports from" else "Feature from") }
            item {
                SettingToggle(
                    title = "My teams",
                    value = if (vm.favoriteTeams.isEmpty()) "None yet" else "${vm.favoriteTeams.size} selected",
                    hint = "Games with your teams come first, whichever leagues are on.",
                    onClick = { vm.showTeamPicker = true },
                )
            }
            item {
                val on = s.leagues
                DimText(
                    when {
                        on == null -> "Leagues: all"
                        on.isEmpty() -> "Leagues: none (only your teams' games)"
                        else -> "Leagues: " + League.entries.filter { it in on }.joinToString(", ") { it.label }
                    },
                    Modifier.padding(start = 16.dp, top = 10.dp, bottom = 4.dp),
                )
            }
            items(League.entries.toList(), key = { "league_" + it.name }) { league ->
                val chosen = s.leagues?.contains(league) ?: true
                TvRow(onClick = {
                    val cur = s.leagues ?: League.entries.toSet()
                    val next = if (league in cur) cur - league else cur + league
                    set(s.copy(leagues = if (next.size == League.entries.size) null else next))
                }, verticalPadding = 8) {
                    Text(league.label, fontSize = 17.sp, modifier = Modifier.weight(1f).padding(start = 12.dp))
                    Text(if (chosen) "✓" else "", fontSize = 18.sp, fontWeight = FontWeight.Bold, color = AppColors.Accent)
                }
            }
            item {
                SettingToggle(
                    title = "Include upcoming games",
                    value = onOff(s.includeUpcoming),
                    hint = "When nothing is live, show the next games instead of an empty slider.",
                    onClick = { set(s.copy(includeUpcoming = !s.includeUpcoming)) },
                )
            }
            item {
                SettingToggle(
                    title = "Only games with a channel",
                    value = onOff(s.onlyWithChannel),
                    hint = "Only games your playlist carries (all games if none of them match).",
                    onClick = { set(s.copy(onlyWithChannel = !s.onlyWithChannel)) },
                )
            }
        }
        if (FeaturedKind.LIVE in kinds) {
            item { SettingHeader(if (several) "Live TV from" else "Feature from") }
            item {
                val ids = vm.featuredGroupIds.filter { vm.isGroupVisible(it) }
                SettingToggle(
                    title = "Channel groups",
                    value = when (ids.size) {
                        0 -> "Favorites"
                        1 -> vm.categoryName(ids[0]) ?: "1 group"
                        else -> "${ids.size} groups"
                    },
                    hint = "Shows what's on now in these groups, using the guide. With none picked, your Favorites.",
                    onClick = openGroups,
                )
            }
            item {
                SettingToggle(
                    title = "Favorites first",
                    value = onOff(s.favoritesFirst),
                    hint = "Your favorite channels in those groups come first.",
                    onClick = { set(s.copy(favoritesFirst = !s.favoritesFirst)) },
                )
            }
            item {
                SettingToggle(
                    title = "Only channels with guide info",
                    value = onOff(s.onlyWithGuide),
                    hint = "Skip channels the guide knows nothing about (if any have guide info).",
                    onClick = { set(s.copy(onlyWithGuide = !s.onlyWithGuide)) },
                )
            }
        }

        item { SettingHeader("Slider") }
        item {
            SettingToggle(
                title = "Slides",
                value = s.slides.toString(),
                hint = "How many slides. Press OK to change (${FeaturedSettings.SLIDE_RANGE.first}–${FeaturedSettings.SLIDE_RANGE.last}).",
                onClick = {
                    val r = FeaturedSettings.SLIDE_RANGE
                    set(s.copy(slides = if (s.slides >= r.last) r.first else s.slides + 1))
                },
            )
        }
        item {
            SettingToggle(
                title = "Move on automatically",
                value = onOff(s.autoAdvance),
                hint = "Next slide every ${FeaturedSettings.ADVANCE_MS / 1000} seconds.",
                onClick = { set(s.copy(autoAdvance = !s.autoAdvance)) },
            )
        }
        item {
            Column(Modifier.padding(top = 16.dp)) { TvButton("Done", onClick = { vm.showFeaturedSettings = false }) }
        }
    }
}

/** One of the two looks, with a tiny picture of it. */
@Composable
private fun StyleCard(style: FeaturedStyle, selected: Boolean, onClick: () -> Unit) {
    val shape = RoundedCornerShape(14.dp)
    val accent = AppColors.Accent
    var focused by remember { mutableStateOf(false) }
    Surface(
        onClick = onClick,
        modifier = Modifier.width(280.dp).onFocusChanged { focused = it.isFocused },
        shape = ClickableSurfaceDefaults.shape(shape),
        colors = glassColors(AppColors.Card),
        border = ClickableSurfaceDefaults.border(
            border = Border(BorderStroke(2.dp, if (selected) accent else Color.White.copy(alpha = 0.1f)), shape = shape),
            focusedBorder = Border(BorderStroke(2.dp, if (selected) accent else AppColors.Text), shape = shape),
        ),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.04f),
    ) {
        Column(Modifier.fillMaxWidth().glassSheen(focused, shape).padding(14.dp)) {
            Box(Modifier.fillMaxWidth().height(64.dp)) {
                when (style) {
                    FeaturedStyle.SPOTLIGHT -> Box(
                        Modifier.fillMaxSize().clip(RoundedCornerShape(8.dp))
                            .background(Brush.verticalGradient(listOf(accent.copy(alpha = 0.55f), AppColors.Bg)))
                    ) {
                        Box(
                            Modifier.align(Alignment.BottomStart).padding(10.dp).size(70.dp, 6.dp)
                                .clip(RoundedCornerShape(50)).background(Color.White.copy(alpha = 0.8f))
                        )
                    }
                    FeaturedStyle.COMPACT -> Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Box(Modifier.weight(1f).fillMaxHeight().padding(vertical = 8.dp).clip(RoundedCornerShape(8.dp)).background(accent.copy(alpha = 0.45f)))
                        Box(
                            Modifier.width(28.dp).fillMaxHeight().padding(vertical = 8.dp)
                                .clip(RoundedCornerShape(topStart = 8.dp, bottomStart = 8.dp))
                                .background(AppColors.Highlight.copy(alpha = 0.35f))
                        )
                    }
                }
            }
            Spacer(Modifier.height(10.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(style.title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                if (selected) Text("✓", fontSize = 17.sp, fontWeight = FontWeight.Bold, color = accent)
            }
            DimText(style.note, size = 13)
        }
    }
}

/** Live TV: which shown channel groups the slider features from. */
@Composable
private fun GroupPicker(vm: AppViewModel, firstFocus: FocusRequester, done: () -> Unit) {
    val groups = remember(vm.categories, vm.groupCounts, vm.hiddenGroups) {
        vm.groupsWithChannels().filter { vm.isGroupVisible(it.id) }
    }
    val picked = vm.featuredGroupIds.toSet()
    Column(Modifier.fillMaxSize()) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) {
                ScreenTitle(
                    "Featured groups",
                    if (picked.isEmpty()) "None picked: the slider uses your Favorites" else "${picked.count { id -> groups.any { it.id == id } }} picked  ·  Press OK to add or remove",
                )
            }
            TvButton("Done", onClick = done, modifier = Modifier.focusRequester(firstFocus))
        }
        if (groups.isEmpty()) {
            DimText("No channel groups yet. Add a playlist first.")
        } else {
            LazyColumn(
                verticalArrangement = Arrangement.spacedBy(2.dp),
                contentPadding = PaddingValues(vertical = 6.dp, horizontal = 4.dp),
            ) {
                items(groups, key = { it.id }) { g ->
                    TvRow(onClick = { vm.toggleFeaturedGroup(g.id) }, verticalPadding = 8) {
                        Text(g.name, fontSize = 17.sp, modifier = Modifier.weight(1f), maxLines = 1)
                        DimText("${vm.groupCounts[g.id] ?: 0}", size = 13)
                        Spacer(Modifier.width(16.dp))
                        Text(if (g.id in picked) "✓" else "", fontSize = 18.sp, fontWeight = FontWeight.Bold, color = AppColors.Accent, modifier = Modifier.width(20.dp))
                    }
                }
            }
        }
    }
}
