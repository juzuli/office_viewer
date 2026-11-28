package io.github.juzuli.office_viewer

import android.graphics.Bitmap
import java.util.ArrayDeque
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * A document's small pool of `PdfRenderer` instances.
 *
 * A `PdfRenderer` is not thread safe and has one open page at a time, so two
 * tiles of the same document can render at once only on two renderers. The
 * pool opens the second renderer lazily, when the first is busy.
 *
 * Closing is graceful: idle renderers close at once, busy ones when they are
 * released, and [onClosed] runs after the last one (the caller deletes the
 * temp file there).
 */
internal class RendererPool(
    private val max: Int,
    first: NativePdfDocument,
    private val factory: () -> NativePdfDocument,
    private val onClosed: () -> Unit,
) {
    private val lock = ReentrantLock()
    private val available = lock.newCondition()
    private val idle = ArrayDeque<NativePdfDocument>().apply { add(first) }
    private var created = 1
    private var inUse = 0
    private var closed = false
    private var finished = false

    val isClosed: Boolean get() = lock.withLock { closed }

    /** Runs [block] with exclusive use of one renderer. Throws `closed` once the pool is closed. */
    fun <T> use(block: (NativePdfDocument) -> T): T {
        val doc = acquire()
        try {
            return block(doc)
        } finally {
            release(doc)
        }
    }

    private fun acquire(): NativePdfDocument {
        var open = false
        lock.lock()
        try {
            while (true) {
                if (closed) throw PdfBackendError("closed", "The document was closed.")
                idle.pollFirst()?.let {
                    inUse++
                    return it
                }
                if (created < max) {
                    created++
                    inUse++
                    open = true
                    break
                }
                available.awaitUninterruptibly()
            }
        } finally {
            lock.unlock()
        }
        // Opening parses the file: do it outside the lock.
        check(open)
        try {
            val doc = factory()
            val shutDown = lock.withLock { closed }
            if (shutDown) {
                doc.close()
                lock.withLock {
                    created--
                    inUse--
                    maybeFinish()
                }
                throw PdfBackendError("closed", "The document was closed.")
            }
            return doc
        } catch (e: Throwable) {
            if (e !is PdfBackendError || e.code != "closed") {
                lock.withLock {
                    created--
                    inUse--
                    available.signal()
                    maybeFinish()
                }
            }
            throw e
        }
    }

    private fun release(doc: NativePdfDocument) {
        var closeIt = false
        lock.withLock {
            inUse--
            if (closed) {
                closeIt = true
                created--
            } else {
                idle.addFirst(doc)
                available.signal()
            }
        }
        if (closeIt) {
            safeClose(doc)
            lock.withLock { maybeFinish() }
        }
    }

    /** Idempotent. */
    fun close() {
        val toClose = ArrayList<NativePdfDocument>()
        lock.withLock {
            if (closed) return
            closed = true
            while (true) toClose.add(idle.pollFirst() ?: break)
            created -= toClose.size
            available.signalAll()
        }
        toClose.forEach { safeClose(it) }
        lock.withLock { maybeFinish() }
    }

    // Must hold the lock.
    private fun maybeFinish() {
        if (closed && !finished && created <= 0 && inUse <= 0) {
            finished = true
            try {
                onClosed()
            } catch (_: Throwable) {
            }
        }
    }

    private fun safeClose(doc: NativePdfDocument) {
        try {
            doc.close()
        } catch (_: Throwable) {
        }
    }
}

/**
 * Reusable `ARGB_8888` tile bitmaps. Tiles are mostly the same size (512 px
 * squares plus edge tiles), so keeping a few avoids allocating a megabyte per
 * tile. Bounded by bytes; [trim] frees everything.
 */
internal class BitmapPool(private val maxBytes: Long = 8L * 1024 * 1024) {
    private val lock = Any()
    private val pool = ArrayDeque<Bitmap>()
    private var bytes = 0L

    /** A bitmap of exactly [w] x [h], contents undefined. May throw OutOfMemoryError. */
    fun acquire(w: Int, h: Int): Bitmap {
        synchronized(lock) {
            val it = pool.iterator()
            while (it.hasNext()) {
                val b = it.next()
                if (b.width == w && b.height == h && !b.isRecycled) {
                    it.remove()
                    bytes -= b.allocationByteCount
                    return b
                }
            }
        }
        return Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    }

    fun release(bitmap: Bitmap) {
        if (bitmap.isRecycled) return
        synchronized(lock) {
            if (bitmap.allocationByteCount > maxBytes) {
                bitmap.recycle()
                return
            }
            pool.addFirst(bitmap)
            bytes += bitmap.allocationByteCount
            while (bytes > maxBytes) {
                val old = pool.pollLast() ?: break
                bytes -= old.allocationByteCount
                old.recycle()
            }
        }
    }

    fun trim() {
        synchronized(lock) {
            while (true) (pool.pollFirst() ?: break).recycle()
            bytes = 0
        }
    }
}
