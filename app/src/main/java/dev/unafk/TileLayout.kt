package dev.unafk

import android.content.Context
import android.graphics.Rect
import android.view.View
import android.view.ViewGroup
import kotlin.math.ceil
import kotlin.math.sqrt

/**
 * Arranges the host's screens inside the stream window. The window itself is
 * placed by Horizon OS; this decides how the screens share it.
 */
class TileLayout(context: Context) : ViewGroup(context) {
    enum class Mode(val label: String) {
        ROW("Side by side"),
        COLUMN("Stacked"),
        GRID("Grid"),
        FOCUS("One large"),
    }

    var mode = Mode.ROW
        set(value) { field = value; requestLayout() }

    /** The screens in display order, each with its width-to-height ratio. */
    var tiles: List<Pair<View, () -> Float>> = emptyList()
        set(value) { field = value; requestLayout() }

    /** The screen shown large in [Mode.FOCUS]. */
    var focused: View? = null
        set(value) { field = value; requestLayout() }

    private val gap = (6 * resources.displayMetrics.density).toInt()

    override fun onMeasure(widthSpec: Int, heightSpec: Int) {
        val w = MeasureSpec.getSize(widthSpec)
        val h = MeasureSpec.getSize(heightSpec)
        setMeasuredDimension(w, h)
        for ((view, rect) in cells(w, h)) {
            view.measure(
                MeasureSpec.makeMeasureSpec(rect.width(), MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(rect.height(), MeasureSpec.EXACTLY),
            )
        }
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        for ((view, rect) in cells(r - l, b - t)) view.layout(rect.left, rect.top, rect.right, rect.bottom)
    }

    private fun cells(w: Int, h: Int): List<Pair<View, Rect>> {
        val n = tiles.size
        if (n == 0 || w <= 0 || h <= 0) return emptyList()
        val views = tiles.map { it.first }
        if (n == 1) return listOf(views[0] to Rect(0, 0, w, h))
        return when (mode) {
            // Each screen gets room in proportion to its shape, so they end up the same height.
            Mode.ROW -> {
                val shapes = tiles.map { it.second() }
                val usable = w - gap * (n - 1)
                var x = 0
                views.mapIndexed { i, v ->
                    val cw = (usable * shapes[i] / shapes.sum()).toInt()
                    (v to Rect(x, 0, x + cw, h)).also { x += cw + gap }
                }
            }
            Mode.COLUMN -> {
                val shapes = tiles.map { 1f / it.second() }
                val usable = h - gap * (n - 1)
                var y = 0
                views.mapIndexed { i, v ->
                    val ch = (usable * shapes[i] / shapes.sum()).toInt()
                    (v to Rect(0, y, w, y + ch)).also { y += ch + gap }
                }
            }
            Mode.GRID -> {
                val cols = ceil(sqrt(n.toDouble())).toInt()
                val rows = ceil(n / cols.toDouble()).toInt()
                val cw = (w - gap * (cols - 1)) / cols
                val ch = (h - gap * (rows - 1)) / rows
                views.mapIndexed { i, v ->
                    val x = (i % cols) * (cw + gap)
                    val y = (i / cols) * (ch + gap)
                    v to Rect(x, y, x + cw, y + ch)
                }
            }
            Mode.FOCUS -> {
                val big = focused?.takeIf { it in views } ?: views[0]
                val small = views - big
                val stripW = w / 5
                val ch = (h - gap * (small.size - 1)) / small.size
                listOf(big to Rect(0, 0, w - stripW - gap, h)) + small.mapIndexed { i, v ->
                    val y = i * (ch + gap)
                    v to Rect(w - stripW, y, w, y + ch)
                }
            }
        }
    }
}
