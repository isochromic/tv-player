package io.github.isochromic.tv

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.github.isochromic.tv.ui.AppRoot
import io.github.isochromic.tv.ui.TouchBridge
import io.github.isochromic.tv.ui.TvAppTheme
import io.github.isochromic.tv.ui.isTouchDevice

class MainActivity : ComponentActivity() {
    private val vm: AppViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Tablets (no TV launcher, a touchscreen): taps and holds work like OK on the remote.
        val touch = isTouchDevice()
        if (touch) {
            // Like the TV: no status bar over the picture. The back/home buttons stay.
            WindowCompat.getInsetsController(window, window.decorView).apply {
                systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                hide(WindowInsetsCompat.Type.statusBars())
            }
        }
        setContent {
            TvAppTheme {
                TouchBridge(enabled = touch) {
                    AppRoot(vm)
                }
            }
        }
        DemoHook.run(this, vm) // does nothing in release builds
    }
}
