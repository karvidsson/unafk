package dev.unafk

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.util.Log
import android.view.Gravity
import android.view.InputDevice
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONObject
import tsbridge.Tsbridge
import java.net.Socket
import kotlin.concurrent.thread

/**
 * Shows one machine: all of its screens tiled in this window (see
 * [ScreenTile] and [TileLayout]), its sound, and keyboard input.
 *
 * The host (see host/) speaks a small protocol over TCP, reached through a
 * loopback tunnel into the embedded Tailscale node. This activity owns the
 * tunnel and everything that exists once per machine; each tile has its own
 * connection for one screen's video and pointer input.
 */
class StreamActivity : Activity() {
    private val ui = Handler(Looper.getMainLooper())
    private lateinit var grid: TileLayout
    private lateinit var status: TextView
    private lateinit var title: TextView
    private lateinit var keys: EditText
    private lateinit var updateButton: Button
    private lateinit var layoutButton: Button

    private val tiles = mutableListOf<ScreenTile>() // main thread only
    private var screensDialog: AlertDialog? = null
    private var tunnelPort = 0L
    @Volatile private var generation = 0 // bumped whenever the window starts or stops
    @Volatile private var relayed = false
    @Volatile private var screenCount = 1

    /** Loopback port that reaches the host; 0 while not connected. */
    @Volatile var hostPort = 0
        private set

    /** The mouse button of the press in progress; shared because a drag can end on another screen. */
    var heldButton = 0

