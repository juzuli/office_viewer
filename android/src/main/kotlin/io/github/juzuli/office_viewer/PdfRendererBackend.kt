package io.github.juzuli.office_viewer

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Rect
import android.os.ParcelFileDescriptor
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadFactory
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.suspendCancellableCoroutine

/**
 * The Android PDF render backend: draws tiles with the platform's
 * `android.graphics.pdf.PdfRenderer` (no bundled native code).
 *
 * * Bytes are written to a private temp file in `cacheDir/office_viewer/`
 *   (a `PdfRenderer` needs a seekable fd); files opened by path are used in
 *   place. Temp files are deleted when the document closes, and leftovers of
 *   a previous process are swept at startup.
 * * Each document has a [RendererPool] of two renderers; tiles run on a
 *   bounded executor ([RENDER_THREADS] threads shared by all documents).
 * * A tile renders into a pooled `ARGB_8888` bitmap through a scale+translate
 *   `Matrix` (`RENDER_MODE_FOR_DISPLAY`) and is copied out with
 *   `copyPixelsToBuffer` as premultiplied RGBA.
 * * Queued requests can be cancelled; a running one finishes but its reply is
 *   the `cancelled` error. `OutOfMemoryError` becomes `out_of_memory`, which
 *   the Dart side retries at a lower scale.
 *
 * Page sizes are whole points (the OS returns integers) and rotations are
 * reported as 0 (not exposed); the Dart PDF layer refines both.
 */
class PdfRendererBackend(private val context: Context) : PdfHostApi {
    private val mode = PasswordMode.detect()
    private val docs = ConcurrentHashMap<Long, PdfDocumentState>()
    private val jobs = ConcurrentHashMap<Long, TileJob>()
    private val nextDocId = AtomicLong(1)
    private val bitmaps = BitmapPool()
    private val renderExecutor = ThreadPoolExecutor(
        RENDER_THREADS, RENDER_THREADS, 30, TimeUnit.SECONDS,
        LinkedBlockingQueue(), namedThreads("ov-pdf-render"),
    ).apply { allowCoreThreadTimeOut(true) }
    private val openExecutor = ThreadPoolExecutor(
        1, 2, 30, TimeUnit.SECONDS, LinkedBlockingQueue(), namedThreads("ov-pdf-open"),
    ).apply { allowCoreThreadTimeOut(true) }

    init {
        TempFiles.sweepOnce(context)
    }

    override fun info(): PdfBackendInfo = PdfBackendInfo(
        supportsNativePassword = mode.supportsPassword,
        maxConcurrentRenders = RENDER_THREADS.toLong(),
        pixelFormat = 0L,
        platform = mode.platformName,
    )

    override suspend fun openDocument(request: PdfOpenRequest): PdfOpenResult =
        suspendCancellableCoroutine { cont ->
            openExecutor.execute {
                try {
                    cont.resume(openBlocking(request))
                } catch (e: PdfBackendError) {
                    cont.resumeWithException(e.toFlutterError())
                } catch (e: OutOfMemoryError) {
                    cont.resumeWithException(FlutterError("out_of_memory", "Out of memory opening the PDF.", null))
                } catch (e: Throwable) {
                    cont.resumeWithException(FlutterError("unknown", e.toString(), null))
                }
            }
        }

    override suspend fun renderTile(request: PdfTileRequest): PdfTileResult =
        suspendCancellableCoroutine { cont ->
            val doc = docs[request.docId]
            if (doc == null) {
                cont.resumeWithException(FlutterError("closed", "Unknown or closed document.", null))
                return@suspendCancellableCoroutine
            }
            if (request.page < 0 || request.page >= doc.pageCount) {
                cont.resumeWithException(FlutterError("bad_argument", "Page ${request.page} out of range.", null))
                return@suspendCancellableCoroutine
            }
            val job = TileJob(request, doc) { result ->
                result.fold(
                    onSuccess = { cont.resume(it) },
                    onFailure = { cont.resumeWithException(toFlutterError(it)) },
                )
            }
            jobs[request.requestId] = job
            doc.jobs.add(job)
            try {
                renderExecutor.execute(job)
            } catch (e: Throwable) {
                job.finish(Result.failure(PdfBackendError("closed", "The backend is shut down.")))
            }
        }

    override suspend fun cancel(requestId: Long) {
        jobs[requestId]?.cancel()
    }

