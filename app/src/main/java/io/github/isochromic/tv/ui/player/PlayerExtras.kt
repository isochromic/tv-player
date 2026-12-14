package io.github.isochromic.tv.ui.player

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
