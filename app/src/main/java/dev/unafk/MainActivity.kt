package dev.unafk

import android.content.Context
import android.content.Intent
import android.widget.Button

/** The headset's device list: a device opens in a window, or all computers open in the immersive workspace. */
class MainActivity : DevicesActivity() {
    override fun extraButtons() = listOf(
        Button(this).apply {
            text = "Open workspace (all computers)"
            setOnClickListener { startActivity(Intent(this@MainActivity, WorkspaceActivity::class.java)) }
        },
        // The same setting as the switch in the workspace's Computers panel.
        Button(this).apply {
            val prefs = getSharedPreferences("workspace", Context.MODE_PRIVATE)
            fun label() = "Hand tracking on workspace screens: " + if (prefs.getBoolean("hands", true)) "on" else "off"
            text = label()
            setOnClickListener {
                prefs.edit().putBoolean("hands", !prefs.getBoolean("hands", true)).apply()
                text = label()
            }
            hands = this
        },
        updateButton(),
    )

    private var hands: Button? = null

    override fun onResume() {
        super.onResume()
        // It may have been switched in the workspace meanwhile.
        val on = getSharedPreferences("workspace", Context.MODE_PRIVATE).getBoolean("hands", true)
        hands?.text = "Hand tracking on workspace screens: " + if (on) "on" else "off"
    }

    override fun openDevice(name: String, ip: String, online: List<Pair<String, String>>) {
        startActivity(
            Intent(this, StreamActivity::class.java)
                .putExtra(StreamActivity.EXTRA_NAME, name)
                .putExtra(StreamActivity.EXTRA_IP, ip)
                // Debug switches, passed through from `am start … --ez snapshot true`.
                .putExtra(StreamActivity.EXTRA_SNAPSHOT, intent.getBooleanExtra(StreamActivity.EXTRA_SNAPSHOT, false))
                .putExtra(StreamActivity.EXTRA_DIRECT_PORT, intent.getIntExtra(StreamActivity.EXTRA_DIRECT_PORT, 0))
                .putExtra(StreamActivity.EXTRA_HEIGHT, intent.getIntExtra(StreamActivity.EXTRA_HEIGHT, 0))
                .putExtra(StreamActivity.EXTRA_KBPS, intent.getIntExtra(StreamActivity.EXTRA_KBPS, 0))
        )
    }
}
