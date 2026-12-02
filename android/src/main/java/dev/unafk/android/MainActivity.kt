package dev.unafk.android

import android.content.Intent
import dev.unafk.DevicesActivity

/** The phone's device list: choosing a computer opens it full screen. */
class MainActivity : DevicesActivity() {
    override val fallbackName: String get() = "android"
    override val canOpenSignIn: Boolean get() = true
    override val updateName: String get() = "android"

    override fun extraButtons() = listOf(updateButton())

    override fun openDevice(name: String, ip: String, online: List<Pair<String, String>>) {
        startActivity(
            Intent(this, StreamActivity::class.java)
                .putExtra(StreamActivity.EXTRA_NAMES, online.map { it.first }.toTypedArray())
                .putExtra(StreamActivity.EXTRA_IPS, online.map { it.second }.toTypedArray())
                .putExtra(StreamActivity.EXTRA_INDEX, online.indexOfFirst { it.second == ip }.coerceAtLeast(0))
        )
    }
}
