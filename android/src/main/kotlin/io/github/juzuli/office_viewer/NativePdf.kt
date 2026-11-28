package io.github.juzuli.office_viewer

import android.graphics.Bitmap
import android.graphics.Matrix
import android.graphics.Rect
import android.graphics.pdf.LoadParams
import android.graphics.pdf.PdfRenderer
import android.graphics.pdf.PdfRendererPreV
import android.graphics.pdf.RenderParams
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.ext.SdkExtensions
import java.io.IOException

/** How this device's `PdfRenderer` handles passwords. */
internal enum class PasswordMode(val platformName: String) {
    /** Classic `PdfRenderer(fd)`: throws SecurityException for any password. */
    NONE("android-pdfrenderer"),

    /** API 31-34 with SDK extension 13: `PdfRendererPreV(fd, LoadParams)`. */
    PRE_V("android-pdfrenderer-prev"),

    /** API 35+: `PdfRenderer(fd, LoadParams)`. */
    V("android-pdfrenderer-v");

    val supportsPassword: Boolean get() = this != NONE

    companion object {
        fun detect(): PasswordMode {
            val sdk = Build.VERSION.SDK_INT
            if (sdk >= 35) return V
            if (sdk >= 30) {
                try {
                    if (SdkExtensions.getExtensionVersion(Build.VERSION_CODES.S) >= 13) {
                        return PRE_V
                    }
                } catch (_: Throwable) {
                    // Extension lookup is best effort.
                }
            }
            return NONE
        }
    }
}

/** A failure the Dart side understands (becomes a `FlutterError`). */
internal class PdfBackendError(val code: String, message: String, cause: Throwable? = null) :
    RuntimeException(message, cause) {
    fun toFlutterError() = FlutterError(code, message, null)
}

/** One page of an open document. Only one page of a document is open at a time. */
internal interface NativePdfPage : AutoCloseable {
    /** Size in points after the page rotation (the OS reports whole points). */
    val width: Int
    val height: Int

    /** Null [clip] and [matrix] fit the whole page into the bitmap (rotation honoured by every version). */
    fun render(bitmap: Bitmap, clip: Rect?, matrix: Matrix?)
}

/** One `PdfRenderer` instance. Not thread safe. */
internal interface NativePdfDocument : AutoCloseable {
    val pageCount: Int
    fun openPage(index: Int): NativePdfPage
}

private class ClassicPage(private val page: PdfRenderer.Page) : NativePdfPage {
    override val width: Int get() = page.width
    override val height: Int get() = page.height

    override fun render(bitmap: Bitmap, clip: Rect?, matrix: Matrix?) {
        page.render(bitmap, clip, matrix, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
    }

    override fun close() = page.close()
}

/**
 * `PdfRenderer`, with or without `LoadParams` (API 35+). Closing it closes the fd.
 *
 * On Android 7 (and perhaps other versions without password support) a
 * `PdfRenderer` constructor that throws corrupts the PDFium state of the
 * process: the next `PdfRenderer.close()` of any document dies with SIGSEGV
 * in `CPDF_Document::~CPDF_Document`. [Quarantine] stops closing renderers
 * once that has happened.
 */
private class ClassicDocument(
    private val renderer: PdfRenderer,
    private val pfd: ParcelFileDescriptor,
) : NativePdfDocument {
    override val pageCount: Int get() = renderer.pageCount
    override fun openPage(index: Int): NativePdfPage = ClassicPage(renderer.openPage(index))
    override fun close() {
        if (Quarantine.active) {
            // Never close it (that would crash); keep it reachable so the
            // finalizer, which closes it too, never runs. Free the fd.
            Quarantine.hold(renderer)
            try {
                pfd.close()
            } catch (_: IOException) {
            }
        } else {
            renderer.close()
        }
    }
}

/** See [ClassicDocument]. Only ever tripped on devices without password support. */
internal object Quarantine {
    @Volatile
    var active = false
        private set
    private val held = ArrayList<Any>()

    fun trip() {
        active = true
    }

    fun hold(renderer: Any) {
        synchronized(held) { held.add(renderer) }
    }
}

private val RENDER_PARAMS: RenderParams by lazy {
    RenderParams.Builder(RenderParams.RENDER_MODE_FOR_DISPLAY).build()
}

private class PreVPage(private val page: PdfRendererPreV.Page) : NativePdfPage {
    override val width: Int get() = page.width
    override val height: Int get() = page.height

    override fun render(bitmap: Bitmap, clip: Rect?, matrix: Matrix?) {
        page.render(bitmap, clip, matrix, RENDER_PARAMS)
    }

    override fun close() = page.close()
}

private class PreVDocument(private val renderer: PdfRendererPreV) : NativePdfDocument {
    override val pageCount: Int get() = renderer.pageCount
    override fun openPage(index: Int): NativePdfPage = PreVPage(renderer.openPage(index))
    override fun close() = renderer.close()
}

internal object NativePdf {
    /**
     * Opens [pfd] (which must be seekable) with the right renderer for [mode].
     * The renderer owns [pfd] from then on; on failure it is closed here.
     *
     * Where [mode] has no password support the password is ignored and an
     * encrypted file is reported as `password_required`; where it has, a
     * rejected password is `incorrect_password`.
     */
    fun open(pfd: ParcelFileDescriptor, password: String?, mode: PasswordMode): NativePdfDocument {
        try {
            return when (mode) {
                PasswordMode.V -> ClassicDocument(PdfRenderer(pfd, loadParams(password)), pfd)
                PasswordMode.PRE_V -> PreVDocument(PdfRendererPreV(pfd, loadParams(password)))
                PasswordMode.NONE -> ClassicDocument(PdfRenderer(pfd), pfd)
            }
        } catch (e: SecurityException) {
            tripIfLegacy(mode)
            closeQuietly(pfd)
            if (password != null && mode.supportsPassword) {
                throw PdfBackendError("incorrect_password", "The password is incorrect.", e)
            }
            throw PdfBackendError("password_required", "The PDF is password protected.", e)
        } catch (e: IOException) {
            tripIfLegacy(mode)
            closeQuietly(pfd)
            throw PdfBackendError("corrupt", "Not a valid PDF: ${e.message}", e)
        } catch (e: IllegalArgumentException) {
            tripIfLegacy(mode)
            closeQuietly(pfd)
            throw PdfBackendError("corrupt", "Cannot open the PDF: ${e.message}", e)
        } catch (e: Throwable) {
            tripIfLegacy(mode)
            closeQuietly(pfd)
            throw e
        }
    }

    private fun tripIfLegacy(mode: PasswordMode) {
        if (!mode.supportsPassword) Quarantine.trip()
    }

    private fun loadParams(password: String?): LoadParams {
        val builder = LoadParams.Builder()
        if (password != null) builder.setPassword(password)
        return builder.build()
    }

    private fun closeQuietly(pfd: ParcelFileDescriptor) {
        try {
            pfd.close()
        } catch (_: IOException) {
        }
    }
}
