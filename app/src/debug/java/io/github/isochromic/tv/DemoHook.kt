package io.github.isochromic.tv

import android.util.Log
import androidx.activity.ComponentActivity
import androidx.lifecycle.lifecycleScope
import io.github.isochromic.tv.data.FeaturedKind
import io.github.isochromic.tv.data.FeaturedStyle
import io.github.isochromic.tv.data.League
import io.github.isochromic.tv.data.VodKind
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

/**
 * Debug builds only (not in the release APK). Lets .github/workflows/screenshots.yml set the app up
 * with a free playlist and arrange a screen through intent extras:
 *
 *   demo_m3u        playlist link to add on a fresh install
 *   demo_keep       comma-separated group names to keep shown (the rest are hidden)
 *   demo_favorites  how many channels to mark as favorites
 *   demo_teams      "NFL:Dallas Cowboys|NBA:Los Angeles Lakers"
 *   demo_section    home | guide | sports | favorites | search | settings
 *   demo_group      group name to show in the TV Guide
 *   demo_featured   Home slider: "spotlight" | "compact", optionally with ",live" or ",sports"
 *   demo_open       "featured" opens Settings > Home > Featured
 *   demo_xtream     server address of a pretend Xtream server (login demo/demo); added and made active
 *   demo_vod        "movies,series": download those catalogs before READY
 *   demo_detail     "movies:Title" or "series:Title" opens that title's page
 *   demo_play       start playing the first channel whose name contains this text ("first" = the first channel)
 *
 * Logs "READY" under the tag OrkaDemo when everything is loaded.
 */
object DemoHook {
    private const val TAG = "OrkaDemo"

    fun run(activity: ComponentActivity, vm: AppViewModel) {
        val i = activity.intent ?: return
        val m3u = i.getStringExtra("demo_m3u")
        val keep = i.getStringExtra("demo_keep")?.split(',')?.map { it.trim() }.orEmpty()
        val favorites = i.getStringExtra("demo_favorites")?.toIntOrNull() ?: 0
        val teams = i.getStringExtra("demo_teams")?.split('|').orEmpty()
        val section = i.getStringExtra("demo_section")
        val group = i.getStringExtra("demo_group")
        val featured = i.getStringExtra("demo_featured")?.split(',')?.map { it.trim().uppercase() }.orEmpty()
        val open = i.getStringExtra("demo_open")
        val xtream = i.getStringExtra("demo_xtream")
        val vodKinds = i.getStringExtra("demo_vod")?.split(',')
            ?.mapNotNull { runCatching { VodKind.valueOf(it.trim().uppercase()) }.getOrNull() }.orEmpty()
        val detail = i.getStringExtra("demo_detail")
        val playName = i.getStringExtra("demo_play")
        if (xtream == null && vodKinds.isEmpty() && detail == null && playName == null &&
            m3u == null && section == null && keep.isEmpty() && teams.isEmpty() && group == null && featured.isEmpty() && open == null) return

        activity.lifecycleScope.launch {
            if (vm.playlists.isEmpty() && m3u != null) {
                val error = suspendCancellableCoroutine<String?> { c ->
                    vm.addM3uPlaylist("Free-TV", m3u, "") { c.resume(it) }
                }
                Log.i(TAG, "playlist added: ${error ?: "ok"}")
            }
            if (xtream != null) {
                val existing = vm.playlists.firstOrNull { it.server.trimEnd('/') == xtream.trimEnd('/') }
                if (existing != null) {
                    vm.setActive(existing.id)
                } else {
                    val error = suspendCancellableCoroutine<String?> { c ->
                        vm.addPlaylist("Demo provider", xtream, "demo", "demo") { c.resume(it) }
                    }
                    Log.i(TAG, "xtream added: ${error ?: "ok"}")
                }
                delay(500)
            }
            var waited = 0
            while (vm.allChannels.isEmpty() && waited < 90_000) { delay(250); waited += 250 }

            // Only the groups to keep (this also decides which guide files get downloaded).
            var changedGroups = false
            if (keep.isNotEmpty() && vm.hiddenGroups.isEmpty()) {
                val hide = vm.groupsWithChannels().filter { it.name !in keep }.map { it.id }
                if (hide.isNotEmpty()) {
                    vm.setGroups(hide, visible = false)
                    changedGroups = true
                }
            }
            if (favorites > 0 && vm.favorites.isEmpty()) {
                vm.groupsWithChannels().filter { vm.isGroupVisible(it.id) }
                    .flatMap { g -> vm.channels.filter { it.categoryId == g.id && it.logo != null }.take(2) }
                    .take(favorites)
                    .forEach { vm.toggleFavorite(it) }
            }
            for (spec in teams) {
                val league = runCatching { League.valueOf(spec.substringBefore(':').trim()) }.getOrNull() ?: continue
                val name = spec.substringAfter(':').trim()
                vm.loadTeams(league)
                var t = 0
                while (vm.teams[league] == null && t < 20_000) { delay(250); t += 250 }
                vm.teams[league]?.firstOrNull { it.displayName == name }?.let { if (!vm.isFavoriteTeam(it)) vm.toggleTeam(it) }
            }
            if (section != null) {
                runCatching { Section.valueOf(section.uppercase()) }.getOrNull()?.let { vm.section = it }
            }
            if (featured.isNotEmpty()) {
                var f = vm.featured
                featured.forEach { word ->
                    runCatching { FeaturedStyle.valueOf(word) }.getOrNull()?.let { f = f.copy(style = it) }
                }
                val kinds = featured.mapNotNull { runCatching { FeaturedKind.valueOf(it) }.getOrNull() }
                if (kinds.isNotEmpty()) f = f.copy(kinds = kinds)
                vm.updateFeatured(f)
            }
            if (open == "featured") vm.showFeaturedSettings = true
            if (group != null) vm.groupsWithChannels().firstOrNull { it.name == group }?.let { vm.guideCategory = it.id }

            for (kind in vodKinds) {
                vm.syncVod(kind)
                var t = 0
                delay(500)
                while (vm.vodStatus[kind]?.syncing == true && t < 90_000) { delay(500); t += 500 }
                Log.i(TAG, "vod $kind: ${vm.vodStatus[kind]?.summary?.count} titles, error ${vm.vodStatus[kind]?.error}")
            }
            if (detail != null) {
                val kind = runCatching { VodKind.valueOf(detail.substringBefore(':').uppercase()) }.getOrNull()
                if (kind != null) vm.searchVod(kind, detail.substringAfter(':')).firstOrNull()?.let { vm.vodDetail = it }
            }
            if (playName != null) {
                val idx = if (playName == "first") 0 else vm.channels.indexOfFirst { it.name.contains(playName, ignoreCase = true) }
                Log.i(TAG, "play: $playName -> $idx")
                if (idx >= 0) vm.play(vm.channels, idx)
            }

            if (vm.active?.isM3u == true) {
                if (changedGroups) vm.reloadGuide()
                var g = 0
                while (vm.guideUpdatedMs == null && g < 150_000) { delay(500); g += 500 }
                Log.i(TAG, "guide: ${vm.guideChannelCount} channels")
            }
            delay(1500)
            Log.i(TAG, "READY")
        }
    }
}
