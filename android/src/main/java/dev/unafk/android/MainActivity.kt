package dev.unafk.android

import android.content.Intent
import dev.unafk.DevicesActivity

/** The phone's list of computers: choosing one opens it full screen. */
class MainActivity : DevicesActivity() {
    override val fallbackName: String get() = "android"
    override val deviceWord: String get() = "phone"
    override val canOpenSignIn: Boolean get() = true
    override val updateName: String get() = "android"
    override val looksForUpdates: Boolean get() = true

    override fun openDevice(name: String, ip: String, online: List<Pair<String, String>>) {
        val known = online.map { computer(it.second) }
        startActivity(
            Intent(this, StreamActivity::class.java)
                .putExtra(StreamActivity.EXTRA_NAMES, online.map { it.first }.toTypedArray())
                .putExtra(StreamActivity.EXTRA_IPS, online.map { it.second }.toTypedArray())
                .putExtra(StreamActivity.EXTRA_OS, known.map { it?.os ?: "" }.toTypedArray())
                .putExtra(StreamActivity.EXTRA_PATHS, known.map { it?.path ?: "" }.toTypedArray())
                .putExtra(StreamActivity.EXTRA_SCREENS, known.map { it?.screens ?: 0 }.toIntArray())
                .putExtra(StreamActivity.EXTRA_INDEX, online.indexOfFirst { it.second == ip }.coerceAtLeast(0))
        )
    }
}