    override suspend fun closeDocument(docId: Long) {
        val doc = docs.remove(docId) ?: return
        // Queued tiles fail with `closed`; running ones finish first (the pool
        // closes its renderers when they are released).
        doc.jobs.toList().forEach { it.abortIfQueued(PdfBackendError("closed", "The document was closed.")) }
        doc.pool.close()
    }

    override suspend fun trimMemory() {
        bitmaps.trim()
    }

    /** Closes every document and stops the executors (plugin detached). */
    fun shutdown() {
        docs.keys.toList().forEach { id ->
            docs.remove(id)?.let { d ->
                d.jobs.toList().forEach { it.abortIfQueued(PdfBackendError("closed", "The backend was shut down.")) }
                d.pool.close()
            }
        }
        renderExecutor.shutdown()
        openExecutor.shutdown()
        bitmaps.trim()
    }

    // ---- open ----------------------------------------------------------------

    private fun openBlocking(request: PdfOpenRequest): PdfOpenResult {
        val path = request.path
        val bytes = request.bytes
        val file: File
        val owned: Boolean
        if (path != null) {
            file = File(path)
            if (!file.isFile) throw PdfBackendError("not_found", "File not found: $path")
            val max = request.maxBytes
            if (max != null && file.length() > max) {
                throw PdfBackendError("limit", "Document exceeds maxBytes (${file.length()} > $max).")
            }
            owned = false
        } else if (bytes != null) {
            file = TempFiles.write(context, bytes)
            owned = true
        } else {
            throw PdfBackendError("bad_argument", "Neither path nor bytes given.")
        }

        var first: NativePdfDocument? = null
        try {
            // Without native password support, an encrypted or headerless file
            // must not reach the PdfRenderer constructor (see EncryptionProbe).
            if (!mode.supportsPassword && !EncryptionProbe.hasPdfHeader(file)) {
                // A failing constructor poisons PdfRenderer on these devices.
                throw PdfBackendError("corrupt", "Not a PDF (no %PDF- header).")
            }
            if (!mode.supportsPassword && EncryptionProbe.mightBeEncrypted(file)) {
                throw PdfBackendError("password_required", "The PDF may be password protected.")
            }
            first = openRenderer(file, request.password)
            val count = first.pageCount
            if (count <= 0) throw PdfBackendError("corrupt", "The PDF has no pages.")
            val widths = DoubleArray(count)
            val heights = DoubleArray(count)
            for (i in 0 until count) {
                first.openPage(i).use { p ->
                    widths[i] = p.width.toDouble()
                    heights[i] = p.height.toDouble()
                }
            }
            val renderer = first
            val pool = RendererPool(
                RENDERERS_PER_DOCUMENT, renderer,
                factory = { openRenderer(file, request.password) },
                onClosed = { if (owned) file.delete() },
            )
            val docId = nextDocId.getAndIncrement()
            docs[docId] = PdfDocumentState(docId, count, pool)
            first = null
            return PdfOpenResult(
                docId = docId,
                pageWidths = widths.toList(),
                pageHeights = heights.toList(),
                pageRotations = List(count) { 0L },
            )
        } catch (e: FileNotFoundException) {
            if (owned) file.delete()
            throw PdfBackendError("not_found", "Cannot read the file: ${e.message}", e)
        } catch (e: Throwable) {
            if (owned) file.delete()
            throw e
        } finally {
            first?.let {
                try {
                    it.close()
                } catch (_: Throwable) {
                }
            }
        }
    }

    private fun openRenderer(file: File, password: String?): NativePdfDocument {
        val pfd = try {
            ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        } catch (e: IOException) {
            throw PdfBackendError("not_found", "Cannot read ${file.name}: ${e.message}", e)
        }
        return NativePdf.open(pfd, password, mode)
    }

    // ---- tiles ---------------------------------------------------------------

