package io.github.juzuli.office_viewer

import java.io.File
import java.io.FileInputStream
import java.io.IOException

/**
 * Finds out cheaply whether a PDF *might* be encrypted, without PDFium.
 *
 * Why: on Android versions whose `PdfRenderer` cannot take a password, opening
 * an encrypted file throws `SecurityException` from the constructor, and the
 * half-constructed renderer is later finalized, which closes a null native
 * document and kills the process (SIGSEGV in `CPDF_Document::~CPDF_Document`,
 * seen on Android 7). So on those devices an encrypted file must never reach
 * the `PdfRenderer` constructor.
 *
 * Every encrypted PDF names its security handler with an `/Encrypt` key in the
 * trailer dictionary (or the xref stream dictionary), and neither is ever
 * inside a compressed object stream, so a raw byte search finds it. A file
 * that merely contains the text `/Encrypt` elsewhere is a false positive; the
 * Dart layer treats the answer as "needs the decrypt-and-rewrite path", which
 * hands back the original bytes for a file that is not encrypted.
 */
internal object EncryptionProbe {
    private val NEEDLE = "/Encrypt".toByteArray(Charsets.US_ASCII)

    fun mightBeEncrypted(file: File): Boolean {
        val buf = ByteArray(64 * 1024)
        var carry = 0
        try {
            FileInputStream(file).use { input ->
                while (true) {
                    val n = input.read(buf, carry, buf.size - carry)
                    if (n <= 0) return false
                    val end = carry + n
                    if (indexOf(buf, end) >= 0) return true
                    // Keep a tail so a match split across reads is found.
                    carry = minOf(NEEDLE.size - 1, end)
                    System.arraycopy(buf, end - carry, buf, 0, carry)
                }
            }
        } catch (_: IOException) {
            return false
        }
    }

    /** True when `%PDF-` appears in the first KiB (where PDFium looks for it). */
    fun hasPdfHeader(file: File): Boolean {
        val head = ByteArray(1024)
        val n = try {
            FileInputStream(file).use { it.read(head) }
        } catch (_: IOException) {
            return false
        }
        val magic = "%PDF-".toByteArray(Charsets.US_ASCII)
        var i = 0
        outer@ while (i + magic.size <= n) {
            for (j in magic.indices) {
                if (head[i + j] != magic[j]) {
                    i++
                    continue@outer
                }
            }
            return true
        }
        return false
    }

    private fun indexOf(buf: ByteArray, end: Int): Int {
        val last = end - NEEDLE.size
        var i = 0
        outer@ while (i <= last) {
            for (j in NEEDLE.indices) {
                if (buf[i + j] != NEEDLE[j]) {
                    i++
                    continue@outer
                }
            }
            return i
        }
        return -1
    }
}
