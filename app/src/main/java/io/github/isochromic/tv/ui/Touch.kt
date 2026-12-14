package io.github.isochromic.tv.ui

import android.content.Context
import android.content.pm.PackageManager
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerId
import androidx.compose.ui.input.pointer.changedToUp
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.node.RootForTest
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.AccessibilityAction
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsPropertyKey
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown

/**
 * Touch tablets (Onn 7", Fire HD 8; Dec 2026). The TV screens are built for the remote: every row,
 * card and menu item is a tv-material Surface, which reacts to OK on the remote but not to a finger.
 * Instead of giving every one of them its own tap code, [TouchBridge] watches taps over the whole app
 * and runs the same click (or hold-OK) action the remote would on whatever is under the finger.
 * Swipes still scroll lists as usual (they consume the touch, so the bridge leaves them alone).
 * TVs never get the bridge: it is on only for devices with a touchscreen and no TV launcher.
 */
val LocalTouchMode = staticCompositionLocalOf { false }

fun Context.isTouchDevice(): Boolean {
    val pm = packageManager
    return pm.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN) &&
        !pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
}

@Composable
fun TouchBridge(enabled: Boolean, content: @Composable () -> Unit) {
    CompositionLocalProvider(LocalTouchMode provides enabled) {
        if (!enabled) {
            content()
            return@CompositionLocalProvider
        }
        val root = LocalView.current as? RootForTest
        Box(
            Modifier
                .fillMaxSize()
                .pointerInput(root) {
                    if (root == null) return@pointerInput
                    awaitEachGesture {
                        // Final pass: lists, text fields and the player's own controls see the touch
                        // first; if they used it, it isn't a tap for us.
                        val down = awaitFirstDown(requireUnconsumed = true, pass = PointerEventPass.Final)
                        val start = down.position
                        val slop = viewConfiguration.touchSlop
                        val outcome = withTimeoutOrNull(viewConfiguration.longPressTimeoutMillis) {
                            followPointer(down.id, start, slop)
                        }
                        when (outcome) {
                            Outcome.Tap -> root.perform(start, SemanticsActions.OnClick)
                            Outcome.Cancel -> Unit
                            null -> {
                                // Held without moving: the remote's "hold OK" (favorite, game details).
                                if (root.perform(start, SemanticsActions.OnLongClick)) {
                                    // Swallow the rest of this touch so lifting the finger isn't also a tap.
                                    while (true) {
                                        val e = awaitPointerEvent(PointerEventPass.Final)
                                        e.changes.forEach { it.consume() }
                                        if (e.changes.none { it.pressed }) break
                                    }
                                }
                            }
                        }
                    }
                },
        ) { content() }
    }
}

private enum class Outcome { Tap, Cancel }

private suspend fun androidx.compose.ui.input.pointer.AwaitPointerEventScope.followPointer(
    id: PointerId,
    start: Offset,
    slop: Float,
): Outcome {
    while (true) {
        val event = awaitPointerEvent(PointerEventPass.Final)
        val change = event.changes.firstOrNull { it.id == id } ?: return Outcome.Cancel
        if (change.isConsumed) return Outcome.Cancel
        if ((change.position - start).getDistance() > slop) return Outcome.Cancel
        if (change.changedToUp()) return Outcome.Tap
    }
}

/**
 * Finds the front-most item under [point] that has [action] and runs it, after moving focus there
 * (so focus-driven screens, like the guide's header or the side menu, follow the finger).
 */
private fun RootForTest.perform(
    point: Offset,
    action: SemanticsPropertyKey<AccessibilityAction<() -> Boolean>>,
): Boolean {
    val target = findTarget(semanticsOwner.unmergedRootSemanticsNode, point, action) ?: return false
    target.config.getOrNull(SemanticsActions.RequestFocus)?.action?.invoke()
    return target.config.getOrNull(action)?.action?.invoke() ?: false
}

private fun findTarget(
    root: SemanticsNode,
    point: Offset,
    action: SemanticsPropertyKey<AccessibilityAction<() -> Boolean>>,
): SemanticsNode? {
    var best: SemanticsNode? = null
    // Later and deeper nodes are drawn on top, so the last match wins.
    fun visit(node: SemanticsNode) {
        if (node.boundsInRoot.contains(point) && node.config.getOrNull(action) != null) best = node
        node.children.forEach { visit(it) }
    }
    visit(root)
    return best
}
