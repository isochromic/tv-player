package io.github.isochromic.tv.ui.player

import android.content.Context
import android.graphics.Color as AndroidColor
import android.view.KeyEvent
import android.view.ViewGroup
import androidx.activity.compose.BackHandler
import androidx.annotation.OptIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import io.github.isochromic.tv.ui.LocalTouchMode
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import androidx.tv.material3.Text
import coil.compose.AsyncImage
import io.github.isochromic.tv.AppViewModel
import io.github.isochromic.tv.data.AudioLanguage
import io.github.isochromic.tv.data.Channel
import io.github.isochromic.tv.data.DownloadState
import io.github.isochromic.tv.data.USER_AGENT
import io.github.isochromic.tv.ui.DownloadPanel
import io.github.isochromic.tv.ui.AppColors
import io.github.isochromic.tv.ui.formatTime
import io.github.isochromic.tv.ui.clockTime
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient

private const val MAX_RETRIES = 6

@OptIn(UnstableApi::class)
private fun buildPlayer(context: Context, dataSource: OkHttpDataSource.Factory, audioLanguage: String): ExoPlayer {
    // DefaultDataSource also opens downloaded files (file://); the network goes through OkHttp.
    val mediaSources = DefaultMediaSourceFactory(context)
        .setDataSourceFactory(androidx.media3.datasource.DefaultDataSource.Factory(context, dataSource))
    val loadControl = DefaultLoadControl.Builder()
        .setBufferDurationsMs(20_000, 60_000, 1_500, 3_000)
        .build()
    // EXTENSION_RENDERER_MODE_ON: the box's own decoders first, FFmpeg for audio it can't play
    // (DTS, TrueHD...), which otherwise leaves movies silent.
    val renderers = DefaultRenderersFactory(context)
        .setEnableDecoderFallback(true)
        .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON)
    return ExoPlayer.Builder(context, renderers)
        .setMediaSourceFactory(mediaSources)
        .setLoadControl(loadControl)
        .build()
        .apply {
            playWhenReady = true
            // Settings > Playback > Audio language (English unless changed; "" = the file's own default).
            AudioLanguage.code(audioLanguage)?.let {
                trackSelectionParameters = trackSelectionParameters.buildUpon().setPreferredAudioLanguage(it).build()
            }
        }
}

