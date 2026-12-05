package dev.unafk.android

import android.app.Activity
import android.graphics.Insets
import android.os.Build
import android.view.Display
import android.view.View
import android.view.Window
import android.view.WindowInsets
import android.view.WindowInsetsController

/** Keep the declared Android 10 minimum usable with newer window APIs. */
@Suppress("DEPRECATION")
internal fun Activity.currentDisplay(): Display =
    if (Build.VERSION.SDK_INT >= 30) display ?: windowManager.defaultDisplay
    else windowManager.defaultDisplay

@Suppress("DEPRECATION")
internal fun WindowInsets.safeBars(): Insets {
    if (Build.VERSION.SDK_INT >= 30) {
        return getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
    }
    val cutout = displayCutout
    return Insets.of(
        maxOf(systemWindowInsetLeft, cutout?.safeInsetLeft ?: 0),
        maxOf(systemWindowInsetTop, cutout?.safeInsetTop ?: 0),
        maxOf(systemWindowInsetRight, cutout?.safeInsetRight ?: 0),
        maxOf(systemWindowInsetBottom, cutout?.safeInsetBottom ?: 0),
    )
}

@Suppress("DEPRECATION")
internal fun Window.showFullScreen(on: Boolean) {
    if (Build.VERSION.SDK_INT >= 30) {
        insetsController?.let {
            if (on) {
                it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                it.hide(WindowInsets.Type.systemBars())
            } else it.show(WindowInsets.Type.systemBars())
        }
    } else {
        decorView.systemUiVisibility = if (on) {
            View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
                View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
        } else View.SYSTEM_UI_FLAG_VISIBLE
    }
}
