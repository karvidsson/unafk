package dev.unafk

import android.graphics.Bitmap
import android.graphics.Color
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Gravity
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.widget.FrameLayout
import android.widget.TextView
import java.io.File

/**
 * One of the host's screens inside the stream window: its video (a
 * [ScreenStream] drawn on a SurfaceView) and the pointer input that lands on it.
 *
 * A tile streams whenever it has a surface. It loses the surface when the
 * headset is taken off and gets it back when it is put on again, so the
 * stream stops and resumes by itself.
 */
class ScreenTile(private val host: StreamActivity, val displayId: Long) : SurfaceHolder.Callback {
    private val video = SurfaceView(host).apply {
        holder.addCallback(this@ScreenTile)
        setOnTouchListener { _, ev -> onPointer(ev) }
        setOnGenericMotionListener { _, ev -> onPointer(ev) }
    }
    private val status = TextView(host).apply {
        setTextColor(Color.WHITE)
        setBackgroundColor(Color.argb(170, 0, 0, 0))
        textSize = 14f
        setPadding(20, 12, 20, 12)
        visibility = View.GONE
    }

    /** The view to place in the window; the video is letterboxed inside it. */
    val view: FrameLayout = FrameLayout(host).apply {
        setBackgroundColor(Color.BLACK)
        addView(video, FrameLayout.LayoutParams(MATCH, MATCH, Gravity.CENTER))
        addView(status, FrameLayout.LayoutParams(WRAP, WRAP, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
        addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> fitVideo() }
    }

    private val stream = ScreenStream(displayId, { host.hostPort }, { host.requestHeight() }, { host.requestKbps() }).apply {
        onSize = { _, _ ->
            host.runOnUiThread {
                fitVideo()
                view.parent?.requestLayout() // the window's layout depends on each screen's shape
            }
        }
        onStatus = { text ->
            host.runOnUiThread {
                status.text = text ?: ""
                status.visibility = if (text.isNullOrEmpty()) View.GONE else View.VISIBLE
            }
        }
        onGone = { host.screenGone(this@ScreenTile) }
        onFrames = { shown -> if (shown == 150L && host.wantsSnapshot) saveSnapshot() }
    }
    private var swallowPress = false

    val connected: Boolean get() = stream.connected

    /** Width divided by height of the screen being shown. */
    val aspect: Float get() = stream.videoW.toFloat() / stream.videoH

    override fun surfaceCreated(holder: SurfaceHolder) = stream.start(holder.surface)

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}

    override fun surfaceDestroyed(holder: SurfaceHolder) = close()

    fun close() = stream.stop()

    /** Queues one input message for the host. */
    fun send(json: String) = stream.send(json)

    /** Debug aid: copy what the decoder drew to a PNG that adb can pull. */
    private fun saveSnapshot() {
        val bmp = Bitmap.createBitmap(stream.videoW, stream.videoH, Bitmap.Config.ARGB_8888)
        val worker = HandlerThread("snapshot").apply { start() }
        PixelCopy.request(video, bmp, { result ->
            if (result == PixelCopy.SUCCESS) {
                val out = File(host.filesDir, "snapshot-$displayId.png")
                out.outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
                Log.i(TAG, "snapshot saved: ${out.absolutePath}")
            } else {
                Log.w(TAG, "snapshot failed: $result")
            }
            worker.quitSafely()
        }, Handler(worker.looper))
    }

    /** Letterbox the video inside the tile, keeping the screen's aspect ratio. */
    private fun fitVideo() {
        val fw = view.width
        val fh = view.height
        if (fw == 0 || fh == 0) return
        val scale = minOf(fw.toFloat() / stream.videoW, fh.toFloat() / stream.videoH)
        val lp = video.layoutParams as FrameLayout.LayoutParams
        val w = (stream.videoW * scale).toInt()
        val h = (stream.videoH * scale).toInt()
        if (lp.width != w || lp.height != h) {
            lp.width = w
            lp.height = h
            video.layoutParams = lp
        }
    }

    /** Where a point of the window falls on this screen (0–1 each way), or null if outside its picture. */
    fun locate(windowX: Float, windowY: Float): Pair<Float, Float>? {
        if (video.width == 0 || video.height == 0) return null
        val at = IntArray(2)
        video.getLocationInWindow(at)
        val x = (windowX - at[0]) / video.width
        val y = (windowY - at[1]) / video.height
        return if (x in 0f..1f && y in 0f..1f) x to y else null
    }

    private fun onPointer(ev: MotionEvent): Boolean {
        val x = (ev.x / video.width).coerceIn(0f, 1f)
        val y = (ev.y / video.height).coerceIn(0f, 1f)
        when (ev.actionMasked) {
            MotionEvent.ACTION_HOVER_MOVE -> send("""{"t":"m","x":$x,"y":$y}""")
            MotionEvent.ACTION_DOWN -> {
                // In the "focus" layout a press on a small screen enlarges it
                // instead of clicking on the computer.
                swallowPress = host.pressed(this)
                if (!swallowPress) {
                    host.heldButton = when {
                        ev.buttonState and MotionEvent.BUTTON_SECONDARY != 0 -> 1
                        ev.buttonState and MotionEvent.BUTTON_TERTIARY != 0 -> 2
                        else -> 0
                    }
                    send("""{"t":"b","b":${host.heldButton},"d":true,"x":$x,"y":$y}""")
                }
            }
            MotionEvent.ACTION_MOVE, MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                if (swallowPress) {
                    if (ev.actionMasked != MotionEvent.ACTION_MOVE) swallowPress = false
                    return true
                }
                // A drag keeps arriving here even after the pointer has left this
                // screen. Hand it to the screen the pointer is over now, so
                // windows and files can be dragged from one screen to another.
                val at = IntArray(2)
                video.getLocationInWindow(at)
                val over = host.screenAt(at[0] + ev.x, at[1] + ev.y)
                if (ev.actionMasked == MotionEvent.ACTION_MOVE) {
                    over?.let { (tile, px, py) -> tile.send("""{"t":"m","x":$px,"y":$py}""") }
                } else {
                    val (tile, px, py) = over ?: Triple(this, x, y)
                    tile.send("""{"t":"b","b":${host.heldButton},"d":false,"x":$px,"y":$py}""")
                }
            }
            MotionEvent.ACTION_SCROLL -> {
                val dx = ev.getAxisValue(MotionEvent.AXIS_HSCROLL) * SCROLL_PIXELS
                val dy = ev.getAxisValue(MotionEvent.AXIS_VSCROLL) * SCROLL_PIXELS
                send("""{"t":"s","dx":$dx,"dy":$dy}""")
            }
            else -> return false
        }
        return true
    }

    companion object {
        private const val TAG = "unafk"
        private const val SCROLL_PIXELS = 40f
        private const val MATCH = FrameLayout.LayoutParams.MATCH_PARENT
        private const val WRAP = FrameLayout.LayoutParams.WRAP_CONTENT
    }
}