    val wantsSnapshot: Boolean get() = intent.getBooleanExtra(EXTRA_SNAPSHOT, false)
    private val machine: String get() = intent.getStringExtra(EXTRA_NAME) ?: "device"

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        grid = TileLayout(this).apply {
            setBackgroundColor(Color.rgb(8, 9, 12))
            mode = runCatching {
                TileLayout.Mode.valueOf(getPreferences(Context.MODE_PRIVATE).getString("layout", null) ?: "ROW")
            }.getOrDefault(TileLayout.Mode.ROW)
        }
        status = TextView(this).apply {
            setTextColor(Color.WHITE)
            setBackgroundColor(Color.argb(200, 0, 0, 0))
            textSize = 16f
            setPadding(24, 16, 24, 16)
            visibility = View.GONE
        }
        title = TextView(this).apply {
            setTextColor(Color.WHITE)
            textSize = 15f
            text = machine
        }
        updateButton = Button(this).apply {
            text = "Update app"
            visibility = View.GONE
            setOnClickListener {
                isEnabled = false
                val port = hostPort
                thread(name = "update") {
                    runCatching { Updater.install(applicationContext, port) { say(it) } }
                        .onFailure { e ->
                            Log.e(TAG, "update failed", e)
                            say("Update failed: ${e.message}")
                            ui.post { isEnabled = true }
                        }
                }
            }
        }
        layoutButton = Button(this).apply {
            visibility = View.GONE // only useful with more than one screen
            setOnClickListener {
                val modes = TileLayout.Mode.values()
                grid.mode = modes[(grid.mode.ordinal + 1) % modes.size]
                getPreferences(Context.MODE_PRIVATE).edit().putString("layout", grid.mode.name).apply()
                text = "Layout: ${grid.mode.label}"
            }
        }
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.rgb(16, 18, 24))
            setPadding(24, 0, 12, 0)
            addView(title, LinearLayout.LayoutParams(0, WRAP, 1f))
            addView(softKeys(), LinearLayout.LayoutParams(1, 1))
            addView(updateButton)
            addView(layoutButton)
            addView(Button(this@StreamActivity).apply { text = "Screens"; setOnClickListener { showScreens(null) } })
            addView(Button(this@StreamActivity).apply { text = "Keyboard"; setOnClickListener { showKeyboard() } })
            addView(Button(this@StreamActivity).apply { text = "Disconnect"; setOnClickListener { finish() } })
        }
        val body = FrameLayout(this).apply {
            addView(grid, FrameLayout.LayoutParams(MATCH, MATCH))
            addView(status, FrameLayout.LayoutParams(WRAP, WRAP, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
        }
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(bar, LinearLayout.LayoutParams(MATCH, WRAP))
            addView(body, LinearLayout.LayoutParams(MATCH, 0, 1f))
        })
    }

    /**
     * The window is stopped when the headset is taken off and started again
     * when it is put back on, so connecting here makes the stream resume by
     * itself. The tiles do the same for their own connections.
     */
    override fun onStart() {
        super.onStart()
        val ip = intent.getStringExtra(EXTRA_IP) ?: return finish()
        val mine = ++generation
        thread(name = "connect") { connect(ip, mine) }
    }

    override fun onStop() {
        super.onStop()
        generation++
        hostPort = 0
        if (tunnelPort != 0L) Tsbridge.closeTunnel(tunnelPort).also { tunnelPort = 0 }
    }

    private fun say(text: String?) = ui.post {
        status.text = text ?: ""
        status.visibility = if (text.isNullOrEmpty()) View.GONE else View.VISIBLE
    }

    /** Reaches the host, retrying until it answers, then lets the tiles and the sound start. */
    private fun connect(ip: String, mine: Int) {
        var attempt = 0
        while (generation == mine) {
            try {
                if (attempt == 0 && hostPort == 0) say("Connecting to $machine…")
                // A debug build can skip the tunnel to test against a host reached another way.
                val direct = intent.getIntExtra(EXTRA_DIRECT_PORT, 0)
                val port = if (direct != 0) direct else {
                    if (tunnelPort != 0L) Tsbridge.closeTunnel(tunnelPort)
                    tunnelPort = Tsbridge.openTunnel(ip, HOST_PORT)
                    tunnelPort.toInt()
                }
                // A relayed connection cannot carry a high bitrate; without this the
                // picture would fall further and further behind.
                val path = if (direct != 0) "direct 0" else Tsbridge.pathTo(ip)
                relayed = path.startsWith("relay")
                Log.i(TAG, "path to host: '$path'")
                val displays = command(port, null).getJSONArray("displays")
                if (generation != mine) return
                ui.post {
                    title.text = when {
                        path.isEmpty() -> machine
                        relayed -> "$machine · relayed (${path.substringAfter(' ')} ms), reduced quality"
                        else -> "$machine · direct (${path.substringAfter(' ')} ms)"
                    }
                    syncTiles(displays)
                }
                say(null)
                hostPort = port
                thread(name = "update-check") {
                    if (Updater.available(applicationContext, port)) ui.post { updateButton.visibility = View.VISIBLE }
                }
                // Uncompressed sound is about 1.5 Mbit/s: fine direct, too much for a relay.
                if (!relayed) thread(name = "audio") { HostAudio.play(port) { generation == mine } }
                return
            } catch (e: Exception) {
                if (generation != mine) return
                Log.w(TAG, "cannot reach host: ${e.message}")
                say("Could not reach $machine: ${e.message}\nIs unafk host running on it? Retrying…")
                attempt++
                Thread.sleep(2000)
            }
        }
    }

    /** Sends a display command to the host (null just lists) and returns its answer, the display list. */
    private fun command(port: Int, request: String?): JSONObject =
        Socket("127.0.0.1", port).use { s ->
            s.soTimeout = 8000
            s.getOutputStream().write(((request ?: "{\"cmd\":\"displays\"}") + "\n").toByteArray())
            JSONObject(ScreenStream.readLine(s.getInputStream()))
        }

    /** Fewer pixels per screen when there are many, so the headset's decoders keep up. */
    fun requestHeight(): Int = intent.getIntExtra(EXTRA_HEIGHT, 0).takeIf { it > 0 }
        ?: if (relayed) 720 else if (screenCount <= 2) 1440 else 1080

    fun requestKbps(): Int = intent.getIntExtra(EXTRA_KBPS, 0).takeIf { it > 0 }
        ?: if (relayed) 3000 / screenCount else if (screenCount <= 2) 20000 else 12000

    // ---- screens ---------------------------------------------------------

    /** Makes the tiles match the host's display list: one per screen, left to right as on the host. */
    private fun syncTiles(displays: JSONArray) {
        val wanted = (0 until displays.length()).map { displays.getJSONObject(it) }
            .sortedWith(compareBy({ it.optDouble("x") }, { it.optDouble("y") }))
            .map { it.getLong("id") }
        screenCount = maxOf(1, wanted.size)
        for (tile in tiles.filter { it.displayId !in wanted }) {
            tile.close()
            grid.removeView(tile.view)
            tiles.remove(tile)
        }
        for (id in wanted) {
            if (tiles.none { it.displayId == id }) {
                val tile = ScreenTile(this, id)
                tiles.add(tile)
                grid.addView(tile.view)
            }
        }
        tiles.sortBy { wanted.indexOf(it.displayId) }
        grid.tiles = tiles.map { tile -> tile.view to { tile.aspect } }
        layoutButton.visibility = if (tiles.size > 1) View.VISIBLE else View.GONE
        layoutButton.text = "Layout: ${grid.mode.label}"
    }

    /** A tile's screen no longer exists on the host (unplugged, or a removed virtual screen). */
    fun screenGone(tile: ScreenTile) {
        val port = hostPort
        if (port == 0) return
        thread(name = "screens") {
            val displays = runCatching { command(port, null).getJSONArray("displays") }.getOrNull() ?: return@thread
            ui.post { if (!isDestroyed) syncTiles(displays) }
        }
    }

    /** Called when a screen is pressed. Returns true if the press was used to enlarge it (see [TileLayout.Mode.FOCUS]). */
    fun pressed(tile: ScreenTile): Boolean {
        if (grid.mode != TileLayout.Mode.FOCUS || tiles.size < 2) return false
        val big = grid.focused ?: tiles.first().view
        if (big == tile.view) return false
        grid.focused = tile.view
        return true
    }

    /** The screen under a point of the window, and where on that screen the point is. */
    fun screenAt(windowX: Float, windowY: Float): Triple<ScreenTile, Float, Float>? {
        for (tile in tiles) {
            val (x, y) = tile.locate(windowX, windowY) ?: continue
            return Triple(tile, x, y)
        }
        return null
    }

    /**
     * The host's screens: add or remove virtual ones and choose the main one.
     * [request] is a display command for the host (null just lists).
     */
    private fun showScreens(request: String?) {
        val port = hostPort
        if (port == 0) return
        thread(name = "screens") {
            val answer = runCatching { command(port, request) }
            ui.post {
                if (isFinishing || isDestroyed) return@post
                screensDialog?.dismiss()
                val list = LinearLayout(this).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(32, 16, 32, 16)
                }
                val displays = answer.getOrNull()?.optJSONArray("displays")
                if (displays == null) {
                    list.addView(TextView(this).apply { text = "Could not reach the host: ${answer.exceptionOrNull()?.message}" })
                } else {
                    syncTiles(displays)
                }
                for (i in 0 until (displays?.length() ?: 0)) {
                    val d = displays!!.getJSONObject(i)
                    val id = d.getLong("id")
                    val label = d.optString("name") + " · ${d.optInt("w")}×${d.optInt("h")}" +
                        (if (d.optBoolean("main")) " · main" else "")
                    list.addView(TextView(this).apply { text = label; textSize = 17f; setPadding(0, 24, 0, 4) })
                    list.addView(LinearLayout(this).apply {
                        orientation = LinearLayout.HORIZONTAL
                        if (!d.optBoolean("main")) addView(Button(context).apply {
                            text = "Make main"
                            setOnClickListener { showScreens("{\"cmd\":\"main\",\"id\":$id}") }
                        })
                        if (d.optBoolean("virtual")) addView(Button(context).apply {
                            text = "Remove"
                            setOnClickListener { showScreens("{\"cmd\":\"remove\",\"id\":$id}") }
                        })
                    })
                }
                if (displays != null) {
                    list.addView(TextView(this).apply { text = "Add a virtual screen"; textSize = 17f; setPadding(0, 32, 0, 4) })
                    list.addView(LinearLayout(this).apply {
                        orientation = LinearLayout.HORIZONTAL
                        for ((w, h) in listOf(1920 to 1080, 2560 to 1440, 3440 to 1440)) addView(Button(context).apply {
                            text = "$w×$h"
                            setOnClickListener { showScreens("{\"cmd\":\"add\",\"w\":$w,\"h\":$h}") }
                        })
                    })
                }
                screensDialog = AlertDialog.Builder(this)
                    .setTitle("Screens on $machine")
                    .setView(ScrollView(this).apply { addView(list) })
                    .setNegativeButton("Close", null)
                    .show()
            }
        }
    }

    // ---- keyboard --------------------------------------------------------

    /** Keys are not tied to a screen: the Mac has one keyboard focus. Any connected tile can carry them. */
    private fun send(json: String) {
        tiles.firstOrNull { it.connected }?.send(json)
    }

    /**
     * An invisible text field that exists only so the system on-screen keyboard
     * has something to type into. It always holds one sentinel character: text
     * added after it is forwarded to the host, and the sentinel disappearing
     * means backspace was pressed.
     */
    private fun softKeys(): EditText {
        keys = EditText(this).apply {
            alpha = 0f
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_ACTION_NONE
            setText(SENTINEL)
            setSelection(1)
            setOnEditorActionListener { _, _, _ -> tapKey(KeyEvent.KEYCODE_ENTER); true }
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
                override fun afterTextChanged(e: Editable) {
                    val now = e.toString()
                    if (now == SENTINEL) return
                    if (now.isEmpty()) tapKey(KeyEvent.KEYCODE_DEL)
                    else for (line in now.removePrefix(SENTINEL).split("\n").withIndex()) {
                        if (line.index > 0) tapKey(KeyEvent.KEYCODE_ENTER)
                        if (line.value.isNotEmpty()) send(JSONObject().put("t", "u").put("s", line.value).toString())
                    }
                    e.replace(0, e.length, SENTINEL)
                }
            })
        }
        return keys
    }

    private fun showKeyboard() {
        keys.requestFocus()
        keys.setSelection(keys.text.length)
        getSystemService(InputMethodManager::class.java).showSoftInput(keys, InputMethodManager.SHOW_IMPLICIT)
    }

    private fun tapKey(code: Int) {
        send("""{"t":"k","c":$code,"d":true,"m":0}""")
        send("""{"t":"k","c":$code,"d":false,"m":0}""")
    }

    override fun dispatchKeyEvent(ev: KeyEvent): Boolean {
        // Back (and the controller's B button, which Horizon OS maps to it) leaves the stream.
        if (ev.keyCode == KeyEvent.KEYCODE_BACK || ev.source and InputDevice.SOURCE_GAMEPAD == InputDevice.SOURCE_GAMEPAD) {
            return super.dispatchKeyEvent(ev)
        }
        if (ev.action == KeyEvent.ACTION_DOWN || ev.action == KeyEvent.ACTION_UP) {
            send("""{"t":"k","c":${ev.keyCode},"d":${ev.action == KeyEvent.ACTION_DOWN},"m":${ev.metaState}}""")
        }
        return true
    }

    companion object {
        const val EXTRA_NAME = "name"
        const val EXTRA_IP = "ip"
        const val EXTRA_SNAPSHOT = "snapshot"
        const val EXTRA_DIRECT_PORT = "directPort"
        const val EXTRA_HEIGHT = "height"
        const val EXTRA_KBPS = "kbps"
        private const val TAG = "unafk"
        private const val HOST_PORT = 47800L
        private const val SENTINEL = "​"
        private const val MATCH = FrameLayout.LayoutParams.MATCH_PARENT
        private const val WRAP = FrameLayout.LayoutParams.WRAP_CONTENT
    }
}
