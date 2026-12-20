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
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.MimeTypes
import io.github.isochromic.tv.data.AudioLanguage
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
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
    /** "Skipped intro" for a moment after an automatic skip (null = nothing to show). */
    var notice by mutableStateOf<String?>(null)
        internal set
    /** Segments already skipped by themselves, so seeking back into one doesn't skip it again. */
    internal val autoSkipped = HashSet<Double>()

    /** In an episode's credits with another episode next, the button plays it instead. */
    fun label(vm: AppViewModel): String {
        val s = segment ?: return ""
        return if (s.kind == MediaSegment.Kind.OUTRO && hasNext(vm)) "Next episode" else s.kind.skipTitle
    }

    private fun hasNext(vm: AppViewModel) = vm.nextEpisode() != null

    /** Jumps past the segment (or to the next episode). Returns false when there was nothing to skip. */
    fun perform(vm: AppViewModel, seekTo: (Long) -> Unit): Boolean {
        val s = segment ?: return false
        segment = null
        if (s.kind == MediaSegment.Kind.OUTRO && vm.playNextEpisode()) Unit
        else seekTo((s.end * 1000).toLong())
        return true
    }

    /** Settings > Movies and Shows: intros (and recaps) and credits can skip by themselves. */
    internal fun wantsAuto(vm: AppViewModel, s: MediaSegment) = when (s.kind) {
        MediaSegment.Kind.INTRO, MediaSegment.Kind.RECAP -> vm.autoSkipIntros
        MediaSegment.Kind.OUTRO -> vm.autoSkipCredits
        else -> false
    }
}

/** Loads the times for what's playing (Jellyfin only) and follows the position twice a second. */
@Composable
fun rememberSkip(vm: AppViewModel, channel: Channel, position: () -> Long, seekTo: (Long) -> Unit): SkipState {
    val state = remember(channel.key) { SkipState() }
    LaunchedEffect(channel.key) {
        if (!channel.isVod) return@LaunchedEffect
        state.segments = vm.mediaSegments(channel)
        if (state.segments.isEmpty()) return@LaunchedEffect
        while (true) {
            val seg = MediaSegment.current(state.segments, position() / 1000.0)
            state.segment = seg
            if (seg != null && state.wantsAuto(vm, seg) && state.autoSkipped.add(seg.start)) {
                val next = seg.kind == MediaSegment.Kind.OUTRO && vm.nextEpisode() != null
                state.perform(vm, seekTo)
                if (next) return@LaunchedEffect
                state.notice = if (seg.kind == MediaSegment.Kind.OUTRO) "Skipped credits" else "Skipped ${seg.kind.skipTitle.removePrefix("Skip ")}"
            }
            delay(500)
        }
    }
    LaunchedEffect(state.notice) {
        if (state.notice != null) { delay(2_500); state.notice = null }
    }
    return state
}

/** Bottom-left note after an automatic skip. */
@Composable
fun SkipNotice(state: SkipState, modifier: Modifier) {
    val text = state.notice
    AnimatedVisibility(visible = text != null, enter = fadeIn(), exit = fadeOut(), modifier = modifier) {
        Text(
            "${text ?: ""}  ▸▸",
            fontSize = 16.sp, color = Color.White,
            modifier = Modifier.clip(RoundedCornerShape(percent = 50)).background(Color(0xCC121219))
                .padding(horizontal = 18.dp, vertical = 9.dp),
        )
    }
}

/**
 * End of an episode with another one next (Settings: Play next episode automatically): a card in the
 * bottom-right corner counts down and then plays it. OK plays it now, Back stays on this one.
 */
@Composable
fun UpNextCard(next: Channel, seconds: Int, modifier: Modifier, onPlay: () -> Unit) {
    val shape = RoundedCornerShape(18.dp)
    Column(
        modifier
            .width(380.dp)
            .clip(shape)
            .background(Color(0xF0121219))
            .border(2.dp, AppColors.Accent, shape)
            .clickable { onPlay() }
            .padding(horizontal = 22.dp, vertical = 16.dp),
    ) {
        Text("Next episode in $seconds", fontSize = 14.sp, color = AppColors.Accent, fontWeight = FontWeight.SemiBold)
        Spacer(Modifier.height(4.dp))
        Text(next.name, fontSize = 18.sp, color = Color.White, fontWeight = FontWeight.SemiBold, maxLines = 2)
        Spacer(Modifier.height(10.dp))
        Box(Modifier.fillMaxWidth().height(4.dp).clip(RoundedCornerShape(2.dp)).background(Color(0x33FFFFFF))) {
            Box(Modifier.fillMaxWidth(1f - seconds / UP_NEXT_SECONDS.toFloat()).height(4.dp).background(AppColors.Accent))
        }
        Spacer(Modifier.height(10.dp))
        Text("OK  Play now      BACK  Cancel", fontSize = 13.sp, color = AppColors.TextDim)
    }
}

