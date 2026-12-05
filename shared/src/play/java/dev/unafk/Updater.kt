package dev.unafk

import android.content.Context

/** Play distributes all updates. This variant contains no APK installer. */
@Suppress("UNUSED_PARAMETER")
object Updater {
    fun available(context: Context, port: Int, app: String = ""): Boolean = false

    fun install(context: Context, port: Int, app: String = "", progress: (String) -> Unit): Nothing =
        error("Updates are managed by Google Play.")
}
