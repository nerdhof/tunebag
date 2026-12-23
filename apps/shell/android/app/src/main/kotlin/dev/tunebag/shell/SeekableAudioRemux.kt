package dev.tunebag.shell

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import java.io.File
import java.io.FileInputStream
import java.nio.ByteBuffer

/**
 * Remux multi-`sidx` fragmented MP4 (SoundCloud HLS AAC) to a progressive
 * MPEG-4 that ExoPlayer can seek. In-place replace of [path].
 *
 * @return true when a remux ran successfully; false when already seekable
 *   or remux was not needed / failed.
 */
object SeekableAudioRemux {
    private val SIDX = byteArrayOf(0x73, 0x69, 0x64, 0x78) // "sidx"

    fun ensureSeekable(path: String): Boolean {
        val src = File(path)
        if (!src.isFile) {
            return false
        }
        if (!needsRemux(src)) {
            return false
        }
        val tmp = File(src.parentFile, ".${src.name}.tunebag-remux.tmp.m4a")
        try {
            if (tmp.exists() && !tmp.delete()) {
                return false
            }
            remux(src, tmp)
            if (!tmp.isFile || tmp.length() < 64) {
                tmp.delete()
                return false
            }
            // Replace original: rename into place, or copy+delete across FS.
            if (!tmp.renameTo(src)) {
                tmp.copyTo(src, overwrite = true)
                tmp.delete()
            }
            return true
        } catch (e: Exception) {
            tmp.delete()
            throw e
        }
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

    private fun remux(src: File, dest: File) {
        val extractor = MediaExtractor()
        extractor.setDataSource(src.absolutePath)
        try {
            var audioTrack = -1
            var format: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    audioTrack = i
                    format = f
                    break
                }
            }
            if (audioTrack < 0 || format == null) {
                throw IllegalStateException("no audio track in ${src.path}")
            }
            extractor.selectTrack(audioTrack)
            val muxer = MediaMuxer(dest.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            try {
                val outTrack = muxer.addTrack(format)
                muxer.start()
                val maxInput = if (format.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
                    format.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE)
                } else {
                    256 * 1024
                }
                val buffer = ByteBuffer.allocateDirect(maxInput.coerceAtLeast(64 * 1024))
                val info = MediaCodec.BufferInfo()
                while (true) {
                    val sampleSize = extractor.readSampleData(buffer, 0)
                    if (sampleSize < 0) {
                        break
                    }
                    info.offset = 0
                    info.size = sampleSize
                    info.presentationTimeUs = extractor.sampleTime
                    info.flags = extractor.sampleFlags
                    muxer.writeSampleData(outTrack, buffer, info)
                    extractor.advance()
                }
                muxer.stop()
            } finally {
                muxer.release()
            }
        } finally {
            extractor.release()
        }
    }
}
