package io.github.isochromic.tv.ui.player

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.tv.material3.Icon
import io.github.isochromic.tv.data.DownloadState
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import io.github.isochromic.tv.AppViewModel
import io.github.isochromic.tv.data.Channel
import io.github.isochromic.tv.data.MediaSegment
import io.github.isochromic.tv.ui.AppColors
import kotlinx.coroutines.delay

// Jellyfin extras for the player, kept out of PlayerScreen.kt (the tablet work lives there):
// Skip intro / recap / credits from the server's Intro Skipper times.

/** What the Skip button would do right now (null = no button). */
class SkipState {
    var segment by mutableStateOf<MediaSegment?>(null)
        internal set
    internal var segments: List<MediaSegment> = emptyList()

    /** In an episode's credits with another episode next, the button plays it instead. */
    fun label(vm: AppViewModel): String {
        val s = segment ?: return ""
        return if (s.kind == MediaSegment.Kind.OUTRO && hasNext(vm)) "Next episode" else s.kind.skipTitle
    }

    private fun hasNext(vm: AppViewModel) = vm.playQueue.size > 1 && vm.playIndex < vm.playQueue.size - 1

    /** Jumps past the segment (or to the next episode). Returns false when there was nothing to skip. */
    fun perform(vm: AppViewModel, seekTo: (Long) -> Unit): Boolean {
        val s = segment ?: return false
        segment = null
        if (s.kind == MediaSegment.Kind.OUTRO && hasNext(vm)) vm.zap(1)
        else seekTo((s.end * 1000).toLong())
        return true
    }
}

/** Loads the times for what's playing (Jellyfin only) and follows the position twice a second. */
@Composable
fun rememberSkip(vm: AppViewModel, channel: Channel, position: () -> Long): SkipState {
    val state = remember(channel.key) { SkipState() }
    LaunchedEffect(channel.key) {
        if (!channel.isVod) return@LaunchedEffect
        state.segments = vm.mediaSegments(channel)
        if (state.segments.isEmpty()) return@LaunchedEffect
        while (true) {
            state.segment = MediaSegment.current(state.segments, position() / 1000.0)
            delay(500)
        }
    }
    return state
}

