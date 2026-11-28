package io.github.juzuli.office_viewer

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Matrix
import android.os.Build

/**
 * Works around `PdfRenderer` before Android 11 drawing a page with a custom
 * `Matrix` as if it had no `/Rotate` entry (it reports the rotated size, but
 * the content is drawn unrotated into it). Fitting the page to the bitmap
 * (null matrix) does honour the rotation, so the rotation is *measured*: a
 * thumbnail drawn the correct way is compared with thumbnails drawn through
 * the matrix path for each candidate rotation, and the best match wins. (The
 * matrix path also flips y about the reported height, see [displayToPage].)
 *
 * The OS API does not expose `/Rotate`; the Dart PDF layer will know it, but
 * this needs nothing from it. Pages that are drawn correctly come out as 0
 * and cost two 48 px renders, once per page.
 */
internal object RotationFix {
    /** Pre-Android-11 devices; newer ones are trusted. */
    val needed: Boolean get() = Build.VERSION.SDK_INT < 30

    private const val THUMB_W = 48

    /**
     * The clockwise rotation (0, 90, 180, 270) the page needs to be drawn
     * upright through a custom matrix.
     */
    fun measure(page: NativePdfPage): Int {
        val w = page.width
        val h = page.height
        if (w <= 0 || h <= 0) return 0
        val tw = THUMB_W
        val th = maxOf(8, Math.round(THUMB_W.toFloat() * h / w))
        var reference: Bitmap? = null
        var probe: Bitmap? = null
        try {
            val ref = Bitmap.createBitmap(tw, th, Bitmap.Config.ARGB_8888)
            reference = ref
            val prb = Bitmap.createBitmap(tw, th, Bitmap.Config.ARGB_8888)
            probe = prb
            ref.eraseColor(Color.WHITE)
            page.render(ref, null, null)

            fun diffFor(rotation: Int): Double {
                prb.eraseColor(Color.WHITE)
                page.render(
                    prb, null,
                    displayToPage(rotation, w, h, tw.toFloat() / w, th.toFloat() / h, 0f, 0f),
                )
                return meanDiff(ref, prb)
            }

            val d0 = diffFor(0)
            if (d0 < 2.0) return 0
            var best = 0
            var bestDiff = d0
            for (r in intArrayOf(90, 180, 270)) {
                val d = diffFor(r)
                if (d < bestDiff - 1.0) {
                    best = r
                    bestDiff = d
                }
            }
            return best
        } finally {
            reference?.recycle()
            probe?.recycle()
        }
    }

    /**
     * A matrix taking a point of the unrotated page to pixels, such that the
     * page ends up displayed with [rotation] applied: unrotated -> display
     * (the page reported as [w] x [h] points after rotation), then
     * translate by `(-left, -top)` and scale by `(sx, sy)`.
     */
    fun displayToPage(
        rotation: Int,
        w: Int,
        h: Int,
        sx: Float,
        sy: Float,
        left: Float,
        top: Float,
    ): Matrix {
        // The renderer flips y about the *reported* (rotated) height, not the
        // unrotated one it draws, so for 90/270 its input is offset by
        // `h - unrotatedHeight` (unrotated height = reported width).
        val unrotatedHeight = if (rotation == 90 || rotation == 270) w else h
        val m = Matrix()
        m.setTranslate(0f, (unrotatedHeight - h).toFloat())
        val u2d = Matrix()
        when (rotation) {
            90 -> u2d.setValues(floatArrayOf(0f, -1f, w.toFloat(), 1f, 0f, 0f, 0f, 0f, 1f))
            180 -> u2d.setValues(floatArrayOf(-1f, 0f, w.toFloat(), 0f, -1f, h.toFloat(), 0f, 0f, 1f))
            270 -> u2d.setValues(floatArrayOf(0f, 1f, 0f, -1f, 0f, h.toFloat(), 0f, 0f, 1f))
            else -> u2d.reset()
        }
        m.postConcat(u2d)
        m.postTranslate(-left, -top)
        m.postScale(sx, sy)
        return m
    }

    private fun meanDiff(a: Bitmap, b: Bitmap): Double {
        val n = a.width * a.height
        val pa = IntArray(n)
        val pb = IntArray(n)
        a.getPixels(pa, 0, a.width, 0, 0, a.width, a.height)
        b.getPixels(pb, 0, b.width, 0, 0, b.width, b.height)
        var sum = 0L
        for (i in 0 until n) {
            val x = pa[i]
            val y = pb[i]
            sum += Math.abs(Color.red(x) - Color.red(y)) +
                Math.abs(Color.green(x) - Color.green(y)) +
                Math.abs(Color.blue(x) - Color.blue(y))
        }
        return sum.toDouble() / (n * 3)
    }
}
