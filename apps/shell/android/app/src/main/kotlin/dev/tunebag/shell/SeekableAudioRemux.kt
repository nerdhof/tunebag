package dev.tunebag.shell

import dev.tunebag.tunebag_device_core.ProgressiveMp4Muxer
import java.io.File
import java.io.FileInputStream

/**
 * Remux multi-`sidx` fragmented MP4 (SoundCloud HLS AAC) to a progressive
 * MPEG-4 that ExoPlayer can seek. In-place replace of [path].
 *
 * Sidecar `.${name}.tunebag-seekable` (size + mtimeMs) skips re-scan after a
 * confirmed progressive file or successful remux.
 */
object SeekableAudioRemux {
    private val SIDX = byteArrayOf(0x73, 0x69, 0x64, 0x78) // "sidx"
    private const val SIDECAR_SUFFIX = ".tunebag-seekable"

    /**
     * @return true when a remux ran successfully; false when already seekable
     *   or remux was not needed / failed.
     */
    fun ensureSeekable(path: String): Boolean {
        if (!needsSeekable(path)) {
            return false
        }
        return remuxSeekable(path)
    }

    /** Header + sidecar + stream scan. Writes sidecar when already progressive. */
    fun needsSeekable(path: String): Boolean {
        val src = File(path)
        if (!src.isFile) {
            return false
        }
        if (!looksLikeMp4(src)) {
            return false
        }
        if (sidecarValid(src)) {
            return false
        }
        if (!needsRemux(src)) {
            writeSidecar(src)
            return false
        }
        return true
    }

    /** MediaMuxer remux + sidecar. Caller should have confirmed [needsSeekable]. */
    fun remuxSeekable(path: String): Boolean {
        val src = File(path)
        if (!src.isFile) {
            return false
        }
        val tmp = File(src.parentFile, ".${src.name}.tunebag-remux.tmp.m4a")
        try {
            if (tmp.exists() && !tmp.delete()) {
                return false
            }
            ProgressiveMp4Muxer.remux(src, tmp)
            if (!tmp.isFile || tmp.length() < 64) {
                tmp.delete()
                return false
            }
            // Replace original: rename into place, or copy+delete across FS.
            if (!tmp.renameTo(src)) {
                tmp.copyTo(src, overwrite = true)
                tmp.delete()
            }
            writeSidecar(src)
            return true
        } catch (e: Exception) {
            tmp.delete()
            throw e
        }
    }

    fun looksLikeMp4(file: File): Boolean {
        FileInputStream(file).use { input ->
            val header = ByteArray(32)
            val n = input.read(header)
            if (n < 8) {
                return false
            }
            return header[4] == 0x66.toByte() && // f
                header[5] == 0x74.toByte() && // t
                header[6] == 0x79.toByte() && // y
                header[7] == 0x70.toByte() // p
        }
    }

    fun sidecarFile(audio: File): File {
        return File(audio.parentFile, ".${audio.name}$SIDECAR_SUFFIX")
    }

    fun sidecarValid(audio: File): Boolean {
        val side = sidecarFile(audio)
        if (!side.isFile) {
            return false
        }
        return try {
            val lines = side.readText().trim().lines()
            if (lines.size < 2) {
                return false
            }
            val size = lines[0].trim().toLongOrNull() ?: return false
            val mtimeMs = lines[1].trim().toLongOrNull() ?: return false
            audio.length() == size && audio.lastModified() == mtimeMs
        } catch (_: Exception) {
            false
        }
    }

    fun writeSidecar(audio: File) {
        val side = sidecarFile(audio)
        side.writeText("${audio.length()}\n${audio.lastModified()}\n")
    }

    fun needsRemux(file: File): Boolean {
        FileInputStream(file).use { input ->
            val chunk = ByteArray(256 * 1024)
            var carry = ByteArray(0)
            var count = 0
            while (true) {
                val n = input.read(chunk)
                if (n <= 0) {
                    break
                }
                val window = if (carry.isEmpty()) {
                    chunk.copyOf(n)
                } else {
                    carry + chunk.copyOf(n)
                }
                var i = 0
                while (i + 4 <= window.size) {
                    if (window[i] == SIDX[0] &&
                        window[i + 1] == SIDX[1] &&
                        window[i + 2] == SIDX[2] &&
                        window[i + 3] == SIDX[3]
                    ) {
                        count++
                        if (count > 1) {
                            return true
                        }
                    }
                    i++
                }
                carry = if (window.size >= 3) {
                    window.copyOfRange(window.size - 3, window.size)
                } else {
                    window
                }
            }
        }
        return false
    }
}