/** The pill in the bottom-right corner. OK on the remote (or a tap) skips. */
@Composable
fun SkipButton(vm: AppViewModel, state: SkipState, modifier: Modifier, onSkip: () -> Unit) {
    AnimatedVisibility(visible = state.segment != null, enter = fadeIn(), exit = fadeOut(), modifier = modifier) {
        val shape = RoundedCornerShape(percent = 50)
        Row(
            Modifier
                .clip(shape)
                .background(Color(0xE6121219))
                .border(2.dp, AppColors.Accent, shape)
                .clickable { onSkip() }
                .padding(horizontal = 24.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(state.label(vm) + "  ▸▸", fontSize = 18.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
            Spacer(Modifier.width(14.dp))
            Text("OK", fontSize = 14.sp, color = AppColors.TextDim)
        }
    }
}

// ---- Movie/episode control row (TV remote; Alex's mockup: standard icons, Favorite + Download in the row) ----

enum class VodControl(val label: String) {
    PREV("Previous"), BACK("Back 10s"), PLAY("Pause"), AHEAD("Ahead 10s"), NEXT("Next episode"),
    FAVORITE("Favorite"), DOWNLOAD("Download"),
}

/** The buttons for this title: Previous/Next only with a season queue, Favorite/Download only for Jellyfin. */
fun vodControls(vm: AppViewModel, channel: Channel): List<VodControl> = buildList {
    val episodes = vm.playQueue.size > 1
    if (episodes) add(VodControl.PREV)
    add(VodControl.BACK); add(VodControl.PLAY); add(VodControl.AHEAD)
    if (episodes) add(VodControl.NEXT)
    if (vm.jellyfinItemId(channel) != null) {
        add(VodControl.FAVORITE)
        if (vm.vodPlaying(channel) != null) add(VodControl.DOWNLOAD)
    }
}

private fun playerIcon(name: String, stroke: List<String>, fill: List<String> = emptyList()): ImageVector {
    val b = ImageVector.Builder(name, 24.dp, 24.dp, 24f, 24f)
    for (p in fill) b.addPath(pathData = addPathNodes(p), fill = SolidColor(Color.White))
    for (p in stroke) b.addPath(
        pathData = addPathNodes(p), stroke = SolidColor(Color.White), strokeLineWidth = 2f,
        strokeLineCap = StrokeCap.Round, strokeLineJoin = StrokeJoin.Round,
    )
    return b.build()
}

private object PlayerIcons {
    val Prev = playerIcon("Prev", listOf("M6,5 V19", "M19,5 L9,12 L19,19 Z"))
    val Next = playerIcon("Next", listOf("M18,5 V19", "M5,5 L15,12 L5,19 Z"))
    val Back = playerIcon("Back10", listOf("M4,12 A8,8 0 1 0 6.4,6.3", "M4,4 V8 H8"))
    val Ahead = playerIcon("Ahead10", listOf("M20,12 A8,8 0 1 1 17.6,6.3", "M20,4 V8 H16"))
    val Pause = playerIcon("Pause", emptyList(), listOf("M6,5 H10 V19 H6 Z", "M14,5 H18 V19 H14 Z"))
    val Play = playerIcon("Play", emptyList(), listOf("M7,4.5 L20,12 L7,19.5 Z"))
    val Heart = playerIcon("Heart", listOf("M12,20 C12,20 3,14.5 3,8.5 A4.5,4.5 0 0 1 12,7 A4.5,4.5 0 0 1 21,8.5 C21,14.5 12,20 12,20 Z"))
    val HeartFilled = playerIcon("HeartFilled", emptyList(), listOf("M12,20 C12,20 3,14.5 3,8.5 A4.5,4.5 0 0 1 12,7 A4.5,4.5 0 0 1 21,8.5 C21,14.5 12,20 12,20 Z"))
    val Download = playerIcon("Download", listOf("M12,4 V15", "M7,10.5 L12,15.5 L17,10.5", "M5,20 H19"))
    val Done = playerIcon("Done", listOf("M5,12.5 L10,17.5 L19,7"))
}

/** One row of round buttons under the time bar. [focused] is the one the remote is on. */
@Composable
fun VodControlRow(vm: AppViewModel, channel: Channel, controls: List<VodControl>, focused: VodControl?, playing: Boolean) {
    Row(verticalAlignment = Alignment.Top) {
        controls.forEachIndexed { i, c ->
            if (c == VodControl.FAVORITE) {
                Box(Modifier.padding(top = 8.dp).width(1.dp).height(40.dp).background(Color(0x40FFFFFF)))
                Spacer(Modifier.width(18.dp))
            } else if (i > 0) Spacer(Modifier.width(18.dp))
            val record = if (c == VodControl.DOWNLOAD) vm.vodPlaying(channel)?.let { (it, ep) -> vm.downloadState(it, ep) } else null
            val label = when (c) {
                VodControl.PLAY -> if (playing) "Pause" else "Play"
                VodControl.DOWNLOAD -> when (record?.state) {
                    null -> "Download"
                    DownloadState.DONE -> "Downloaded"
                    DownloadState.PAUSED, DownloadState.FAILED -> "Resume"
                    else -> record.fraction?.let { "${(it * 100).toInt()}%" } ?: "Queued"
                }
                else -> c.label
            }
            val icon = when (c) {
                VodControl.PREV -> PlayerIcons.Prev
                VodControl.NEXT -> PlayerIcons.Next
                VodControl.BACK -> PlayerIcons.Back
                VodControl.AHEAD -> PlayerIcons.Ahead
                VodControl.PLAY -> if (playing) PlayerIcons.Pause else PlayerIcons.Play
                VodControl.FAVORITE -> if (vm.isVodFavorite(channel)) PlayerIcons.HeartFilled else PlayerIcons.Heart
                VodControl.DOWNLOAD -> if (record?.state == DownloadState.DONE) PlayerIcons.Done else PlayerIcons.Download
            }
            val size = when (c) { VodControl.PLAY -> 62.dp; VodControl.BACK, VodControl.AHEAD -> 52.dp; else -> 48.dp }
            val on = c == focused
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Box(
                    Modifier
                        .size(size)
                        .clip(CircleShape)
                        .background(if (on) AppColors.Accent.copy(alpha = 0.22f) else Color(0x1AFFFFFF))
                        .border(2.dp, if (on) AppColors.Accent else Color(0x22FFFFFF), CircleShape),
                    contentAlignment = Alignment.Center,
                ) {
                    val tint = if (c == VodControl.FAVORITE && vm.isVodFavorite(channel)) Color(0xFFFF6B8A) else Color.White
                    Icon(icon, contentDescription = label, tint = tint, modifier = Modifier.size(if (c == VodControl.PLAY) 26.dp else 22.dp))
                    if (c == VodControl.BACK || c == VodControl.AHEAD) {
                        Text("10", fontSize = 8.sp, fontWeight = FontWeight.Bold, color = Color.White, modifier = Modifier.padding(top = 2.dp))
                    }
                }
                Spacer(Modifier.height(5.dp))
                Text(label, fontSize = 12.sp, color = if (on) Color.White else AppColors.TextDim)
            }
        }
    }
}