    private inner class TileJob(
        val request: PdfTileRequest,
        val doc: PdfDocumentState,
        private val reply: (Result<PdfTileResult>) -> Unit,
    ) : Runnable {
        private val started = AtomicBoolean(false)
        private val done = AtomicBoolean(false)

        @Volatile
        private var cancelled = false

        /** Replies once; later calls are ignored. */
        fun finish(result: Result<PdfTileResult>) {
            if (!done.compareAndSet(false, true)) return
            jobs.remove(request.requestId, this)
            doc.jobs.remove(this)
            reply(result)
        }

        fun cancel() {
            cancelled = true
            abortIfQueued(PdfBackendError("cancelled", "The tile request was cancelled."))
        }

        /** Drops the job if it has not started; a running job checks [cancelled] itself. */
        fun abortIfQueued(error: PdfBackendError) {
            if (started.get()) {
                if (error.code == "closed") cancelled = true
                return
            }
            if (renderExecutor.remove(this) || !started.get()) {
                finish(Result.failure(error))
            }
        }

        override fun run() {
            if (!started.compareAndSet(false, true)) return
            if (done.get()) return
            val result = try {
                if (cancelled) throw PdfBackendError("cancelled", "The tile request was cancelled.")
                Result.success(renderTile(request, doc, this))
            } catch (e: Throwable) {
                Result.failure(e)
            }
            if (cancelled && result.isSuccess) {
                val code = if (doc.pool.isClosed) "closed" else "cancelled"
                finish(Result.failure(PdfBackendError(code, "The tile request was cancelled.")))
            } else {
                finish(result)
            }
        }

        val isCancelled: Boolean get() = cancelled
    }

    private fun renderTile(request: PdfTileRequest, doc: PdfDocumentState, job: TileJob): PdfTileResult {
        val scale = request.scale
        if (!(scale > 0.0) || !scale.isFinite()) throw PdfBackendError("bad_argument", "Bad scale $scale.")
        val w = Math.ceil(request.width * scale).toInt().coerceIn(1, MAX_TILE_SIDE)
        val h = Math.ceil(request.height * scale).toInt().coerceIn(1, MAX_TILE_SIDE)

        var bitmap: Bitmap? = null
        try {
            bitmap = bitmaps.acquire(w, h)
            bitmap.eraseColor(Color.WHITE)
            val clip = Rect(0, 0, w, h)
            doc.pool.use { renderer ->
                if (job.isCancelled) throw PdfBackendError("cancelled", "The tile request was cancelled.")
                renderer.openPage(request.page.toInt()).use { page ->
                    // Display point (points, after rotation) -> pixel: scale and
                    // translate; on old Android also undo the page rotation the
                    // renderer would otherwise ignore (see RotationFix).
                    val rotation = if (RotationFix.needed) {
                        doc.rotations.getOrPut(request.page.toInt()) { RotationFix.measure(page) }
                    } else {
                        0
                    }
                    val matrix = RotationFix.displayToPage(
                        rotation, page.width, page.height, scale.toFloat(), scale.toFloat(),
                        request.left.toFloat(), request.top.toFloat(),
                    )
                    page.render(bitmap, clip, matrix)
                }
            }
            val rowBytes = bitmap.rowBytes
            val pixels = ByteArray(rowBytes * h)
            bitmap.copyPixelsToBuffer(ByteBuffer.wrap(pixels))
            return PdfTileResult(pixels = pixels, width = w.toLong(), height = h.toLong(), rowBytes = rowBytes.toLong())
        } catch (e: OutOfMemoryError) {
            bitmaps.trim()
            throw PdfBackendError("out_of_memory", "Out of memory rendering a ${w}x$h tile.")
        } finally {
            bitmap?.let { bitmaps.release(it) }
        }
    }

    private fun toFlutterError(t: Throwable): FlutterError = when (t) {
        is PdfBackendError -> t.toFlutterError()
        is OutOfMemoryError -> FlutterError("out_of_memory", "Out of memory.", null)
        is IllegalStateException -> FlutterError("closed", t.message ?: "Renderer closed.", null)
        else -> FlutterError("unknown", t.toString(), null)
    }

    private inner class PdfDocumentState(val id: Long, val pageCount: Int, val pool: RendererPool) {
        val jobs: MutableSet<TileJob> = ConcurrentHashMap.newKeySet()

        /** Measured `/Rotate` per page, on devices that need [RotationFix]. */
        val rotations = ConcurrentHashMap<Int, Int>()
    }

    companion object {
        /** Tiles in flight across all documents. */
        const val RENDER_THREADS = 2
        const val RENDERERS_PER_DOCUMENT = 2
        const val MAX_TILE_SIDE = 4096

        private fun namedThreads(prefix: String): ThreadFactory {
            val n = AtomicInteger()
            return ThreadFactory { r ->
                Thread(r, "$prefix-${n.incrementAndGet()}").apply { isDaemon = true }
            }
        }
    }
}
