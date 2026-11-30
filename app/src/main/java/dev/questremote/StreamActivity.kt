package dev.questremote

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.FrameLayout
import android.widget.ScrollView
import android.widget.TextView
import org.json.JSONObject
import tsbridge.Tsbridge
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.net.Socket
import java.util.concurrent.LinkedBlockingQueue
import kotlin.concurrent.thread

/**
 * Shows one machine's desktop and sends pointer and key input back.
 *
 * The host (see host/) speaks a small protocol over one TCP connection, which
 * reaches it through a loopback tunnel into the embedded Tailscale node:
 * a JSON hello, a JSON header back, then raw H.264; input goes the other way
 * as JSON lines.
 */
class StreamActivity : Activity(), SurfaceHolder.Callback {
    private val ui = Handler(Looper.getMainLooper())
    private lateinit var frame: FrameLayout
    private lateinit var video: SurfaceView
    private lateinit var status: TextView
    private lateinit var title: TextView
    private lateinit var keys: EditText
    private lateinit var updateButton: Button

    @Volatile private var running = false
    @Volatile private var socket: Socket? = null
    @Volatile private var audioSocket: Socket? = null
    private var tunnelPort = 0L
    @Volatile private var hostPort = 0 // loopback port that reaches the host
    private var displayId = 0L // 0: the host's main display
    private var screensDialog: AlertDialog? = null
    private val outbox = LinkedBlockingQueue<String>()
    private var videoW = 16
    private var videoH = 9
    private var heldButton = 0