@OptIn(UnstableApi::class)
@Composable
fun PlayerScreen(vm: AppViewModel, modifier: Modifier = Modifier) {
    val channel = vm.currentChannel ?: return
    val mini = vm.playerMini
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    // Kept so each channel can set its own connection details (some M3U channels need them).
    val dataSource = remember { OkHttpDataSource.Factory(vm.http).setUserAgent(USER_AGENT) }
    val player = remember { buildPlayer(context, dataSource, vm.audioLanguage) }
    // Jellyfin: Skip intro / recap / credits (PlayerExtras.kt).
    val skip = rememberSkip(vm, channel, { player.currentPosition }) { player.seekTo(it) }
    val focus = remember { FocusRequester() }

    var status by remember { mutableStateOf("") }
    var failed by remember { mutableStateOf(false) }
    var retries by remember { mutableIntStateOf(0) }
    var showInfo by remember { mutableStateOf(true) }
    var infoToken by remember { mutableIntStateOf(0) }
    var firstStart by remember { mutableStateOf(true) }
    var retryJob by remember { mutableStateOf<Job?>(null) }
    var paused by remember { mutableStateOf(false) }
    // Movies and episodes: where you are, for the seek bar and for resuming later.
    var vodPos by remember { mutableLongStateOf(0L) }
    var vodDur by remember { mutableLongStateOf(0L) }
    var ended by remember { mutableStateOf(false) }
    // End of an episode with Play next episode automatically on: the episode coming up and the countdown.
    var upNext by remember { mutableStateOf<Channel?>(null) }
    var upNextSecs by remember { mutableIntStateOf(0) }
    // Movies and episodes on the TV: the button the remote is on in the control row (null = row not in use).
    var rowFocus by remember { mutableStateOf<VodControl?>(null) }
    // Movies and episodes on the TV: the remote is on the time bar (◀▶ scrub, ▼ goes to the control row).
    var barFocus by remember { mutableStateOf(false) }
    // Subtitles: the tracks in the file, and the list above the Subtitles button (open = row in it).
    var tracks by remember { mutableStateOf(Tracks.EMPTY) }
    var subsFocus by remember { mutableStateOf<Int?>(null) }
    val subChoices = remember(tracks) { subtitleChoices(tracks) }
    val hasSubs = subChoices.size > 1
    // Audio: the tracks in the file and the list above the Audio button (shown with 2+ tracks).
    var audioFocus by remember { mutableStateOf<Int?>(null) }
    // Live TV on the remote: the button the remote is on beside the channel info (◀▶ reach them), null = none.
    var liveFocus by remember { mutableStateOf<LiveControl?>(null) }
    val audioList = remember(tracks) { audioChoices(tracks) }
    val hasAudio = audioList.size > 1
    // A hand pick's language carries to later episodes until playback stops (the player is new each time).
    var audioPick by remember { mutableStateOf<String?>(null) }
    var audioCheckedFor by remember { mutableStateOf<String?>(null) }
    // Once per title: start on the preferred language's main track (ExoPlayer's own choice can be a commentary).
    LaunchedEffect(audioList) {
        val c = vm.currentChannel ?: return@LaunchedEffect
        val id = c.playlistId + "/" + c.streamId
        if (audioList.isEmpty() || audioCheckedFor == id) return@LaunchedEffect
        audioCheckedFor = id
        bestAudio(audioList, audioPick ?: vm.audioLanguage)?.let {
            if (!it.group.isTrackSelected(it.index)) applyAudio(player, it, remember = false)
        }
    }
    fun pickAudio(at: Int) {
        val choice = audioList.getOrNull(at) ?: return
        applyAudio(player, choice)
        audioPick = choice.language
    }

    // The title that ended, by key (`ended` stays on for a moment after moving to another one).
    var endedKey by remember { mutableStateOf<String?>(null) }

    fun showOverlay() {
        showInfo = true
        infoToken++
    }

    fun setPaused(value: Boolean) {
        paused = value
        player.playWhenReady = !value
        showOverlay()
    }

    fun start() {
        retryJob?.cancel()
        failed = false
        retries = 0
        paused = false
        ended = false
        upNext = null
        val item = vm.mediaItem(channel)
        if (item == null) {
            failed = true
            status = "This channel's playlist is missing."
            return
        }
        val (userAgent, headers) = vm.streamHeaders(channel)
        dataSource.setUserAgent(userAgent ?: USER_AGENT)
        dataSource.setDefaultRequestProperties(headers)
        if (channel.isVod) {
            // Picks up a few seconds before where you stopped last time.
            vodPos = vm.vodStartMs(channel)
            vodDur = 0L
            player.setMediaItem(item, vodPos)
        } else {
            player.setMediaItem(item)
        }
        player.prepare()
        player.playWhenReady = true
    }

    DisposableEffect(player) {
        val listener = object : Player.Listener {
            override fun onPlaybackStateChanged(state: Int) {
                when (state) {
                    Player.STATE_BUFFERING -> if (!failed) status = if (retries > 0) "Reconnecting…" else "Loading…"
                    Player.STATE_READY -> { status = ""; retries = 0 }
                    Player.STATE_ENDED -> {
                        if (vm.currentChannel?.isVod == true) {
                            // A movie or episode reached its end.
                            ended = true
                            endedKey = vm.currentChannel?.key
                            status = "Finished"
                            showOverlay()
                            if (vm.autoplayNext) vm.nextEpisode()?.let { upNext = it; upNextSecs = UP_NEXT_SECONDS }
                        } else {
                            // Live streams shouldn't end; treat it as a dropped connection.
                            scope.launch { delay(500); player.prepare() }
                        }
                    }
                    else -> Unit
                }
            }

            override fun onTracksChanged(t: Tracks) { tracks = t }

            override fun onPlayerError(error: PlaybackException) {
                if (error.errorCode == PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW) {
                    player.seekToDefaultPosition()
                    player.prepare()
                    return
                }
                if (retries < MAX_RETRIES) {
                    retries++
                    status = "Reconnecting… ($retries)"
                    retryJob = scope.launch {
                        delay(1_000L * retries)
                        player.prepare()
                    }
                } else {
                    failed = true
                    status = if (vm.currentChannel?.isVod == true) "This title isn't playing. Press OK to try again."
                    else "This channel isn't responding. Press OK to try again."
                    showOverlay()
                }
            }
        }
        player.addListener(listener)
        onDispose {
            retryJob?.cancel()
            player.removeListener(listener)
            player.release()
        }
    }

    // Change channel. The short delay lets you press up/down several times
    // quickly without starting every stream along the way.
    LaunchedEffect(channel.key) {
        showOverlay()
        if (firstStart) {
            firstStart = false
        } else {
            player.stop()
            status = "Loading…"
            delay(400)
        }
        start()
    }

    // Guide info for the info bar.
    LaunchedEffect(channel.key) { if (!channel.isVod) vm.ensureEpg(channel) }

    // Movies and episodes: track the position each second and save it every 10 seconds, and once
    // more when you leave it (another episode, Back again, or the app closing).
    LaunchedEffect(channel.key) {
        if (!channel.isVod) return@LaunchedEffect
        var pos = 0L
        var dur = 0L
        var ticks = 0
        try {
            while (true) {
                delay(1_000)
                val d = player.duration
                if (d > 0 && player.playbackState != Player.STATE_IDLE) {
                    pos = player.currentPosition
                    dur = d
                    vodPos = pos
                    vodDur = dur
                    if (++ticks % 10 == 0) vm.vodProgress(channel, pos, dur)
                }
            }
        } finally {
            if (dur > 0) vm.vodProgress(channel, if (ended) dur else pos, dur)
        }
    }

    fun seekBy(deltaMs: Long) {
        val d = player.duration
        if (d <= 0) return
        val target = (player.currentPosition + deltaMs).coerceIn(0L, (d - 1_000).coerceAtLeast(0L))
        player.seekTo(target)
        vodPos = target
        if (ended && target < d - 1_000) {
            ended = false
            status = ""
            setPaused(false)
        }
        showOverlay()
    }

    // Counts down, then plays the next episode (OK plays it at once, Back or any other key cancels).
    LaunchedEffect(upNext) {
        if (upNext == null) return@LaunchedEffect
        while (upNextSecs > 0) { delay(1_000); upNextSecs-- }
        upNext = null
        vm.playNextEpisode()
    }

    // Continue watching lines up the next episodes a moment after it starts: if this one had already ended, go on now.
    LaunchedEffect(vm.playQueue) {
        if (ended && endedKey == vm.currentChannel?.key && upNext == null && vm.autoplayNext) vm.nextEpisode()?.let { upNext = it; upNextSecs = UP_NEXT_SECONDS }
    }

    LaunchedEffect(infoToken) {
        delay(5_000)
        if (!failed && !paused) showInfo = false
    }
    LaunchedEffect(showInfo) { if (!showInfo) { rowFocus = null; subsFocus = null; audioFocus = null; liveFocus = null; barFocus = false } }
    // The Download picker opened from the control row hands the remote back when it closes.
    LaunchedEffect(vm.downloadTarget == null) {
        if (vm.downloadTarget == null && !mini) runCatching { focus.requestFocus() }
    }

    // Full screen takes the remote; the small window leaves it to the screen behind.
    LaunchedEffect(mini) {
        if (!mini) {
            runCatching { focus.requestFocus() }
            showOverlay()
        }
    }

    val touch = LocalTouchMode.current
    // Live TV shrinks to the small window. On a TV a movie or episode stops (its spot is saved) and the page behind
    // it shows again; on touch tablets it shrinks to the small window like live TV (Alex, Dec 2026).
    BackHandler(enabled = !mini) { if (channel.isVod && !touch) vm.stopPlayback() else vm.minimizePlayer() }
    // Movies/episodes on the remote: Back first hides the controls, the next Back stops (Alex, Dec 2026).
    BackHandler(enabled = !mini && channel.isVod && !touch && showInfo) { showInfo = false }
    BackHandler(enabled = !mini && subsFocus != null) { subsFocus = null }
    BackHandler(enabled = !mini && audioFocus != null) { audioFocus = null }
    // Kid lock (tablets, Alex Dec 2026): every touch is ignored until the lock badge is held for 2 seconds,
    // and Back does nothing (it just shows the badge).
    var locked by remember { mutableStateOf(false) }
    var lockPoke by remember { mutableIntStateOf(0) }
    LaunchedEffect(mini) { if (mini) locked = false }
    BackHandler(enabled = !mini && locked) { lockPoke++ }

    val upDelta = if (vm.invertKeys) 1 else -1

    fun playPause() {
        when {
            failed -> { start(); showOverlay() }
            ended -> { player.seekTo(0); ended = false; status = ""; setPaused(false) }
            else -> setPaused(!paused)
        }
    }

    // Previous: back to the start of this episode first; pressed again near the start, the episode before.
    fun previousOrRestart() {
        if (player.currentPosition > 5_000 || vm.playIndex <= 0) seekBy(-player.currentPosition) else vm.zap(-1)
    }

    fun activate(c: VodControl) {
        when (c) {
            VodControl.PREV -> previousOrRestart()
            VodControl.NEXT -> vm.playNextEpisode()
            VodControl.BACK -> seekBy(-10_000)
            VodControl.AHEAD -> seekBy(10_000)
            VodControl.PLAY -> playPause()
            VodControl.AUDIO -> audioFocus = selectedAudio(audioList)
            VodControl.SUBTITLES -> subsFocus = selectedSubtitle(subChoices)
            VodControl.FAVORITE -> vm.toggleVodFavorite(channel)
            VodControl.DOWNLOAD -> {
                val (item, episode) = vm.vodPlaying(channel) ?: return
                val r = vm.downloadState(item, episode)
                when (r?.state) {
                    null -> vm.downloadTarget = item to episode
                    DownloadState.PAUSED, DownloadState.FAILED -> vm.resumeDownload(r)
                    else -> {}
                }
            }
        }
        showOverlay()
    }

    Box(
        modifier
            .background(Color.Black)
            .focusRequester(focus)
            .focusable(enabled = !mini)
            .onPreviewKeyEvent { e ->
                if (mini) return@onPreviewKeyEvent false
                val code = e.nativeKeyEvent.keyCode
                val isDown = e.type == KeyEventType.KeyDown
                // The Download picker is open over the player: let it have the keys.
                if (vm.downloadTarget != null) return@onPreviewKeyEvent false
                // Next episode countdown: OK plays it now, Back stays here, any other key cancels and acts.
                if (upNext != null) {
                    when (code) {
                        KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER,
                        KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_MEDIA_PLAY -> {
                            if (isDown) { upNext = null; vm.playNextEpisode() }
                            return@onPreviewKeyEvent true
                        }
                        KeyEvent.KEYCODE_BACK -> {
                            if (isDown) { upNext = null; showOverlay() }
                            return@onPreviewKeyEvent true
                        }
                        else -> upNext = null
                    }
                }
                // The audio list is open: ▲▼ move, OK picks, anything else closes it.
                audioFocus?.let { at ->
                    // Back goes to the BackHandler, which closes the list (only key-up reaches it).
                    if (code == KeyEvent.KEYCODE_BACK) return@onPreviewKeyEvent false
                    if (!isDown) return@onPreviewKeyEvent true
                    when (code) {
                        KeyEvent.KEYCODE_DPAD_UP -> audioFocus = (at - 1).coerceAtLeast(0)
                        KeyEvent.KEYCODE_DPAD_DOWN -> audioFocus = (at + 1).coerceAtMost(audioList.size - 1)
                        KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> {
                            pickAudio(at)
                            audioFocus = null
                        }
                        KeyEvent.KEYCODE_BACK -> return@onPreviewKeyEvent false
                        else -> audioFocus = null
                    }
                    showOverlay()
                    return@onPreviewKeyEvent true
                }
                // The subtitle list is open: ▲▼ move, OK picks, anything else closes it.
                subsFocus?.let { at ->
                    // Back goes to the BackHandler, which closes the list (only key-up reaches it).
                    if (code == KeyEvent.KEYCODE_BACK) return@onPreviewKeyEvent false
                    if (!isDown) return@onPreviewKeyEvent true
                    when (code) {
                        KeyEvent.KEYCODE_DPAD_UP -> subsFocus = (at - 1).coerceAtLeast(0)
                        KeyEvent.KEYCODE_DPAD_DOWN -> subsFocus = (at + 1).coerceAtMost(subChoices.size - 1)
                        KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> {
                            subChoices.getOrNull(at)?.let { applySubtitle(player, it) }
                            subsFocus = null
                        }
                        KeyEvent.KEYCODE_BACK -> return@onPreviewKeyEvent false
                        else -> subsFocus = null
                    }
                    showOverlay()
                    return@onPreviewKeyEvent true
                }
                if (channel.isVod) {
                    // Movies and episodes (Alex, Dec 2026, like Wholphin): ▼ goes to the time bar, ▼ again to the
                    // control row, ▲ back up; ◀▶ scrub on the time bar (10s, faster while held) or move along the
                    // row; OK pauses. CH+/CH− (and the remote's ⏮⏭ keys) change episode.
                    val handled = when (code) {
                        KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_DPAD_RIGHT -> {
                            if (isDown) {
                                val rf = rowFocus
                                val left = code == KeyEvent.KEYCODE_DPAD_LEFT
                                if (!touch && rf != null && showInfo) {
                                    // In the control row: move along it.
                                    val list = vodControls(vm, channel, hasSubs, hasAudio)
                                    val at = list.indexOf(rf).coerceAtLeast(0)
                                    rowFocus = list[(at + if (left) -1 else 1).coerceIn(0, list.size - 1)]
                                    showOverlay()
                                } else {
                                    val step = if (e.nativeKeyEvent.repeatCount > 4) 30_000L else 10_000L
                                    seekBy(if (left) -step else step)
                                    if (!touch) barFocus = true
                                }
                            }
                            true
                        }
                        KeyEvent.KEYCODE_DPAD_UP, KeyEvent.KEYCODE_DPAD_DOWN -> {
                            if (isDown) {
                                val down = code == KeyEvent.KEYCODE_DPAD_DOWN
                                val inRow = !touch && rowFocus != null && showInfo
                                val onBar = barFocus && showInfo
                                when {
                                    down && inRow -> {}
                                    down && onBar && !touch -> { barFocus = false; rowFocus = VodControl.PLAY }
                                    !down && inRow -> { rowFocus = null; barFocus = true }
                                    !down && onBar -> { barFocus = false; showInfo = false }
                                    else -> { rowFocus = null; barFocus = true }
                                }
                                if (showInfo || !onBar || down) showOverlay()
                            }
                            true
                        }
                        KeyEvent.KEYCODE_MEDIA_PREVIOUS -> { if (isDown) previousOrRestart(); true }
                        KeyEvent.KEYCODE_MEDIA_NEXT -> { if (isDown) vm.playNextEpisode(); true }
                        KeyEvent.KEYCODE_MEDIA_REWIND -> { if (isDown) seekBy(-10_000); true }
                        KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> { if (isDown) seekBy(10_000); true }
                        KeyEvent.KEYCODE_CHANNEL_UP, KeyEvent.KEYCODE_CHANNEL_DOWN -> {
                            if (isDown) {
                                val up = code == KeyEvent.KEYCODE_CHANNEL_UP
                                when {
                                    up && vm.playNextEpisode() -> {}
                                    !up && vm.playQueue.size > 1 -> vm.zap(-1)
                                    else -> showOverlay()
                                }
                            }
                            true
                        }
                        KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER,
                        KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_SPACE -> {
                            if (isDown && e.nativeKeyEvent.repeatCount == 0) {
                                val rf = rowFocus?.takeIf { code != KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE && showInfo && !touch }
                                when {
                                    rf != null -> activate(rf)
                                    code != KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE && !paused && !failed && !ended &&
                                        skip.perform(vm) { player.seekTo(it); vodPos = it } -> showOverlay()
                                    failed -> { start(); showOverlay() }
                                    ended -> { player.seekTo(0); ended = false; status = ""; setPaused(false) }
                                    else -> setPaused(!paused)
                                }
                                // OK brings up the control row, on Play/Pause (on the time bar it stays there).
                                if (rf == null && !touch && code != KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE && !(barFocus && showInfo)) {
                                    rowFocus = VodControl.PLAY
                                    barFocus = false
                                }
                            }
                            true
                        }
                        // Jellyfin: MENU marks the movie or show as a favorite on the server.
                        KeyEvent.KEYCODE_MENU -> { if (isDown) { vm.toggleVodFavorite(channel); showOverlay() }; true }
                        else -> null
                    }
                    if (handled != null) return@onPreviewKeyEvent handled
                }
                val liveButtons = liveControls(hasAudio)
                when (code) {
                    KeyEvent.KEYCODE_DPAD_UP -> { if (isDown) { liveFocus = null; vm.zap(upDelta) }; true }
                    KeyEvent.KEYCODE_DPAD_DOWN -> { if (isDown) { liveFocus = null; vm.zap(-upDelta) }; true }
                    KeyEvent.KEYCODE_CHANNEL_UP -> { if (isDown) vm.zap(1); true }
                    KeyEvent.KEYCODE_CHANNEL_DOWN -> { if (isDown) vm.zap(-1); true }
                    KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER,
                    KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_SPACE -> {
                        if (isDown && e.nativeKeyEvent.repeatCount == 0) {
                            val lf = liveFocus?.takeIf { code != KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE && showInfo && !touch }
                            when {
                                lf == LiveControl.FAVORITE -> { vm.toggleFavorite(channel); showOverlay() }
                                lf == LiveControl.AUDIO -> { audioFocus = selectedAudio(audioList); showOverlay() }
                                failed -> { start(); showOverlay() }
                                else -> setPaused(!paused)
                            }
                        }
                        true
                    }
                    KeyEvent.KEYCODE_MEDIA_PLAY -> { if (isDown) { if (failed) start() else setPaused(false) }; true }
                    KeyEvent.KEYCODE_MEDIA_PAUSE -> { if (isDown && !failed) setPaused(true); true }
                    KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_DPAD_RIGHT -> {
                        if (isDown) {
                            // ◀▶ move along the buttons beside the channel info (Favorite, Audio); the first press
                            // (or one while the info is hidden) brings up the info on Favorite.
                            val lf = liveFocus
                            liveFocus = when {
                                touch -> null
                                lf == null || !showInfo -> LiveControl.FAVORITE
                                else -> {
                                    val at = liveButtons.indexOf(lf).coerceAtLeast(0)
                                    val next = at + if (code == KeyEvent.KEYCODE_DPAD_LEFT) -1 else 1
                                    if (next < 0) null else liveButtons[next.coerceAtMost(liveButtons.size - 1)]
                                }
                            }
                            showOverlay()
                        }
                        true
                    }
                    KeyEvent.KEYCODE_INFO -> { if (isDown) showOverlay(); true }
                    KeyEvent.KEYCODE_MENU -> {
                        if (isDown) { vm.toggleFavorite(channel); showOverlay() }
                        true
                    }
                    else -> false
                }
            }
    ) {
        AndroidView(
            modifier = Modifier.fillMaxSize(),
            factory = { ctx ->
                PlayerView(ctx).apply {
                    layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                    useController = false
                    isFocusable = false
                    isFocusableInTouchMode = false
                    descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
                    keepScreenOn = true
                    resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                    setShutterBackgroundColor(AndroidColor.BLACK)
                    this.player = player
                }
            },
        )

        if (!mini) {
            val skipBottom = when { !showInfo -> 48.dp; channel.isVod && !touch -> 280.dp; else -> 190.dp }
            SkipButton(vm, skip, Modifier.align(Alignment.BottomEnd).padding(end = 48.dp, bottom = skipBottom)) {
                skip.perform(vm) { player.seekTo(it); vodPos = it }
            }
            SkipNotice(skip, Modifier.align(Alignment.BottomEnd).padding(end = 48.dp, bottom = skipBottom))
            upNext?.let { next ->
                UpNextCard(next, upNextSecs, Modifier.align(Alignment.BottomEnd).padding(end = 48.dp, bottom = skipBottom)) {
                    upNext = null
                    vm.playNextEpisode()
                }
            }
        }

        if (paused && !mini && !touch) {
            Box(
                Modifier
                    .align(Alignment.Center)
                    .clip(RoundedCornerShape(40.dp))
                    .background(Color(0xAA000000))
                    .padding(horizontal = 36.dp, vertical = 18.dp)
            ) {
                Text("❚❚  Paused", fontSize = 26.sp, color = Color.White, fontWeight = FontWeight.SemiBold)
            }
        }

        if (status.isNotEmpty() && !showInfo && !paused && !mini) {
            Text(
                status,
                fontSize = 15.sp,
                color = Color.White,
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(28.dp)
                    .clip(RoundedCornerShape(16.dp))
                    .background(Color(0xAA000000))
                    .padding(horizontal = 14.dp, vertical = 6.dp),
            )
        }

        AnimatedVisibility(
            visible = showInfo && !mini,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.align(Alignment.BottomCenter),
        ) {
            Box(
                Modifier
                    .fillMaxWidth()
                    .background(Brush.verticalGradient(listOf(Color.Transparent, Color(0xE6000000))))
                    .padding(start = 48.dp, end = 48.dp, top = 80.dp, bottom = 36.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(
                        Modifier
                            .size(width = 128.dp, height = 72.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(Color(0x33FFFFFF)),
                        contentAlignment = Alignment.Center,
                    ) {
                        if (channel.logo != null) {
                            AsyncImage(
                                model = channel.logo,
                                contentDescription = null,
                                contentScale = ContentScale.Fit,
                                modifier = Modifier.padding(8.dp),
                            )
                        }
                    }
                    Spacer(Modifier.width(24.dp))
                    Column(Modifier.weight(1f)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            if (!channel.isVod) {
                                Text("${channel.num}", fontSize = 22.sp, color = AppColors.TextDim)
                                Spacer(Modifier.width(14.dp))
                            }
                            Text(
                                channel.name,
                                fontSize = 28.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = Color.White,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            if (vm.isFavorite(channel) || vm.isVodFavorite(channel)) {
                                Spacer(Modifier.width(12.dp))
                                Text("♥", fontSize = 24.sp, color = AppColors.Danger)
                            }
                        }
                        Spacer(Modifier.height(6.dp))
                        if (channel.isVod) {
                            val line = listOfNotNull(
                                if (vm.playQueue.size > 1) "Episode ${vm.playIndex + 1} of ${vm.playQueue.size}" else null,
                                status.takeIf { it.isNotEmpty() },
                            ).joinToString("  ·  ")
                            if (line.isNotEmpty()) Text(line, fontSize = 16.sp, color = if (failed) AppColors.Danger else AppColors.TextDim)
                            Spacer(Modifier.height(10.dp))
                            VodTimeBar({ vodPos }, { vodDur }, focused = barFocus && rowFocus == null && !touch)
                            if (!touch) {
                                Spacer(Modifier.height(18.dp))
                                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                                    VodControlRow(vm, channel, vodControls(vm, channel, hasSubs, hasAudio), rowFocus, playing = !paused && !failed && !ended)
                                }
                            }
                        } else {
                        val cat = vm.categoryName(channel.categoryId)
                        val line = listOfNotNull(
                            cat,
                            "${vm.playIndex + 1} of ${vm.playQueue.size}",
                            status.takeIf { it.isNotEmpty() },
                        ).joinToString("  ·  ")
                        Text(line, fontSize = 16.sp, color = if (failed) AppColors.Danger else AppColors.TextDim)
                        val (nowProg, nextProg) = vm.nowAndNext(channel)
                        if (nowProg != null || nextProg != null) {
                            Spacer(Modifier.height(6.dp))
                            val guide = listOfNotNull(
                                nowProg?.let { "Now: ${it.title} (until ${formatTime(it.endMs)})" },
                                nextProg?.let { "Next: ${it.title}" },
                            ).joinToString("   ·   ")
                            Text(guide, fontSize = 16.sp, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        }
                    }
                    if (!touch && !channel.isVod) {
                    Spacer(Modifier.width(24.dp))
                    Column(horizontalAlignment = Alignment.End) {
                        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            for (c in liveControls(hasAudio)) {
                                val label = when (c) {
                                    LiveControl.FAVORITE -> if (vm.isFavorite(channel)) "♥  Favorite" else "♡  Favorite"
                                    LiveControl.AUDIO -> "\uD83D\uDD0A  " + (audioList.getOrNull(selectedAudio(audioList))?.label ?: "Audio")
                                }
                                LivePill(label, focused = c == liveFocus, on = c == LiveControl.FAVORITE && vm.isFavorite(channel))
                            }
                        }
                        Spacer(Modifier.height(10.dp))
                    val hints = when {
                        !channel.isVod -> "OK pause/play   ▲▼ channel   ◀▶ buttons   BACK small window"
                        vm.jellyfinItemId(channel) != null && vm.playQueue.size > 1 -> "OK pause/play   ◀▶ 10s   ▲▼ episode   MENU favorite"
                        vm.jellyfinItemId(channel) != null -> "OK pause/play   ◀▶ 10s   MENU favorite   BACK small window"
                        vm.playQueue.size > 1 -> "OK pause/play   ◀▶ 10s   ▲▼ episode   BACK small window"
                        else -> "OK pause/play   ◀▶ 10s   BACK small window"
                    }
                    Text(hints, fontSize = 14.sp, color = AppColors.TextDim)
                    }
                    }
                }
            }
        }

        // Audio list, above the control row on the right (tablets: under the 🔊 button, tappable).
        val audioAt = audioFocus
        if (!mini && !touch && audioAt != null && showInfo) {
            TrackPickList(
                audioList.map { it.label to it.detail }, selectedAudio(audioList), audioAt,
                Modifier.align(Alignment.BottomEnd).padding(end = if (channel.isVod) 160.dp else 48.dp, bottom = if (channel.isVod) 150.dp else 140.dp),
            )
        }

        // Subtitle list, above the control row on the right.
        val subsAt = subsFocus
        if (!mini && subsAt != null && showInfo) {
            SubtitleList(
                subChoices, selectedSubtitle(subChoices), subsAt,
                Modifier.align(Alignment.BottomEnd).padding(end = 160.dp, bottom = 150.dp),
            )
        }

        // Download picker opened from the control row (Jellyfin).
        if (!mini) vm.downloadTarget?.let { (dItem, dEp) -> DownloadPanel(vm, dItem, dEp) }

        // Tablets: tap the picture to show or hide the controls, swipe up/down to change channel
        // (or episode), and on-screen buttons stand in for the remote's keys.
        if (touch && mini) {
            Box(Modifier.fillMaxSize().clickable { vm.maximizePlayer() })
        }
        if (touch && !mini && locked) {
            TabletLockOverlay(lockPoke) { locked = false; showOverlay() }
        }
        if (touch && !mini && !locked) {
            Box(
                Modifier
                    .fillMaxSize()
                    .pointerInput(Unit) {
                        detectTapGestures(onTap = { if (showInfo && !paused && !failed) showInfo = false else showOverlay() })
                    }
                    .pointerInput(channel.isVod) {
                        var total = 0f
                        detectVerticalDragGestures(
                            onDragStart = { total = 0f },
                            onDragEnd = {
                                if (kotlin.math.abs(total) > 60.dp.toPx() && (!channel.isVod || vm.playQueue.size > 1)) {
                                    vm.zap(if (total < 0) 1 else -1)
                                }
                            },
                        ) { _, dy -> total += dy }
                    },
            )
            AnimatedVisibility(
                visible = showInfo || paused || failed,
                enter = fadeIn(),
                exit = fadeOut(),
                modifier = Modifier.fillMaxSize(),
            ) {
                Box(Modifier.fillMaxSize()) {
                    TouchButton("‹", Modifier.align(Alignment.TopStart).padding(24.dp)) { vm.minimizePlayer() }
                    TouchButton("✕", Modifier.align(Alignment.TopEnd).padding(24.dp), fontSize = 22.sp) { vm.stopPlayback() }
                    TouchButton("\uD83D\uDD12", Modifier.align(Alignment.TopEnd).padding(top = 24.dp, end = 92.dp), fontSize = 20.sp) {
                        showInfo = false
                        subsFocus = null
                        audioFocus = null
                        locked = true
                    }
                    // Live TV: favorite heart next to ‹.
                    if (!channel.isVod) {
                        TouchButton(if (vm.isFavorite(channel)) "★" else "☆", Modifier.align(Alignment.TopStart).padding(start = 92.dp, top = 24.dp), fontSize = 22.sp) {
                            vm.toggleFavorite(channel)
                            showOverlay()
                        }
                    }
                    // Audio tracks (any stream with 2+): 🔊 opens the list under it; tap a track to switch.
                    if (hasAudio) {
                        TouchButton("\uD83D\uDD0A", Modifier.align(Alignment.TopEnd).padding(top = 24.dp, end = 160.dp), fontSize = 20.sp) {
                            audioFocus = if (audioFocus == null) selectedAudio(audioList) else null
                            showOverlay()
                        }
                    }
                    Row(
                        Modifier.align(Alignment.Center),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        val gap = Modifier.width(28.dp)
                        if (channel.isVod) {
                            // Always shown: restarts the title, or goes to the episode before when near the start.
                            TouchButton("⏮", size = 56.dp, fontSize = 20.sp) { previousOrRestart() }
                            Spacer(gap)
                            TouchButton("−10", size = 64.dp, fontSize = 18.sp) { seekBy(-10_000) }
                            Spacer(gap)
                            TouchButton(if (paused || failed || ended) "▶" else "❚❚", size = 84.dp, fontSize = 30.sp) { playPause() }
                            Spacer(gap)
                            TouchButton("+10", size = 64.dp, fontSize = 18.sp) { seekBy(10_000) }
                            if (vm.playQueue.size > 1 || vm.nextEpisode() != null) {
                                Spacer(gap)
                                TouchButton("⏭", size = 56.dp, fontSize = 20.sp) { vm.playNextEpisode() }
                            }
                        } else {
                            TouchButton("CH −", size = 64.dp, fontSize = 15.sp) { vm.zap(-1) }
                            Spacer(gap)
                            TouchButton(if (paused || failed) "▶" else "❚❚", size = 84.dp, fontSize = 30.sp) { playPause() }
                            Spacer(gap)
                            TouchButton("CH +", size = 64.dp, fontSize = 15.sp) { vm.zap(1) }
                        }
                    }
                    audioFocus?.let { at ->
                        TrackPickList(
                            audioList.map { it.label to it.detail }, selectedAudio(audioList), at,
                            Modifier.align(Alignment.TopEnd).padding(top = 92.dp, end = 24.dp),
                            onPick = { i -> pickAudio(i); audioFocus = null; showOverlay() },
                        )
                    }
                }
            }
        }
    }
}

/** Covers the tablet player while it's locked. Any touch shows the badge for 3 seconds; holding the badge
 *  for 2 seconds unlocks. [poke] changes when Back is pressed, which also shows the badge. */
@Composable
private fun TabletLockOverlay(poke: Int, onUnlock: () -> Unit) {
    var showBadge by remember { mutableStateOf(true) }
    var holding by remember { mutableStateOf(false) }
    var shown by remember { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(poke) { if (poke > 0) { showBadge = true; shown++ } }
    LaunchedEffect(shown, holding) {
        if (!holding) {
            kotlinx.coroutines.delay(3000)
            showBadge = false
        }
    }
    Box(
        Modifier
            .fillMaxSize()
            .pointerInput(Unit) {
                awaitPointerEventScope {
                    while (true) {
                        val event = awaitPointerEvent()
                        event.changes.forEach { it.consume() }
                        if (event.changes.any { it.pressed }) { showBadge = true; shown++ }
                    }
                }
            },
    ) {
        if (showBadge) {
            Row(
                Modifier
                    .align(Alignment.TopCenter)
                    .padding(top = 28.dp)
                    .clip(RoundedCornerShape(28.dp))
                    .background(Color(0xCC000000))
                    .pointerInput(Unit) {
                        detectTapGestures(onPress = {
                            holding = true
                            val unlock = scope.launch {
                                kotlinx.coroutines.delay(2000)
                                holding = false
                                onUnlock()
                            }
                            tryAwaitRelease()
                            unlock.cancel()
                            holding = false
                        })
                    }
                    .padding(horizontal = 22.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(if (holding) "\uD83D\uDD13" else "\uD83D\uDD12", fontSize = 20.sp)
                Spacer(Modifier.width(12.dp))
                Text(
                    if (holding) "Keep holding…" else "Screen locked · hold here to unlock",
                    fontSize = 17.sp, color = Color.White, fontWeight = FontWeight.SemiBold,
                )
            }
        }
    }
}

/** A round on-screen button for tablets (the TV never shows these). */
@Composable
private fun TouchButton(
    label: String,
    modifier: Modifier = Modifier,
    size: Dp = 52.dp,
    fontSize: TextUnit = 28.sp,
    onClick: () -> Unit,
) {
    Box(
        modifier
            .size(size)
            .clip(CircleShape)
            .background(Color(0x99000000))
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Text(label, fontSize = fontSize, color = Color.White, fontWeight = FontWeight.SemiBold)
    }
}

/** Position, a progress line and the length, for movies and episodes. Reads the position itself,
 *  so only this redraws each second. */
@Composable
private fun VodTimeBar(position: () -> Long, duration: () -> Long, focused: Boolean = false) {
    val pos = position()
    val dur = duration()
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(clockTime(pos), fontSize = 14.sp, color = Color.White)
        Spacer(Modifier.width(12.dp))
        val f = if (dur > 0) (pos.toFloat() / dur).coerceIn(0f, 1f) else 0f
        if (focused) {
            // On the time bar: thicker, with a knob at the playing spot.
            Row(Modifier.weight(1f).height(18.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(f.coerceAtLeast(0.0001f)).height(8.dp).clip(RoundedCornerShape(4.dp)).background(AppColors.Accent))
                Box(Modifier.size(18.dp).clip(RoundedCornerShape(9.dp)).background(Color.White))
                Box(Modifier.weight((1f - f).coerceAtLeast(0.0001f)).height(8.dp).clip(RoundedCornerShape(4.dp)).background(Color(0x40FFFFFF)))
            }
        } else {
            Box(Modifier.weight(1f).height(5.dp).clip(RoundedCornerShape(3.dp)).background(Color(0x40FFFFFF))) {
                Box(Modifier.fillMaxWidth(f).height(5.dp).background(AppColors.Accent))
            }
        }
        Spacer(Modifier.width(12.dp))
        Text(if (dur > 0) clockTime(dur) else "--:--", fontSize = 14.sp, color = AppColors.TextDim)
    }
}

/** Live TV buttons beside the channel info (remote: ◀▶ to reach them, OK presses). */
private enum class LiveControl { FAVORITE, AUDIO }

private fun liveControls(hasAudio: Boolean): List<LiveControl> =
    if (hasAudio) listOf(LiveControl.FAVORITE, LiveControl.AUDIO) else listOf(LiveControl.FAVORITE)

@Composable
private fun LivePill(label: String, focused: Boolean, on: Boolean) {
    Box(
        Modifier
            .clip(RoundedCornerShape(50))
            .background(if (focused) AppColors.Accent.copy(alpha = 0.22f) else Color(0x1AFFFFFF))
            .border(2.dp, if (focused) AppColors.Accent else Color(0x22FFFFFF), RoundedCornerShape(50))
            .padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        Text(label, fontSize = 15.sp, color = if (on) AppColors.Danger else Color.White, maxLines = 1)
    }
}
