package dev.unafk.android

import android.app.Activity
import android.app.Presentation
import android.content.Context
import android.graphics.Color
import android.hardware.display.DisplayManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Display
import android.view.Gravity
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.PointerIcon
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.Button
import android.widget.CheckBox
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import dev.unafk.HostAudio
import dev.unafk.ScreenStream
import org.json.JSONObject
import tsbridge.Tsbridge
import java.net.Socket
import kotlin.concurrent.thread

/**
 * One computer, full screen, driven by a mouse and keyboard plugged into the
 * phone.
 *
 * With a monitor attached the picture goes there and the phone shows the
 * controls; without one the picture is on the phone. One of the computer's
 * screens is shown at a time: pushing the pointer past the left or right edge
 * moves on to the next one, the way it would with real monitors side by side.
 *
 * The mouse is not captured: the device's own pointer moves as usual and the
 * app tells the host where it is over the picture. By default that pointer is
 * also the one seen, because it moves at once; the computer's own pointer
 * arrives with the picture, a moment later, and is left out of it.
 */
class StreamActivity : Activity(), DisplayManager.DisplayListener {
    private val ui = Handler(Looper.getMainLooper())
    private lateinit var root: LinearLayout
    private lateinit var details: LinearLayout
    private lateinit var localVideo: SurfaceView
    private lateinit var controls: LinearLayout
    private lateinit var title: TextView
    private lateinit var status: TextView
    private lateinit var swapKeys: CheckBox
    private lateinit var computers: LinearLayout
    private lateinit var ownPointer: CheckBox
    private lateinit var videoBox: FrameLayout
    private var full = false
    private var external: Screen? = null

    private var names = arrayOf<String>()
    private var ips = arrayOf<String>()
    private var machine = 0
    private var displays = listOf<JSONObject>() // the computer's screens, left to right
    private var shown = 0 // which of them is on the monitor
    private var stream: ScreenStream? = null
    private var surface: SurfaceHolder? = null // where the picture goes right now
    private var video: SurfaceView? = null
    private var tunnelPort = 0L
    @Volatile private var hostPort = 0
    @Volatile private var relayed = false
    @Volatile private var generation = 0

    // The pointer, as a fraction of the shown screen.
    private var px = 0.5f
    private var py = 0.5f
    private var buttonsHeld = 0
    private var touching = false