    // Counters for the periodic stats line; written by one thread each.
    @Volatile private var bytesIn = 0L
    @Volatile private var unitsIn = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        displayId = intent.getLongExtra(EXTRA_DISPLAY, 0)
        video = SurfaceView(this).apply {
            holder.addCallback(this@StreamActivity)
            isFocusable = true
            isFocusableInTouchMode = true
            setOnTouchListener { _, ev -> onPointer(ev) }
            setOnGenericMotionListener { _, ev -> onPointer(ev) }
        }
        status = TextView(this).apply {
            setTextColor(Color.WHITE)
            setBackgroundColor(Color.argb(170, 0, 0, 0))
            textSize = 16f
            setPadding(24, 16, 24, 16)
        }
        frame = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            addView(video, FrameLayout.LayoutParams(MATCH, MATCH, Gravity.CENTER))
            addView(status, FrameLayout.LayoutParams(WRAP, WRAP, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
            addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> fitVideo() }
        }
        title = TextView(this).apply {
            setTextColor(Color.WHITE)
            textSize = 15f
            text = intent.getStringExtra(EXTRA_NAME) ?: ""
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
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.rgb(16, 18, 24))
            setPadding(24, 0, 12, 0)
            addView(title, LinearLayout.LayoutParams(0, WRAP, 1f))
            addView(softKeys(), LinearLayout.LayoutParams(1, 1))
            addView(updateButton)
            addView(Button(this@StreamActivity).apply { text = "Screens"; setOnClickListener { showScreens(null) } })
            addView(Button(this@StreamActivity).apply { text = "Keyboard"; setOnClickListener { showKeyboard() } })
            addView(Button(this@StreamActivity).apply { text = "Disconnect"; setOnClickListener { finish() } })
        }
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(bar, LinearLayout.LayoutParams(MATCH, WRAP))
            addView(frame, LinearLayout.LayoutParams(MATCH, 0, 1f))
        })
        video.requestFocus()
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

    override fun surfaceCreated(holder: SurfaceHolder) {
        if (running) return
        running = true
        val name = intent.getStringExtra(EXTRA_NAME) ?: "device"
        val ip = intent.getStringExtra(EXTRA_IP) ?: return finish()
        thread(name = "stream") { session(name, ip, holder.surface) }
        thread(name = "stream-input") { sendLoop() }
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}

    override fun surfaceDestroyed(holder: SurfaceHolder) = shutdown()

    override fun onStop() {
        super.onStop()
        shutdown()
        finish()
    }

    private fun shutdown() {
        running = false
        runCatching { socket?.close() }
        runCatching { audioSocket?.close() }
        if (tunnelPort != 0L) Tsbridge.closeTunnel(tunnelPort).also { tunnelPort = 0 }
    }

    private fun say(text: String?) = ui.post {
        status.text = text ?: ""
        status.visibility = if (text.isNullOrEmpty()) View.GONE else View.VISIBLE
    }

    // ---- video -----------------------------------------------------------

    private fun session(name: String, ip: String, surface: Surface) {
        var codec: MediaCodec? = null
        try {
            say("Connecting to $name…")
            // A debug build can skip the tunnel to test against a host reached another way.
            val direct = intent.getIntExtra(EXTRA_DIRECT_PORT, 0)
            val port = if (direct != 0) direct else {
                tunnelPort = Tsbridge.openTunnel(ip, HOST_PORT)
                tunnelPort.toInt()
            }
            hostPort = port
            val sock = Socket("127.0.0.1", port).apply { tcpNoDelay = true }
            socket = sock
            // A relayed connection cannot carry a high bitrate; without this the
            // picture would fall further and further behind.
            val path = if (direct != 0) "direct 0" else Tsbridge.pathTo(ip)
            val relayed = path.startsWith("relay")
            val height = intent.getIntExtra(EXTRA_HEIGHT, 0).takeIf { it > 0 } ?: if (relayed) RELAY_HEIGHT else REQUEST_HEIGHT
            val kbps = intent.getIntExtra(EXTRA_KBPS, 0).takeIf { it > 0 } ?: if (relayed) RELAY_KBPS else REQUEST_KBPS
            Log.i(TAG, "path to host: '$path', asking for ${height}p at $kbps kbit/s")
            ui.post {
                title.text = when {
                    path.isEmpty() -> name
                    relayed -> "$name · relayed (${path.substringAfter(' ')} ms), reduced quality"
                    else -> "$name · direct (${path.substringAfter(' ')} ms)"
                }
            }
            sock.getOutputStream().write("""{"h":$height,"fps":$REQUEST_FPS,"kbps":$kbps,"display":$displayId}""".plus("\n").toByteArray())
            val input = sock.getInputStream()
            val header = JSONObject(readLine(input))
            videoW = header.getInt("w")
            videoH = header.getInt("h")
            displayId = header.optLong("display", displayId)
            Log.i(TAG, "stream header: $header")
            ui.post { fitVideo() }
            say(
                when {
                    !header.optBoolean("screen") ->
                        "Connected to $name, but it is showing a test pattern: allow Screen Recording " +
                            "for Quest Remote Host in that Mac's System Settings → Privacy & Security."
                    !header.optBoolean("control") ->
                        "View only: allow Accessibility for Quest Remote Host on $name to control it."
                    else -> null
                }
            )

            val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, videoW, videoH).apply {
                setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                setInteger(MediaFormat.KEY_PRIORITY, 0)
                // Qualcomm's decoder (Quest) otherwise holds frames back for reordering.
                setInteger("vendor.qti-ext-dec-low-latency.enable", 1)
                setInteger("vendor.qti-ext-dec-picture-order.enable", 1)
            }
            codec = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            codec.configure(format, surface, null, 0)
            codec.start()
            thread(name = "stream-render") { renderLoop(codec) }
            thread(name = "update-check") {
                if (Updater.available(applicationContext, port)) ui.post { updateButton.visibility = View.VISIBLE }
            }
            // Uncompressed sound is about 1.5 Mbit/s: fine direct, too much for a relay.
            // Only the first window of a machine plays it, or it would be doubled.
            if (!relayed && intent.getBooleanExtra(EXTRA_AUDIO, true)) thread(name = "stream-audio") { audioLoop(port) }
            decodeLoop(input, codec)
        } catch (e: Exception) {
            if (running) {
                Log.e(TAG, "stream failed", e)
                say("Could not stream from $name: ${e.message}\nIs Quest Remote Host running on it?")
            }
        } finally {
            running = false
            runCatching { socket?.close() }
            runCatching { audioSocket?.close() }
            runCatching { codec?.stop(); codec?.release() }
        }
    }

    /**
     * The host's screens: open another one in its own window, add or remove
     * virtual screens, and choose the main one. [request] is a display command
     * for the host (null just lists); every answer is the current list.
     */
    private fun showScreens(request: String?) {
        val port = hostPort
        if (port == 0) return
        thread(name = "screens") {
            val answer = runCatching {
                Socket("127.0.0.1", port).use { s ->
                    s.soTimeout = 8000
                    s.getOutputStream().write(((request ?: "{\"cmd\":\"displays\"}") + "\n").toByteArray())
                    JSONObject(readLine(s.getInputStream()))
                }
            }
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
                }
                for (i in 0 until (displays?.length() ?: 0)) {
                    val d = displays!!.getJSONObject(i)
                    val id = d.getLong("id")
                    val here = id == displayId || (displayId == 0L && d.optBoolean("main"))
                    val label = d.optString("name") + " · ${d.optInt("w")}×${d.optInt("h")}" +
                        (if (d.optBoolean("main")) " · main" else "") + (if (here) " · this window" else "")
                    list.addView(TextView(this).apply { text = label; textSize = 17f; setPadding(0, 24, 0, 4) })
                    list.addView(LinearLayout(this).apply {
                        orientation = LinearLayout.HORIZONTAL
                        if (!here) addView(Button(context).apply {
                            text = "Open in new window"
                            setOnClickListener { screensDialog?.dismiss(); openWindow(id) }
                        })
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
                    .setTitle("Screens on ${intent.getStringExtra(EXTRA_NAME)}")
                    .setView(ScrollView(this).apply { addView(list) })
                    .setNegativeButton("Close", null)
                    .show()
            }
        }
    }

    /** Opens another of the host's screens as a separate window. */
    private fun openWindow(display: Long) {
        startActivity(
            Intent(this, StreamActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
                .putExtra(EXTRA_NAME, intent.getStringExtra(EXTRA_NAME))
                .putExtra(EXTRA_IP, intent.getStringExtra(EXTRA_IP))
                .putExtra(EXTRA_DISPLAY, display)
                .putExtra(EXTRA_AUDIO, false)
        )
    }

    /**
     * Plays the host's sound: a second connection carrying 48 kHz stereo 16-bit
     * PCM. Writes never block, so after a network stall the backlog is dropped
     * instead of being played late.
     */
    private fun audioLoop(port: Int) {
        var track: AudioTrack? = null
        try {
            val sock = Socket("127.0.0.1", port).apply { tcpNoDelay = true }
            audioSocket = sock
            sock.getOutputStream().write("{\"audio\":true}\n".toByteArray())
            val format = AudioFormat.Builder()
                .setSampleRate(48000)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                .build()
            val min = AudioTrack.getMinBufferSize(48000, AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_16BIT)
            track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build()
                )
                .setAudioFormat(format)
                .setBufferSizeInBytes(maxOf(min, 48000 * 4 / 8)) // about 125 ms
                .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
            track.play()
            val input = sock.getInputStream()
            val buf = ByteArray(4800 * 4)
            var have = 0
            var total = 0L
            while (running) {
                val n = input.read(buf, have, buf.size - have)
                if (n < 0) break
                have += n
                val whole = have - have % 4 // whole stereo frames only
                if (whole > 0) {
                    track.write(buf, 0, whole, AudioTrack.WRITE_NON_BLOCKING)
                    System.arraycopy(buf, whole, buf, 0, have - whole)
                    have -= whole
                }
                if (total == 0L) Log.i(TAG, "audio: first samples received")
                total += n
            }
        } catch (e: Exception) {
            if (running) Log.w(TAG, "audio stopped: ${e.message}")
        } finally {
            runCatching { audioSocket?.close() }
            runCatching { track?.stop(); track?.release() }
        }
    }

    private fun readLine(input: InputStream): String {
        val line = ByteArrayOutputStream()
        while (true) {
            val b = input.read()
            if (b < 0) throw java.io.EOFException("host closed the connection")
            if (b == '\n'.code) return line.toString("UTF-8")
            line.write(b)
        }
    }

    /**
     * Splits the Annex B byte stream into NAL units and feeds the decoder one
     * access unit at a time: any parameter sets and SEI, then the picture.
     */
    private fun decodeLoop(input: InputStream, codec: MediaCodec) {
        var buf = ByteArray(1 shl 20)
        var len = 0
        var nalStart = -1 // offset of the current NAL's start code, -1 before the first
        var scan = 0
        val unit = ByteArrayOutputStream(1 shl 18)

        fun submit() {
            val data = unit.toByteArray()
            unit.reset()
            while (running) {
                val i = codec.dequeueInputBuffer(10_000)
                if (i < 0) continue
                codec.getInputBuffer(i)!!.apply { clear(); put(data) }
                codec.queueInputBuffer(i, 0, data.size, System.nanoTime() / 1000, 0)
                unitsIn++
                return
            }
        }

        while (running) {
            if (len == buf.size) buf = buf.copyOf(buf.size * 2)
            val n = input.read(buf, len, buf.size - len)
            if (n < 0) throw java.io.EOFException("host closed the connection")
            len += n
            bytesIn += n
            // Look for 00 00 01; a NAL is complete once the next start code shows up.
            while (scan + 3 <= len) {
                if (buf[scan] == 0.toByte() && buf[scan + 1] == 0.toByte() && buf[scan + 2] == 1.toByte()) {
                    val codeStart = if (scan > 0 && buf[scan - 1] == 0.toByte()) scan - 1 else scan
                    if (nalStart >= 0) {
                        unit.write(buf, nalStart, codeStart - nalStart)
                        val type = nalType(buf, nalStart)
                        if (type in 1..5) submit()
                    }
                    nalStart = codeStart
                    scan += 3
                } else {
                    scan++
                }
            }
            // Drop what has been consumed so the buffer does not grow without bound.
            if (nalStart > 0) {
                System.arraycopy(buf, nalStart, buf, 0, len - nalStart)
                len -= nalStart
                scan -= nalStart
                nalStart = 0
            }
        }
    }

    private fun nalType(buf: ByteArray, start: Int): Int {
        val header = if (buf[start + 2] == 1.toByte()) start + 3 else start + 4
        return buf[header].toInt() and 0x1F
    }

    /**
     * Shows decoded frames. If several are ready at once, only the newest is
     * drawn: a remote desktop should show the present, not work through a
     * backlog.
     */
    private fun renderLoop(codec: MediaCodec) {
        val info = MediaCodec.BufferInfo()
        var decoded = 0L
        var shown = 0L
        var pending = -1
        var windowStart = System.nanoTime()
        var windowDecoded = 0L
        var windowShown = 0L
        var windowBytes = bytesIn
        var windowUnits = unitsIn
        var snapshotDone = !intent.getBooleanExtra(EXTRA_SNAPSHOT, false)
        try {
            while (running) {
                val i = codec.dequeueOutputBuffer(info, if (pending >= 0) 0 else 10_000)
                if (i >= 0) {
                    if (pending >= 0) codec.releaseOutputBuffer(pending, false)
                    pending = i
                    decoded++
                    continue
                }
                if (pending >= 0) {
                    codec.releaseOutputBuffer(pending, true)
                    pending = -1
                    shown++
                }
                val now = System.nanoTime()
                val secs = (now - windowStart) / 1e9
                if (secs > 5) {
                    Log.i(
                        TAG,
                        "stream: in %.1f Mbit/s, %.1f frames/s received, %.1f decoded, %.1f shown".format(
                            (bytesIn - windowBytes) * 8 / 1e6 / secs,
                            (unitsIn - windowUnits) / secs,
                            (decoded - windowDecoded) / secs,
                            (shown - windowShown) / secs,
                        )
                    )
                    windowStart = now
                    windowDecoded = decoded
                    windowShown = shown
                    windowBytes = bytesIn
                    windowUnits = unitsIn
                }
                if (!snapshotDone && shown >= 150L) {
                    snapshotDone = true
                    saveSnapshot()
                }
            }
        } catch (e: IllegalStateException) {
            // The codec was released while we were waiting on it.
        }
    }

    /** Debug aid: copy what the decoder drew to a PNG that adb can pull. */
    private fun saveSnapshot() {
        val bmp = Bitmap.createBitmap(videoW, videoH, Bitmap.Config.ARGB_8888)
        val worker = HandlerThread("snapshot").apply { start() }
        PixelCopy.request(video, bmp, { result ->
            if (result == PixelCopy.SUCCESS) {
                val out = File(filesDir, "snapshot.png")
                out.outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
                Log.i(TAG, "snapshot saved: ${out.absolutePath}")
            } else {
                Log.w(TAG, "snapshot failed: $result")
            }
            worker.quitSafely()
        }, Handler(worker.looper))
    }

    /** Letterbox the video inside the window, keeping the host's aspect ratio. */
    private fun fitVideo() {
        val fw = frame.width
        val fh = frame.height
        if (fw == 0 || fh == 0) return
        val scale = minOf(fw.toFloat() / videoW, fh.toFloat() / videoH)
        val lp = video.layoutParams as FrameLayout.LayoutParams
        val w = (videoW * scale).toInt()
        val h = (videoH * scale).toInt()
        if (lp.width != w || lp.height != h) {
            lp.width = w
            lp.height = h
            video.layoutParams = lp
        }
    }

    // ---- input -----------------------------------------------------------

    private fun sendLoop() {
        while (running) {
            val line = outbox.poll(200, java.util.concurrent.TimeUnit.MILLISECONDS) ?: continue
            val out = socket?.getOutputStream() ?: continue
            runCatching { out.write(line.toByteArray()) }
        }
    }

    private fun send(json: String) {
        if (running) outbox.offer(json + "\n")
    }

    private fun onPointer(ev: MotionEvent): Boolean {
        val x = (ev.x / video.width).coerceIn(0f, 1f)
        val y = (ev.y / video.height).coerceIn(0f, 1f)
        when (ev.actionMasked) {
            MotionEvent.ACTION_HOVER_MOVE, MotionEvent.ACTION_MOVE ->
                send("""{"t":"m","x":$x,"y":$y}""")
            MotionEvent.ACTION_DOWN -> {
                heldButton = when {
                    ev.buttonState and MotionEvent.BUTTON_SECONDARY != 0 -> 1
                    ev.buttonState and MotionEvent.BUTTON_TERTIARY != 0 -> 2
                    else -> 0
                }
                send("""{"t":"b","b":$heldButton,"d":true,"x":$x,"y":$y}""")
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL ->
                send("""{"t":"b","b":$heldButton,"d":false,"x":$x,"y":$y}""")
            MotionEvent.ACTION_SCROLL -> {
                val dx = ev.getAxisValue(MotionEvent.AXIS_HSCROLL) * SCROLL_PIXELS
                val dy = ev.getAxisValue(MotionEvent.AXIS_VSCROLL) * SCROLL_PIXELS
                send("""{"t":"s","dx":$dx,"dy":$dy}""")
            }
            else -> return false
        }
        return true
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
        const val EXTRA_DISPLAY = "display"
        const val EXTRA_AUDIO = "audio"
        private const val TAG = "QuestRemote"
        private const val HOST_PORT = 47800L
        private const val REQUEST_HEIGHT = 1440
        private const val REQUEST_FPS = 60
        private const val REQUEST_KBPS = 20000
        private const val RELAY_HEIGHT = 720
        private const val RELAY_KBPS = 3000
        private const val SENTINEL = "\u200B"
        private const val SCROLL_PIXELS = 40f
        private const val MATCH = FrameLayout.LayoutParams.MATCH_PARENT
        private const val WRAP = FrameLayout.LayoutParams.WRAP_CONTENT
    }
}
