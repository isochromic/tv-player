package io.github.isochromic.tv.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import io.github.isochromic.tv.AppViewModel
import io.github.isochromic.tv.data.ChannelSearch
import io.github.isochromic.tv.data.VodKind
import kotlinx.coroutines.delay

/**
 * Settings > Movie categories / Show categories: hide whole categories from Movies/Shows, Recently
 * added, search and the Home slides. Same layout as Channel groups. Same feature as the iPhone app.
 */
@Composable
fun VodCategoriesScreen(vm: AppViewModel, kind: VodKind) {
    var filter by remember { mutableStateOf("") }
    val firstFocus = remember { FocusRequester() }
    BackHandler { vm.showVodCategories = null }
    LaunchedEffect(kind) {
        vm.loadVodCategoriesForSettings(kind)
        delay(80)
        runCatching { firstFocus.requestFocus() }
    }

    val cats = vm.vodCategories[kind].orEmpty()
    val tags = vm.hiddenCountryTags()
    val prefixes = remember(cats) {
        val map = LinkedHashMap<String, MutableList<String>>()
        for (c in cats) {
            val tag = ChannelSearch.groupPrefix(c.name) ?: continue
            map.getOrPut(tag) { ArrayList() }.add(c.id)
        }
        map.entries.map { it.key to it.value.toList() }
            .sortedWith(compareByDescending<Pair<String, List<String>>> { it.second.size }.thenBy { it.first })
    }
    val shownCats = remember(cats, filter) {
        val q = ChannelSearch.words(filter)
        if (q.isEmpty()) cats else cats.filter { ChannelSearch.matches(ChannelSearch.words(it.name), q) }
    }
    val title = if (kind == VodKind.SERIES) "Show categories" else "Movie categories"
    val visibleCount = cats.count { vm.isVodCategoryShown(kind, it.id) }

    Row(Modifier.fillMaxSize().background(AppColors.Bg).padding(horizontal = 40.dp, vertical = 36.dp)) {
        Column(Modifier.width(260.dp)) {
            ScreenTitle(
                title,
                when {
                    cats.isEmpty() -> "Loading…"
                    visibleCount == cats.size -> "All ${cats.size} shown"
                    else -> "$visibleCount of ${cats.size} shown"
                },
            )
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                TvButton(
                    "Show all",
                    onClick = { vm.setVodCategories(kind, cats.map { it.id }, visible = true) },
                    modifier = Modifier.focusRequester(firstFocus),
                )
                TvButton("Hide all", onClick = { vm.setVodCategories(kind, cats.map { it.id }, visible = false) })
            }
            Spacer(Modifier.height(18.dp))
            if (prefixes.isNotEmpty()) {
                Text("By country", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = AppColors.Accent,
                    modifier = Modifier.padding(start = 4.dp, bottom = 6.dp))
                LazyColumn(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                    contentPadding = PaddingValues(vertical = 4.dp),
                ) {
                    items(prefixes, key = { it.first }) { (tag, ids) ->
                        val shown = ids.count { vm.isVodCategoryShown(kind, it) }
                        TvRow(
                            onClick = { vm.setVodCategories(kind, ids, visible = shown == 0) },
                            selected = shown == ids.size,
                            verticalPadding = 8,
                        ) {
                            Text(tag, fontSize = 17.sp, fontWeight = FontWeight.Medium, modifier = Modifier.weight(1f))
                            DimText(
                                when {
                                    tag in tags -> "hidden by groups"
                                    shown == ids.size -> "${ids.size} shown"
                                    shown == 0 -> "hidden"
                                    else -> "$shown of ${ids.size}"
                                },
                                size = 13,
                            )
                        }
                    }
                }
            } else {
                Spacer(Modifier.weight(1f))
            }
            Spacer(Modifier.height(12.dp))
            TvButton("Done", onClick = { vm.showVodCategories = null })
        }

        Spacer(Modifier.width(32.dp))

        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.Bottom) {
                TvTextField(
                    value = filter,
                    onValueChange = { filter = it },
                    label = "Find a category",
                    placeholder = "Type a category name…",
                    imeAction = ImeAction.Done,
                    modifier = Modifier.width(380.dp),
                )
                Spacer(Modifier.width(16.dp))
                DimText("OK shows or hides a category. A country on the left switches all of its categories.")
            }
            Spacer(Modifier.height(12.dp))
            val error = vm.vodCategoriesError[kind]
            when {
                cats.isEmpty() && error != null -> DimText(error)
                cats.isEmpty() -> DimText("Loading categories…")
                shownCats.isEmpty() -> DimText("No categories match \"$filter\".")
                else -> LazyColumn(
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                    contentPadding = PaddingValues(vertical = 6.dp),
                ) {
                    items(shownCats, key = { it.id }) { c ->
                        val visible = vm.isVodCategoryShown(kind, c.id)
                        val byGroups = ChannelSearch.groupPrefix(c.name)?.let { it in tags } == true
                        TvRow(
                            onClick = { vm.setVodCategories(kind, listOf(c.id), visible = !visible) },
                            selected = visible && !byGroups,
                            verticalPadding = 8,
                        ) {
                            Text(
                                c.name,
                                modifier = Modifier.weight(1f),
                                fontSize = 16.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            if (byGroups) {
                                Spacer(Modifier.width(12.dp))
                                DimText("Hidden by Channel groups", size = 13)
                            }
                            Spacer(Modifier.width(16.dp))
                            Text(
                                if (visible) "Shown" else "Hidden",
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Medium,
                                color = if (visible && !byGroups) AppColors.Accent else AppColors.TextDim,
                                modifier = Modifier.width(64.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}