    /** The picture on an attached monitor. */
    private inner class Screen(display: Display) : Presentation(this, display) {
        val video = SurfaceView(context)
        override fun onCreate(savedInstanceState: Bundle?) {
            super.onCreate(savedInstanceState)
            // The monitor has its own sleep timer, separate from the phone's screen:
            // without this it goes dark after a while although the phone stays on.
            window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            video.keepScreenOn = true
            setContentView(FrameLayout(context).apply {
                setBackgroundColor(Color.BLACK)
                addView(video, FrameLayout.LayoutParams(MATCH, MATCH, Gravity.CENTER))
                addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> fit() }
                listenForPointer(this)
            })
            video.holder.addCallback(surfaces)
        }
    }

    private val surfaces = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) {
            surface = holder
            startStream()
        }
        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
        override fun surfaceDestroyed(holder: SurfaceHolder) {
            if (surface === holder) {
                surface = null
                stream?.stop()
                stream = null
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        names = intent.getStringArrayExtra(EXTRA_NAMES) ?: arrayOf()
        ips = intent.getStringArrayExtra(EXTRA_IPS) ?: arrayOf()
        machine = intent.getIntExtra(EXTRA_INDEX, 0)
        if (ips.isEmpty()) return finish()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        localVideo = SurfaceView(this).apply { holder.addCallback(surfaces); keepScreenOn = true }
        title = TextView(this).apply { setTextColor(Color.WHITE); textSize = 20f }
        status = TextView(this).apply { setTextColor(MUTED); textSize = 14f }
        swapKeys = CheckBox(this).apply {
            text = "Ctrl works as ⌘ (and ⌘ as Ctrl)"
            setTextColor(Color.WHITE)
            isChecked = getPreferences(Context.MODE_PRIVATE).getBoolean("swap", true)
            setOnCheckedChangeListener { _, on -> getPreferences(Context.MODE_PRIVATE).edit().putBoolean("swap", on).apply() }
            isFocusable = false
        }
        ownPointer = CheckBox(this).apply {
            text = "Instant pointer (this device's arrow instead of the computer's own)"
            setTextColor(Color.WHITE)
            isChecked = getPreferences(Context.MODE_PRIVATE).getBoolean("ownPointer", true)
            setOnCheckedChangeListener { _, on ->
                getPreferences(Context.MODE_PRIVATE).edit().putBoolean("ownPointer", on).apply()
                applyPointer()
                startStream() // the computer's pointer is put into or left out of the picture
            }
            isFocusable = false
        }
        fun button(label: String, action: () -> Unit) = Button(this).apply {
            text = label
            isFocusable = false // keys belong to the computer, not to these buttons
            setOnClickListener { action() }
        }
        // Everything below the name and status line. Always shown when the
        // picture is on a monitor; folded away when the picture is in this
        // window, where a tap on the name unfolds it.
        computers = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        details = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(computers)
            addView(LinearLayout(context).apply {
                addView(button("◀ Screen") { showScreen(shown - 1, 1f) })
                addView(button("Screen ▶") { showScreen(shown + 1, 0f) })
            })
            addView(LinearLayout(context).apply {
                addView(button("◀ Computer") { switchMachine(-1) })
                addView(button("Computer ▶") { switchMachine(1) })
            })
            addView(LinearLayout(context).apply {
                addView(button("Fit this monitor") { fitMonitor() })
                addView(button("Remove fitted screen") { removeFitted() })
            })
            addView(swapKeys)
            addView(ownPointer)
            addView(LinearLayout(context).apply {
                addView(button("Full screen") { setFull(true) })
                addView(button("Disconnect") { finish() })
            })
            addView(TextView(context).apply {
                setTextColor(MUTED)
                textSize = 13f
                text = "\nPush the pointer past the left or right edge for the next screen.\nThe mouse is free: move it off the picture to use this bar or the window.\n" +
                    "Ctrl+Alt+← →  previous / next screen\n" +
                    "Ctrl+Alt+↑ ↓  previous / next computer\n" +
                    "Ctrl+Alt+F  full screen on and off\n" +
                    "Ctrl+Alt+N  new screen on the computer, fitted to this monitor\n" +
                    "Ctrl+Alt+Q  disconnect"
            })
        }
        controls = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(40, 16, 40, 16)
            setBackgroundColor(Color.rgb(12, 14, 18))
            addView(title)
            addView(status)
            addView(details)
            setOnClickListener {
                if (external == null) details.visibility = if (details.visibility == View.VISIBLE) View.GONE else View.VISIBLE
            }
        }
        videoBox = FrameLayout(this).apply {
            addView(localVideo, FrameLayout.LayoutParams(MATCH, MATCH, Gravity.CENTER))
            addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> fit() }
            listenForPointer(this)
        }
        root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.BLACK)
            isFocusable = true
            isFocusableInTouchMode = true
            addView(controls, LinearLayout.LayoutParams(MATCH, WRAP))
            addView(videoBox, LinearLayout.LayoutParams(MATCH, 0, 1f))
            // Keep clear of the status bar, camera cutout and gesture bar.
            setOnApplyWindowInsetsListener { v, insets ->
                val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars() or android.view.WindowInsets.Type.displayCutout())
                v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
                insets
            }
        }
        setContentView(root)
        root.requestFocus()
        getSystemService(DisplayManager::class.java).registerDisplayListener(this, ui)
    }

    override fun onStart() {
        super.onStart()
        chooseTarget()
        val mine = ++generation
        thread(name = "connect") { connect(mine) }
    }

    override fun onStop() {
        super.onStop()
        generation++
        hostPort = 0
        stream?.stop()
        stream = null
        external?.dismiss()
        external = null
        if (tunnelPort != 0L) Tsbridge.closeTunnel(tunnelPort).also { tunnelPort = 0 }
    }

    override fun onDestroy() {
        super.onDestroy()
        if (::root.isInitialized) getSystemService(DisplayManager::class.java).unregisterDisplayListener(this)
    }

    /**
     * Full screen hides the bar and the system's own bars, and asks a desktop
     * windowing system to give the window the whole display.
     */
    private fun setFull(on: Boolean) {
        if (external != null && on) return // the picture already has the whole monitor
        full = on
        controls.visibility = if (on) View.GONE else View.VISIBLE
        window.insetsController?.let {
            if (on) {
                it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                it.hide(WindowInsets.Type.systemBars())
            } else it.show(WindowInsets.Type.systemBars())
        }
        if (android.os.Build.VERSION.SDK_INT >= 34) runCatching {
            requestFullscreenMode(if (on) FULLSCREEN_MODE_REQUEST_ENTER else FULLSCREEN_MODE_REQUEST_EXIT, null)
        }
        if (on) android.widget.Toast.makeText(this, "Ctrl+Alt+F leaves full screen", android.widget.Toast.LENGTH_LONG).show()
        Log.i(TAG, "full screen ${if (on) "on" else "off"}")
    }

    private var autoFull = true

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        // Opened in a window on a monitor (desktop mode): take the whole display, once.
        if (hasFocus && autoFull && external == null && (display?.displayId ?: Display.DEFAULT_DISPLAY) != Display.DEFAULT_DISPLAY) {
            autoFull = false
            setFull(true)
        }
    }

    private fun say(text: String?) = ui.post { status.text = text ?: "" }

    // ---- where the picture goes -------------------------------------------

    override fun onDisplayAdded(displayId: Int) = chooseTarget()
    override fun onDisplayRemoved(displayId: Int) = chooseTarget()
    override fun onDisplayChanged(displayId: Int) {}

    /**
     * Puts the picture on an attached monitor if there is one, otherwise in
     * this window. If the system already runs this window on the monitor
     * (desktop mode), the picture simply stays in the window.
     */
    private fun chooseTarget() {
        val own = display?.displayId ?: Display.DEFAULT_DISPLAY
        val monitor = if (own != Display.DEFAULT_DISPLAY) null
        else getSystemService(DisplayManager::class.java).getDisplays(DisplayManager.DISPLAY_CATEGORY_PRESENTATION).firstOrNull()
        if (monitor?.displayId == external?.display?.displayId && (monitor != null || video === localVideo)) return
        external?.dismiss()
        external = null
        if (monitor != null) {
            localVideo.visibility = View.GONE // frees its surface, which stops the stream
            val screen = Screen(monitor)
            val shownOk = runCatching { screen.show() }.isSuccess
            if (shownOk) {
                external = screen
                video = screen.video
                if (full) setFull(false)
                details.visibility = View.VISIBLE
                // The phone only shows the controls now; no need to light the room with it.
                window.attributes = window.attributes.apply { screenBrightness = 0.05f }
                Log.i(TAG, "picture on display ${monitor.displayId} (${monitor.name})")
                return
            }
        }
        video = localVideo
        localVideo.visibility = View.VISIBLE
        details.visibility = View.GONE
        window.attributes = window.attributes.apply { screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE }
    }

    /** Letterboxes the picture, keeping the computer screen's shape. */
    private fun fit() {
        val v = video ?: return
        val s = stream ?: return
        val box = v.parent as? View ?: return
        if (box.width == 0 || box.height == 0) return
        val scale = minOf(box.width.toFloat() / s.videoW, box.height.toFloat() / s.videoH)
        val lp = v.layoutParams
        val w = (s.videoW * scale).toInt()
        val h = (s.videoH * scale).toInt()
        if (lp.width != w || lp.height != h) {
            lp.width = w
            lp.height = h
            v.layoutParams = lp
        }
    }

    // ---- connection -------------------------------------------------------

    /** Reaches the host, retrying until it answers, then starts the picture and the sound. */
    private fun connect(mine: Int) {
        val name = names.getOrElse(machine) { "computer" }
        val ip = ips[machine]
        ui.post { title.text = "$name  ▾"; listComputers() }
        var attempt = 0
        while (generation == mine) {
            try {
                if (attempt == 0) say("Connecting…")
                if (tunnelPort != 0L) Tsbridge.closeTunnel(tunnelPort)
                tunnelPort = Tsbridge.openTunnel(ip, HOST_PORT)
                val port = tunnelPort.toInt()
                val path = Tsbridge.pathTo(ip)
                relayed = path.startsWith("relay")
                val list = Socket("127.0.0.1", port).use { s ->
                    s.soTimeout = 8000
                    s.getOutputStream().write("{\"cmd\":\"displays\"}\n".toByteArray())
                    JSONObject(ScreenStream.readLine(s.getInputStream())).getJSONArray("displays")
                }
                if (generation != mine) return
                val sorted = (0 until list.length()).map { list.getJSONObject(it) }
                    .sortedWith(compareBy({ it.optDouble("x") }, { it.optDouble("y") }))
                hostPort = port
                ui.post {
                    if (generation != mine) return@post
                    displays = sorted
                    // A screen made earlier to fit this monitor comes first, otherwise the main one.
                    val (mw, mh) = monitorSize()
                    shown = sorted.indexOfFirst { it.optBoolean("virtual") && it.optInt("w") == mw && it.optInt("h") == mh }
                    val fitted = shown >= 0
                    if (shown < 0) shown = sorted.indexOfFirst { it.optBoolean("main") }.coerceAtLeast(0)
                    startStream()
                    // The host drops fitted screens once nobody is connected; ask again where one was wanted.
                    if (!fitted && getPreferences(Context.MODE_PRIVATE).getBoolean("fit:$ip", false)) fitMonitor()
                }
                // Uncompressed sound is about 1.5 Mbit/s: fine direct, too much for a relay.
                if (!relayed) thread(name = "audio") { HostAudio.play(port) { generation == mine } }
                return
            } catch (e: Exception) {
                if (generation != mine) return
                Log.w(TAG, "cannot reach host: ${e.message}")
                say("Could not reach $name: ${e.message}\nIs unafk host running on it? Retrying…")
                attempt++
                Thread.sleep(2000)
            }
        }
    }

    /** The size of the display the picture is on, in pixels, wider than tall. */
    private fun monitorSize(): Pair<Int, Int> {
        val mode = (video?.display ?: display)?.mode ?: return 1920 to 1080
        val w = maxOf(mode.physicalWidth, mode.physicalHeight)
        val h = minOf(mode.physicalWidth, mode.physicalHeight)
        return minOf(w, 3840) to minOf(h, 2160)
    }

    /** Sends the host a screen command and returns its screens afterwards, left to right. */
    private fun screenCommand(json: String): List<JSONObject> = Socket("127.0.0.1", hostPort).use { s ->
        s.soTimeout = 15000
        s.getOutputStream().write((json + "\n").toByteArray())
        val list = JSONObject(ScreenStream.readLine(s.getInputStream())).getJSONArray("displays")
        (0 until list.length()).map { list.getJSONObject(it) }.sortedWith(compareBy({ it.optDouble("x") }, { it.optDouble("y") }))
    }

    /**
     * Gives the computer an extra screen exactly the size of this monitor and
     * shows it, so the picture fills the monitor whatever shape the computer's
     * real screens have.
     */
    private fun fitMonitor() {
        if (hostPort == 0) return
        val (w, h) = monitorSize()
        val had = displays.map { it.optLong("id") }.toSet()
        val existing = displays.indexOfFirst { it.optBoolean("virtual") && it.optInt("w") == w && it.optInt("h") == h }
        if (existing >= 0) { showScreen(existing, 0.5f); return }
        say("Adding a ${w}×$h screen to the computer…")
        thread(name = "fit") {
            val result = runCatching { screenCommand("""{"cmd":"add","w":$w,"h":$h}""") }
            ui.post {
                val list = result.getOrNull()
                val made = list?.indexOfFirst { it.optLong("id") !in had } ?: -1
                if (list == null || made < 0) {
                    Log.w(TAG, "fit: no new screen (${result.exceptionOrNull()?.message})")
                    describe("The computer did not add a screen. Its host may be too old; update it.")
                    return@post
                }
                Log.i(TAG, "fit: added ${w}x$h as display ${list[made].optLong("id")}")
                getPreferences(Context.MODE_PRIVATE).edit().putBoolean("fit:${ips[machine]}", true).apply()
                displays = list
                shown = made
                px = 0.5f
                startStream()
            }
        }
    }

    /** Takes away the extra screen being shown, if it is one the host made. */
    private fun removeFitted() {
        val d = displays.getOrNull(shown) ?: return
        if (!d.optBoolean("virtual") || hostPort == 0) { describe("This is one of the computer's real screens."); return }
        getPreferences(Context.MODE_PRIVATE).edit().remove("fit:${ips[machine]}").apply()
        thread(name = "unfit") {
            val result = runCatching { screenCommand("""{"cmd":"remove","id":${d.optLong("id")}}""") }
            ui.post {
                val list = result.getOrNull() ?: return@post
                displays = list
                shown = list.indexOfFirst { it.optBoolean("main") }.coerceAtLeast(0)
                startStream()
            }
        }
    }

    /** Shows screen [shown] on the current surface, replacing whatever was streaming. */
    private fun startStream() {
        val holder = surface ?: return
        val d = displays.getOrNull(shown) ?: return
        if (hostPort == 0) return
        stream?.stop()
        // No point asking for more rows than the monitor has.
        val rows = (video?.display ?: display)?.mode?.physicalHeight ?: 1080
        val height = if (relayed) 720 else minOf(maxOf(rows, 720), 1440)
        val kbps = if (relayed) 3000 else if (height > 1080) 20000 else 14000
        val s = ScreenStream(d.getLong("id"), { hostPort }, { height }, { kbps })
        s.showCursor = !ownPointer.isChecked
        s.onSize = { _, _ -> ui.post { fit(); applyPointer(); describe(null) } }
        s.onStatus = { text -> ui.post { describe(text) } }
        s.onGone = { ui.post { if (stream === s) { val mine = ++generation; thread(name = "connect") { connect(mine) } } } }
        stream = s
        describe(null)
        s.start(holder.surface)
    }

    private fun describe(note: String?) {
        val d = displays.getOrNull(shown)
        val where = when {
            external != null -> "on the monitor"
            else -> "on this screen"
        }
        status.text = (if (d != null) "Screen ${shown + 1} of ${displays.size} · ${d.optInt("w")}×${d.optInt("h")} · $where" else "") +
            (if (relayed) " · relayed, reduced quality" else "") +
            (if (ownPointer.isChecked && stream?.connected == true && stream?.pointerInPicture == true) "\nThis computer's host is older: its own pointer is used. Update the host for the instant pointer." else "") +
            (if (!note.isNullOrEmpty()) "\n$note" else "")
    }

    /** Moves on to another of the computer's screens; the pointer enters it at [enterX]. */
    private fun showScreen(index: Int, enterX: Float): Boolean {
        if (index !in displays.indices || index == shown) return false
        shown = index
        px = enterX
        startStream()
        return true
    }

    /** The computers that can be reached, on the controls: a tap goes to that one. */
    private fun listComputers() {
        computers.removeAllViews()
        for (i in ips.indices) {
            computers.addView(Button(this).apply {
                text = (if (i == machine) "●  " else "○  ") + names.getOrElse(i) { ips[i] }
                isAllCaps = false
                isFocusable = false
                gravity = Gravity.START or Gravity.CENTER_VERTICAL
                alpha = if (i == machine) 1f else 0.75f
                setOnClickListener { if (i != machine) switchMachine(i - machine) }
            }, LinearLayout.LayoutParams(MATCH, WRAP))
        }
    }

    private fun switchMachine(step: Int) {
        if (ips.size < 2) return
        machine = (machine + step + ips.size) % ips.size
        stream?.stop()
        stream = null
        displays = emptyList()
        hostPort = 0
        px = 0.5f
        py = 0.5f
        val mine = ++generation
        thread(name = "connect") { connect(mine) }
    }

    // ---- mouse ------------------------------------------------------------

    private fun send(json: String) {
        stream?.send(json)
    }

    private var hiddenPointer: PointerIcon? = null
    private var pointerBoxes = mutableListOf<View>()

    /** Mouse, touchpad and finger over [box], which holds the picture. */
    private fun listenForPointer(box: View) {
        box.setOnGenericMotionListener { v, ev -> onPointer(v, ev) }
        box.setOnTouchListener { v, ev -> onPointer(v, ev) }
        pointerBoxes.add(box)
        if (::ownPointer.isInitialized) applyPointer()
    }

    /** Shows the device's own arrow over the picture, or hides it so only the computer's pointer is seen. */
    private fun applyPointer() {
        if (hiddenPointer == null) hiddenPointer = PointerIcon.getSystemIcon(this, PointerIcon.TYPE_NULL)
        // One pointer only: this device's arrow when the computer's is left out of the picture,
        // otherwise the computer's own. An older host cannot leave it out.
        val own = ownPointer.isChecked && stream?.pointerInPicture == false
        for (b in pointerBoxes) b.pointerIcon = if (own) null else hiddenPointer
    }

    private var edgeSide = 0
    private var edgePush = 0f
    private var edgeArmed = true
    private var pointerLogged = 0
    private var keysLogged = 0

    private fun onPointer(box: View, ev: MotionEvent): Boolean {
        val v = video ?: return false
        if (v.parent !== box || v.width == 0 || v.height == 0) return false
        if (pointerLogged < 5) {
            pointerLogged++
            Log.i(TAG, "pointer event action=${ev.actionMasked} source=0x${Integer.toHexString(ev.source)} tool=${ev.getToolType(0)} relX=${ev.getAxisValue(MotionEvent.AXIS_RELATIVE_X)}")
        }
        val rx = (ev.x - v.left) / v.width
        val ry = (ev.y - v.top) / v.height
        if (ev.actionMasked == MotionEvent.ACTION_SCROLL) {
            val dx = ev.getAxisValue(MotionEvent.AXIS_HSCROLL) * SCROLL_PIXELS
            val dy = ev.getAxisValue(MotionEvent.AXIS_VSCROLL) * SCROLL_PIXELS
            send("""{"t":"s","dx":$dx,"dy":$dy}""")
            return true
        }
        if (ev.getToolType(0) != MotionEvent.TOOL_TYPE_MOUSE) return onFinger(ev, rx, ry)

        px = rx
        py = ry
        val held = ev.buttonState and (MotionEvent.BUTTON_PRIMARY or MotionEvent.BUTTON_SECONDARY or MotionEvent.BUTTON_TERTIARY)
        if (held == 0 && buttonsHeld == 0 && atEdge(ev, rx)) return true
        val x = if (buttonsHeld != 0) rx.coerceIn(-1f, 2f) else rx.coerceIn(0f, 1f)
        val y = if (buttonsHeld != 0) ry.coerceIn(-1f, 2f) else ry.coerceIn(0f, 1f)
        when (ev.actionMasked) {
            MotionEvent.ACTION_MOVE, MotionEvent.ACTION_HOVER_MOVE, MotionEvent.ACTION_HOVER_ENTER -> send("""{"t":"m","x":$x,"y":$y}""")
        }
        // Buttons, from whichever kind of event reports the change. Bit n is button n: left, right, middle.
        if (held != buttonsHeld) {
            for (b in 0..2) {
                val bit = 1 shl b
                if ((held xor buttonsHeld) and bit != 0) send("""{"t":"b","b":$b,"d":${held and bit != 0},"x":${rx.coerceIn(0f, 1f)},"y":${ry.coerceIn(0f, 1f)}}""")
            }
            buttonsHeld = held
        }
        return true
    }

    /**
     * True if the pointer was pushed past a side of the picture and another
     * of the computer's screens is now shown. Past means onto the black bar
     * beside the picture, or still pushing after reaching the edge.
     */
    private fun atEdge(ev: MotionEvent, rx: Float): Boolean {
        val side = if (rx <= 0.002f) -1 else if (rx >= 0.998f) 1 else 0
        if (side == 0) {
            edgeSide = 0
            edgePush = 0f
            if (rx in 0.05f..0.95f) edgeArmed = true
            return false
        }
        if (side != edgeSide) { edgeSide = side; edgePush = 0f }
        var push = ev.getAxisValue(MotionEvent.AXIS_RELATIVE_X)
        for (i in 0 until ev.historySize) push += ev.getHistoricalAxisValue(MotionEvent.AXIS_RELATIVE_X, i)
        if (push * side > 0) edgePush += push * side
        val beyond = rx < -0.02f || rx > 1.02f
        if (!edgeArmed || (edgePush < EDGE_PUSH_COUNTS && !beyond)) return false
        if (!showScreen(shown + side, if (side > 0) 0f else 1f)) return false
        edgeArmed = false // the pointer is at the same edge of the new screen; it must leave it first
        edgePush = 0f
        return true
    }

    /** A finger on the picture: the pointer goes where the finger is, and a touch is a click. */
    private fun onFinger(ev: MotionEvent, rx: Float, ry: Float): Boolean {
        px = rx.coerceIn(0f, 1f)
        py = ry.coerceIn(0f, 1f)
        when (ev.actionMasked) {
            MotionEvent.ACTION_DOWN -> { touching = true; send("""{"t":"b","b":0,"d":true,"x":$px,"y":$py}""") }
            MotionEvent.ACTION_MOVE -> send("""{"t":"m","x":$px,"y":$py}""")
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> if (touching) {
                touching = false
                send("""{"t":"b","b":0,"d":false,"x":$px,"y":$py}""")
            }
        }
        return true
    }

    // ---- keyboard ---------------------------------------------------------

    override fun dispatchKeyEvent(ev: KeyEvent): Boolean {
        when (ev.keyCode) {
            // A right click must not count as Back.
            KeyEvent.KEYCODE_BACK -> return if (ev.isFromSource(InputDevice.SOURCE_MOUSE)) true else super.dispatchKeyEvent(ev)
            KeyEvent.KEYCODE_VOLUME_UP, KeyEvent.KEYCODE_VOLUME_DOWN, KeyEvent.KEYCODE_VOLUME_MUTE,
            KeyEvent.KEYCODE_POWER -> return super.dispatchKeyEvent(ev)
        }
        // The app's own shortcuts: Ctrl+Alt with an arrow, Esc or Q.
        // Ctrl together with Alt, or with the key beside it: keyboards disagree on which of
        // the two is Alt (a keyboard in Mac mode reports its Alt key as the ⌘/Windows key).
        if (ev.isCtrlPressed && (ev.isAltPressed || ev.isMetaPressed)) {
            val action: (() -> Unit)? = when (ev.keyCode) {
                KeyEvent.KEYCODE_DPAD_LEFT -> { { showScreen(shown - 1, 1f) } }
                KeyEvent.KEYCODE_DPAD_RIGHT -> { { showScreen(shown + 1, 0f) } }
                KeyEvent.KEYCODE_DPAD_UP -> { { switchMachine(-1) } }
                KeyEvent.KEYCODE_DPAD_DOWN -> { { switchMachine(1) } }
                KeyEvent.KEYCODE_F -> { { setFull(!full) } }
                KeyEvent.KEYCODE_N -> { { fitMonitor() } }
                KeyEvent.KEYCODE_Q -> { { finish() } }
                else -> null
            }
            if (action != null) {
                if (ev.action == KeyEvent.ACTION_DOWN && ev.repeatCount == 0) {
                    Log.i(TAG, "shortcut: key ${ev.keyCode} meta=0x${Integer.toHexString(ev.metaState)}")
                    action()
                }
                return true
            }
        }
        if (ev.action == KeyEvent.ACTION_DOWN && ev.repeatCount == 0 && keysLogged < 12 && ev.metaState != 0) {
            keysLogged++ // which modifiers this keyboard really sends
            Log.i(TAG, "key ${ev.keyCode} meta=0x${Integer.toHexString(ev.metaState)} device=${ev.device?.name}")
        }
        if (ev.action == KeyEvent.ACTION_DOWN || ev.action == KeyEvent.ACTION_UP) {
            var code = ev.keyCode
            var meta = ev.metaState
            if (swapKeys.isChecked) {
                // Android keeps many ⌘ (Meta) shortcuts for itself, so Ctrl stands in for ⌘.
                code = when (code) {
                    KeyEvent.KEYCODE_CTRL_LEFT -> KeyEvent.KEYCODE_META_LEFT
                    KeyEvent.KEYCODE_CTRL_RIGHT -> KeyEvent.KEYCODE_META_RIGHT
                    KeyEvent.KEYCODE_META_LEFT -> KeyEvent.KEYCODE_CTRL_LEFT
                    KeyEvent.KEYCODE_META_RIGHT -> KeyEvent.KEYCODE_CTRL_RIGHT
                    else -> code
                }
                val ctrl = meta and KeyEvent.META_CTRL_MASK
                val cmd = meta and KeyEvent.META_META_MASK
                meta = (meta and (KeyEvent.META_CTRL_MASK or KeyEvent.META_META_MASK).inv()) or (ctrl shl 4) or (cmd shr 4)
            }
            send("""{"t":"k","c":$code,"d":${ev.action == KeyEvent.ACTION_DOWN},"m":$meta}""")
        }
        return true
    }

    companion object {
        const val EXTRA_NAMES = "names"
        const val EXTRA_IPS = "ips"
        const val EXTRA_INDEX = "index"
        private const val TAG = "unafk"
        private const val HOST_PORT = 47800L
        private const val EDGE_PUSH_COUNTS = 150f // how much further the mouse must be pushed at a side edge to change screen
        private const val SCROLL_PIXELS = 40f
        private const val MATCH = FrameLayout.LayoutParams.MATCH_PARENT
        private const val WRAP = FrameLayout.LayoutParams.WRAP_CONTENT
        private val MUTED = Color.rgb(160, 168, 184)
    }
}
