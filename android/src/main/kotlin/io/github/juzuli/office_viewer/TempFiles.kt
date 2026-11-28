package io.github.juzuli.office_viewer

import android.content.Context
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.atomic.AtomicBoolean

/** Private temp files for PDFs opened from memory (`PdfRenderer` needs a seekable fd). */
internal object TempFiles {
    private val swept = AtomicBoolean(false)

    fun dir(context: Context): File = File(context.cacheDir, "office_viewer")

    /**
     * Deletes temp files a previous process left behind (it was killed before
     * it could close its documents). Runs once per process, before any
     * document of this process exists.
     */
    fun sweepOnce(context: Context) {
        if (!swept.compareAndSet(false, true)) return
        try {
            dir(context).listFiles { f -> f.isFile && f.name.startsWith(PREFIX) }?.forEach { it.delete() }
        } catch (_: SecurityException) {
        }
    }

    /** Writes [bytes] to a new file. */
    fun write(context: Context, bytes: ByteArray): File {
        val dir = dir(context)
        if (!dir.isDirectory && !dir.mkdirs() && !dir.isDirectory) {
            throw PdfBackendError("unknown", "Cannot create the temp directory.")
        }
        val file = File.createTempFile(PREFIX, ".pdf", dir)
        try {
            FileOutputStream(file).use { it.write(bytes) }
            file.setReadable(false, false)
            file.setReadable(true, true)
            return file
        } catch (e: IOException) {
            file.delete()
            throw PdfBackendError("unknown", "Cannot write the temp file: ${e.message}", e)
        }
    }

    /** Number of temp files currently on disk. */
    fun count(context: Context): Int =
        dir(context).listFiles { f -> f.name.startsWith(PREFIX) }?.size ?: 0

    private const val PREFIX = "pdf-"
}
