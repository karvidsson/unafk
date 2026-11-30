package dev.questremote

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.StateListDrawable
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import org.json.JSONObject
import tsbridge.Tsbridge
import java.io.File
import kotlin.concurrent.thread

/**
 * Prototype screen: sign this headset in to Tailscale and list the tailnet's
 * devices. Tailscale runs inside the app (see tsbridge/), so no VPN app is
 * needed. Everything is polled from the bridge as one JSON status blob.
 */
class MainActivity : Activity() {
    private val ui = Handler(Looper.getMainLooper())
    @Volatile private var running = false

    private lateinit var headline: TextView
    private lateinit var detail: TextView
    private lateinit var qr: ImageView
    private lateinit var list: LinearLayout
    private lateinit var signOut: Button
    private var shownAuthUrl = ""
    private var shownDevices = ""

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(buildLayout())
    }

    override fun onStart() {
        super.onStart()
        running = true
        thread(name = "tsbridge-poll") {
            try {
                Tsbridge.start(File(filesDir, "tailscale").absolutePath, deviceName())
            } catch (e: Exception) {
                Log.e(TAG, "start failed", e)
                ui.post { headline.text = "Could not start Tailscale"; detail.text = e.message }
                return@thread
            }
            // Developer shortcut: `am start -n dev.questremote/.MainActivity --es stream <ip>`
            var autoStream = intent.getStringExtra("stream")
            var last = ""
            while (running) {
                val raw = Tsbridge.statusJSON()
                val status = JSONObject(raw)
                val summary = "state=${status.optString("state")} authUrl=${status.optString("authUrl").isNotEmpty()} " +
                    "devices=${status.optJSONArray("devices")?.length()} error=${status.optString("error")}"
                if (summary != last) { Log.i(TAG, summary); last = summary }
                ui.post { render(status) }
                if (autoStream != null && status.optString("state") == "Running") {
                    val ip = autoStream
                    autoStream = null
                    intent.removeExtra("stream")
                    ui.post { openStream(ip, ip) }
                }
                Thread.sleep(1500)
            }
        }
    }

    override fun onStop() {
        super.onStop()
        running = false
    }

    private fun deviceName(): String {
        val name = Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
            ?: android.os.Build.MODEL ?: "headset"
        return name.lowercase().replace(Regex("[^a-z0-9]+"), "-").trim('-').ifEmpty { "headset" }
    }

    private fun render(s: JSONObject) {
        val state = s.optString("state")
        val authUrl = s.optString("authUrl")
        val error = s.optString("error")
        signOut.visibility = if (state == "Running") View.VISIBLE else View.GONE

        if (state == "Running") {
            val self = s.optJSONObject("self")
            headline.text = "Your devices"
            detail.text = "${s.optString("tailnet")} · this device: ${self?.optString("name")} (${self?.optString("ip")})"
            qr.visibility = View.GONE
            shownAuthUrl = ""
            renderDevices(s)
            return
        }

        list.removeAllViews()
        shownDevices = ""
        when {
            state == "NeedsLogin" && authUrl.isNotEmpty() -> {
                headline.text = "Sign in to Tailscale"
                detail.text = "Scan this with your phone, or open:\n$authUrl"
                if (authUrl != shownAuthUrl) {
                    qr.setImageBitmap(qrBitmap(authUrl))
                    shownAuthUrl = authUrl
                }
                qr.visibility = View.VISIBLE
            }
            state == "NeedsMachineAuth" -> {
                headline.text = "Waiting for approval"
                detail.text = "An admin has to approve this device in the Tailscale console."
                qr.visibility = View.GONE
            }
            else -> {
                headline.text = "Connecting…"
                detail.text = if (error.isNotEmpty()) error else state
                qr.visibility = View.GONE
            }
        }
    }

    private fun openStream(name: String, ip: String) {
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

    private fun renderDevices(s: JSONObject) {
        val devices = s.optJSONArray("devices") ?: return
        // Rebuilding the rows on every poll would swallow a click that is in
        // progress (the row under the pointer is replaced between press and
        // release), so only rebuild when the list actually changed.
        val key = devices.toString()
        if (key == shownDevices && list.childCount > 0) return
        shownDevices = key
        list.removeAllViews()
        if (devices.length() == 0) {
            list.addView(text("No other devices on this tailnet yet.", 16f, MUTED))
        }
        for (i in 0 until devices.length()) {
            val d = devices.getJSONObject(i)
            val online = d.optBoolean("online")
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(16), dp(12), dp(16), dp(12))
                alpha = if (online) 1f else 0.5f
                if (online) {
                    // Lights up under the pointer and while pressed.
                    background = StateListDrawable().apply {
                        addState(intArrayOf(android.R.attr.state_pressed), ColorDrawable(PRESSED))
                        addState(intArrayOf(android.R.attr.state_hovered), ColorDrawable(HOVER))
                        addState(intArrayOf(), ColorDrawable(CARD))
                    }
                    isClickable = true
                    val name = d.optString("name")
                    val ip = d.optString("ip")
                    setOnClickListener {
                        headline.text = "Connecting to $name…"
                        openStream(name, ip)
                    }
                } else {
                    setBackgroundColor(CARD)
                }
            }
            val path = when (d.optString("path")) {
                "direct" -> " · direct"
                "relay" -> " · relayed via ${d.optString("relay")}"
                else -> ""
            }
            row.addView(text((if (online) "● " else "○ ") + d.optString("name"), 20f, Color.WHITE, bold = true))
            row.addView(text("${d.optString("os")} · ${d.optString("ip")}" + (if (online) path else " · offline"), 14f, MUTED))
            list.addView(row, LinearLayout.LayoutParams(MATCH, WRAP).apply { topMargin = dp(8) })
        }
    }

    private fun buildLayout(): View {
        headline = text("Connecting…", 28f, Color.WHITE, bold = true)
        // Selectable so the sign-in link can be copied. Row labels must not be:
        // selectable text swallows the click meant for the row.
        detail = text("", 15f, MUTED).apply { setTextIsSelectable(true) }
        qr = ImageView(this).apply { visibility = View.GONE }
        list = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        signOut = Button(this).apply {
            text = "Sign out"
            visibility = View.GONE
            setOnClickListener { thread { runCatching { Tsbridge.logout() } } }
        }
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(32), dp(48), dp(32), dp(32))
            addView(headline)
            addView(detail, LinearLayout.LayoutParams(MATCH, WRAP).apply { topMargin = dp(6) })
            addView(qr, LinearLayout.LayoutParams(dp(260), dp(260)).apply {
                topMargin = dp(24); gravity = Gravity.CENTER_HORIZONTAL
            })
            addView(list, LinearLayout.LayoutParams(MATCH, WRAP).apply { topMargin = dp(16) })
            addView(signOut, LinearLayout.LayoutParams(WRAP, WRAP).apply { topMargin = dp(24) })
        }
        return ScrollView(this).apply {
            setBackgroundColor(BG)
            addView(column)
        }
    }

    private fun text(s: String, sp: Float, color: Int, bold: Boolean = false) = TextView(this).apply {
        text = s
        textSize = sp
        setTextColor(color)
        if (bold) typeface = Typeface.DEFAULT_BOLD
    }

    private fun qrBitmap(content: String, size: Int = 520): Bitmap {
        val bits = QRCodeWriter().encode(content, BarcodeFormat.QR_CODE, size, size)
        val pixels = IntArray(size * size) { if (bits[it % size, it / size]) Color.BLACK else Color.WHITE }
        return Bitmap.createBitmap(pixels, size, size, Bitmap.Config.RGB_565)
    }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    private companion object {
        const val TAG = "QuestRemote"
        const val MATCH = LinearLayout.LayoutParams.MATCH_PARENT
        const val WRAP = LinearLayout.LayoutParams.WRAP_CONTENT
        val BG = Color.rgb(16, 18, 24)
        val CARD = Color.rgb(30, 34, 44)
        val HOVER = Color.rgb(44, 52, 70)
        val PRESSED = Color.rgb(60, 90, 150)
        val MUTED = Color.rgb(160, 168, 184)
    }
}