const val UP_NEXT_SECONDS = 10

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
    AUDIO("Audio"), SUBTITLES("Subtitles"), FAVORITE("Favorite"), DOWNLOAD("Download"),
}

/** The buttons for this title: Next only with a season queue, Favorite/Download only for Jellyfin. */
fun vodControls(vm: AppViewModel, channel: Channel, hasSubtitles: Boolean, hasAudioChoice: Boolean = false): List<VodControl> = buildList {
    val episodes = vm.playQueue.size > 1 || vm.nextEpisode() != null
    add(VodControl.PREV) // also restarts the title (first press)
    add(VodControl.BACK); add(VodControl.PLAY); add(VodControl.AHEAD)
    if (episodes) add(VodControl.NEXT)
    if (hasAudioChoice) add(VodControl.AUDIO)
    if (hasSubtitles) add(VodControl.SUBTITLES)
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

internal object PlayerIcons {
    val Prev = playerIcon("Prev", listOf("M6,5 V19", "M19,5 L9,12 L19,19 Z"))
    val Next = playerIcon("Next", listOf("M18,5 V19", "M5,5 L15,12 L5,19 Z"))
    val Back = playerIcon("Back10", listOf("M4,12 A8,8 0 1 0 6.4,6.3", "M4,4 V8 H8"))
    val Ahead = playerIcon("Ahead10", listOf("M20,12 A8,8 0 1 1 17.6,6.3", "M20,4 V8 H16"))
    val Pause = playerIcon("Pause", emptyList(), listOf("M6,5 H10 V19 H6 Z", "M14,5 H18 V19 H14 Z"))
    val Play = playerIcon("Play", emptyList(), listOf("M7,4.5 L20,12 L7,19.5 Z"))
    val Heart = playerIcon("Heart", listOf("M12,20 C12,20 3,14.5 3,8.5 A4.5,4.5 0 0 1 12,7 A4.5,4.5 0 0 1 21,8.5 C21,14.5 12,20 12,20 Z"))
    val HeartFilled = playerIcon("HeartFilled", emptyList(), listOf("M12,20 C12,20 3,14.5 3,8.5 A4.5,4.5 0 0 1 12,7 A4.5,4.5 0 0 1 21,8.5 C21,14.5 12,20 12,20 Z"))
    val Download = playerIcon("Download", listOf("M12,4 V15", "M7,10.5 L12,15.5 L17,10.5", "M5,20 H19"))
    val Subtitles = playerIcon("Subtitles", listOf(
        "M4,6 H20 A1.5,1.5 0 0 1 21.5,7.5 V16.5 A1.5,1.5 0 0 1 20,18 H4 A1.5,1.5 0 0 1 2.5,16.5 V7.5 A1.5,1.5 0 0 1 4,6 Z",
        "M10.5,10.2 A2.2,2.2 0 1 0 10.5,13.8", "M17,10.2 A2.2,2.2 0 1 0 17,13.8",
    ))
    val Audio = playerIcon("Audio", listOf(
        "M4,9.5 H7.5 L12,5.5 V18.5 L7.5,14.5 H4 Z",
        "M15.5,9 A4,4 0 0 1 15.5,15", "M18,6.5 A7.5,7.5 0 0 1 18,17.5",
    ))
    val Done = playerIcon("Done", listOf("M5,12.5 L10,17.5 L19,7"))
    val DownloadSeason = playerIcon("DownloadSeason", listOf("M12,3 V12", "M8,8.5 L12,12.5 L16,8.5", "M5,16 H19", "M5,20 H19"))
    val Shuffle = playerIcon("Shuffle", listOf(
        "M3.5,7 H7 C11,7 13,17 17,17 H20", "M3.5,17 H7 C11,17 13,7 17,7 H20",
        "M17.5,4.5 L20,7 L17.5,9.5", "M17.5,14.5 L20,17 L17.5,19.5",
    ))
    val Eye = playerIcon("Eye", listOf(
        "M2.5,12 C5,7 8.5,5 12,5 C15.5,5 19,7 21.5,12 C19,17 15.5,19 12,19 C8.5,19 5,17 2.5,12 Z",
        "M12,9 A3,3 0 1 1 11.99,9 Z",
    ))
    val Restart = playerIcon("Restart", listOf("M4,12 A8,8 0 1 0 6.4,6.3", "M4,4 V8 H8"))
}

/** One row of round buttons under the time bar. [focused] is the one the remote is on. */
@Composable
fun VodControlRow(vm: AppViewModel, channel: Channel, controls: List<VodControl>, focused: VodControl?, playing: Boolean) {
    Row(verticalAlignment = Alignment.Top) {
        controls.forEachIndexed { i, c ->
            if (c >= VodControl.AUDIO && (i == 0 || controls[i - 1] < VodControl.AUDIO)) {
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
                VodControl.AUDIO -> PlayerIcons.Audio
                VodControl.SUBTITLES -> PlayerIcons.Subtitles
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

// ---- Subtitles (text tracks in the file; ExoPlayer draws them in PlayerView's subtitle view) ----

/** One subtitle choice; [group] null = Off. */
class SubTrack(val label: String, val group: Tracks.Group?, val index: Int, val language: String?)

/** Off, then every subtitle track the player can show, named by language ("English (forced)"). */
fun subtitleChoices(tracks: Tracks): List<SubTrack> {
    val out = mutableListOf(SubTrack("Off", null, -1, null))
    var n = 0
    for (g in tracks.groups) {
        if (g.type != C.TRACK_TYPE_TEXT) continue
        for (i in 0 until g.length) {
            if (!g.isTrackSupported(i)) continue
            n++
            val f = g.getTrackFormat(i)
            val lang = f.language?.takeIf { it.isNotBlank() && it != C.LANGUAGE_UNDETERMINED }
            val langName = lang?.let { java.util.Locale.forLanguageTag(it).getDisplayLanguage(java.util.Locale.getDefault()).ifBlank { null } }
            var name = f.label?.takeIf { it.isNotBlank() } ?: langName ?: "Subtitles $n"
            if (f.selectionFlags and C.SELECTION_FLAG_FORCED != 0 && !name.contains("forced", true)) name += " (forced)"
            out += SubTrack(name, g, i, lang)
        }
    }
    return out
}

/** Index in [choices] of what's showing (0 = Off). */
fun selectedSubtitle(choices: List<SubTrack>): Int =
    choices.indexOfFirst { it.group != null && it.group.isTrackSelected(it.index) }.coerceAtLeast(0)

/** Shows [choice] (or none). The language is kept as the preference, so the next episode starts with it. */
fun applySubtitle(player: Player, choice: SubTrack) {
    val b = player.trackSelectionParameters.buildUpon().clearOverridesOfType(C.TRACK_TYPE_TEXT)
    val g = choice.group
    if (g == null) {
        b.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
    } else {
        b.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
            .setOverrideForType(TrackSelectionOverride(g.mediaTrackGroup, choice.index))
            .setPreferredTextLanguage(choice.language)
    }
    player.trackSelectionParameters = b.build()
}

/** The small list above the Subtitles button. */
@Composable
fun SubtitleList(choices: List<SubTrack>, selected: Int, focused: Int, modifier: Modifier = Modifier) =
    TrackPickList(choices.map { it.label to null }, selected, focused, modifier)

/** The small list above the Audio or Subtitles button: (name, smaller detail) rows. On tablets [onPick] makes
 *  the rows tappable. */
@Composable
fun TrackPickList(
    rows: List<Pair<String, String?>>, selected: Int, focused: Int, modifier: Modifier = Modifier,
    onPick: ((Int) -> Unit)? = null,
) {
    // Long lists (some files have 10+ tracks) scroll, keeping the focused row in view.
    val state = rememberLazyListState()
    LaunchedEffect(focused) {
        val visible = state.layoutInfo.visibleItemsInfo
        val first = visible.firstOrNull()?.index ?: 0
        val last = visible.lastOrNull()?.index ?: 0
        if (focused < first + 1 || focused > last - 1) state.animateScrollToItem((focused - 3).coerceAtLeast(0))
    }
    LazyColumn(
        modifier
            .width(240.dp)
            .heightIn(max = 340.dp)
            .clip(RoundedCornerShape(12.dp))
            .background(Color(0xEE121218))
            .border(1.dp, Color(0xFF2A2A34), RoundedCornerShape(12.dp)),
        state = state,
        contentPadding = PaddingValues(6.dp),
    ) {
        itemsIndexed(rows) { i, (label, detail) ->
            val on = i == focused
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(8.dp))
                    .then(if (onPick != null) Modifier.clickable { onPick(i) } else Modifier)
                    .background(if (on) AppColors.Accent.copy(alpha = 0.16f) else Color.Transparent)
                    .border(2.dp, if (on) AppColors.Accent else Color.Transparent, RoundedCornerShape(8.dp))
                    .padding(horizontal = 12.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text(label, fontSize = 14.sp, color = Color.White, maxLines = 1)
                    if (detail != null) Text(detail, fontSize = 11.sp, color = AppColors.TextDim, maxLines = 1)
                }
                if (i == selected) Text("✓", fontSize = 14.sp, color = AppColors.Accent)
            }
        }
    }
}

// ---- Audio tracks (Settings > Playback > Audio language picks the first one; the Audio button switches) ----

/** One audio track the player can play. */
class AudioChoice(
    val label: String, val detail: String?, val group: Tracks.Group, val index: Int,
    val language: String?, val isDefault: Boolean, val isCommentary: Boolean,
)

/** Every audio track the player can play, named by language in English ("Spanish · Commentary", "AC3 5.1"). */
fun audioChoices(tracks: Tracks): List<AudioChoice> {
    val out = mutableListOf<AudioChoice>()
    var n = 0
    for (g in tracks.groups) {
        if (g.type != C.TRACK_TYPE_AUDIO) continue
        for (i in 0 until g.length) {
            if (!g.isTrackSupported(i)) continue
            n++
            val f = g.getTrackFormat(i)
            val lang = AudioLanguage.code(f.language)
            val commentary = f.roleFlags and C.ROLE_FLAG_COMMENTARY != 0 || f.label?.contains("commentary", true) == true
            var name = AudioLanguage.name(f.language) ?: f.label?.takeIf { it.isNotBlank() } ?: "Track $n"
            if (commentary) name += " · Commentary"
            val codec = when (f.sampleMimeType) {
                MimeTypes.AUDIO_AC3 -> "AC3"
                MimeTypes.AUDIO_E_AC3 -> "EAC3"
                MimeTypes.AUDIO_E_AC3_JOC -> "Atmos"
                MimeTypes.AUDIO_AC4 -> "AC4"
                MimeTypes.AUDIO_AAC -> "AAC"
                MimeTypes.AUDIO_DTS, MimeTypes.AUDIO_DTS_EXPRESS -> "DTS"
                MimeTypes.AUDIO_DTS_HD -> "DTS-HD"
                MimeTypes.AUDIO_TRUEHD -> "TrueHD"
                MimeTypes.AUDIO_OPUS -> "Opus"
                MimeTypes.AUDIO_FLAC -> "FLAC"
                MimeTypes.AUDIO_MPEG -> "MP3"
                MimeTypes.AUDIO_VORBIS -> "Vorbis"
                else -> null
            }
            val ch = f.channelCount.takeIf { it > 0 }?.let {
                when (it) { 1 -> "Mono"; 2 -> "Stereo"; 6 -> "5.1"; 8 -> "7.1"; else -> "$it ch" }
            }
            val detail = listOfNotNull(codec, ch).joinToString(" ").ifEmpty { null }
            out += AudioChoice(name, detail, g, i, lang, f.selectionFlags and C.SELECTION_FLAG_DEFAULT != 0, commentary)
        }
    }
    return out
}

/** Index in [choices] of what's playing. */
fun selectedAudio(choices: List<AudioChoice>): Int =
    choices.indexOfFirst { it.group.isTrackSelected(it.index) }.coerceAtLeast(0)

/** The track to start with: the first in [preferred] (skipping commentary when there's another), the file's
 *  default among those, else null (leave the file's own default playing). Same rule as iOS `AudioLanguage.best`. */
fun bestAudio(choices: List<AudioChoice>, preferred: String?): AudioChoice? {
    val want = AudioLanguage.code(preferred) ?: return null
    val matching = choices.filter { it.language == want }
    if (matching.isEmpty()) return null
    val pool = matching.filter { !it.isCommentary }.ifEmpty { matching }
    return pool.firstOrNull { it.isDefault } ?: pool.first()
}

/** Plays [choice]. With [remember] its language becomes the preference, so the next episode starts with it. */
fun applyAudio(player: Player, choice: AudioChoice, remember: Boolean = true) {
    val b = player.trackSelectionParameters.buildUpon()
        .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
        .setOverrideForType(TrackSelectionOverride(choice.group.mediaTrackGroup, choice.index))
    if (remember && choice.language != null) b.setPreferredAudioLanguage(choice.language)
    player.trackSelectionParameters = b.build()
}
