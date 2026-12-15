package dev.tunebag.tunebag_device_core

import android.content.Context
import android.system.Os
import android.util.Log
import org.apache.commons.compress.archivers.zip.ZipArchiveEntry
import org.apache.commons.compress.archivers.zip.ZipFile
import java.io.File
import java.io.FileOutputStream

/**
 * Prepares the full-SKU Android yt-dlp engine for Rust residual origin.
 *
 * Does **not** call youtubedl-android's [YoutubeDL] Java API (R8 + Jackson made
 * that brittle). Full flavor still ships their bionic [libpython.so] /
 * [libpython.zip.so] via Gradle; we unzip the runtime ourselves and read the
 * yt-dlp script from flavor assets (`scripts/bundle_ytdlp_android.sh`).
 */
object YtdlpAndroidEngine {
    private const val TAG = "TunebagYtdlp"
    private const val BASE_NAME = "tunebag-ytdlp"
    private const val PACKAGES_ROOT = "packages"
    private const val PYTHON_DIR = "python"
    private const val YTDLP_DIR = "yt-dlp"
    private const val YTDLP_BIN = "yt-dlp"
    private const val PYTHON_BIN = "libpython.so"
    private const val PYTHON_ZIP = "libpython.zip.so"
    private const val QUICKJS_BIN = "libqjs.so"
    private const val PYTHON_VERSION_MARKER = "python_zip_size"

    fun prepare(context: Context) {
        try {
            prepareOrThrow(context)
        } catch (e: Throwable) {
            Log.w(TAG, "prepare failed: ${e.javaClass.simpleName}: ${e.message}", e)
        }
    }

    private fun prepareOrThrow(context: Context) {
        val nativeLibDir = File(context.applicationInfo.nativeLibraryDir)
        val pythonBin = File(nativeLibDir, PYTHON_BIN)
        val pythonZip = File(nativeLibDir, PYTHON_ZIP)
        if (!pythonBin.isFile || !pythonZip.isFile) {
            throw IllegalStateException(
                "missing $PYTHON_BIN or $PYTHON_ZIP in ${nativeLibDir.absolutePath}",
            )
        }

        val baseDir = File(context.noBackupFilesDir, BASE_NAME)
        val pythonDir = File(File(baseDir, PACKAGES_ROOT), PYTHON_DIR)
        ensurePythonRuntime(pythonZip, pythonDir, context)

        val ytdlpDir = File(baseDir, YTDLP_DIR)
        val ytdlpScript = File(ytdlpDir, YTDLP_BIN)
        ensureYtdlpScript(context, ytdlpScript)

        val pythonHome = File(pythonDir, "usr")
        if (!pythonHome.isDirectory) {
            throw IllegalStateException("python home missing under ${pythonDir.absolutePath}")
        }

        val ldLibraryPath = File(pythonHome, "lib").absolutePath
        val sslCert = File(pythonHome, "etc/tls/cert.pem").absolutePath
        val quickJs = File(nativeLibDir, QUICKJS_BIN)

        Os.setenv("TUNEBAG_YTDLP_PYTHON", pythonBin.absolutePath, true)
        Os.setenv("TUNEBAG_YTDLP", ytdlpScript.absolutePath, true)
        Os.setenv("TUNEBAG_YTDLP_LD_LIBRARY_PATH", ldLibraryPath, true)
        Os.setenv("TUNEBAG_YTDLP_SSL_CERT_FILE", sslCert, true)
        Os.setenv("TUNEBAG_YTDLP_PYTHONHOME", pythonHome.absolutePath, true)
        Os.setenv("TUNEBAG_YTDLP_TMPDIR", context.cacheDir.absolutePath, true)
        // YouTube nsig / EJS challenges need a JS runtime; without it googlevideo often 403s.
        if (quickJs.isFile) {
            Os.setenv("TUNEBAG_YTDLP_JS_RUNTIME", "quickjs:${quickJs.absolutePath}", true)
            Os.setenv("TUNEBAG_YTDLP_PATH_ADD", nativeLibDir.absolutePath, true)
        }
        Log.i(
            TAG,
            "TUNEBAG_YTDLP ready python=$pythonBin script=$ytdlpScript quickjs=${quickJs.isFile}",
        )
    }

    private fun ensurePythonRuntime(pythonZip: File, pythonDir: File, context: Context) {
        val marker = File(context.noBackupFilesDir, PYTHON_VERSION_MARKER)
        val sizeToken = pythonZip.length().toString()
        val current = if (marker.isFile) marker.readText().trim() else ""
        if (pythonDir.isDirectory && current == sizeToken) {
            return
        }
        if (pythonDir.exists()) {
            pythonDir.deleteRecursively()
        }
        pythonDir.mkdirs()
        unzipSymlinkAware(pythonZip, pythonDir)
        marker.writeText(sizeToken)
    }

    private fun ensureYtdlpScript(context: Context, dest: File) {
        dest.parentFile?.mkdirs()
        context.assets.open(YTDLP_BIN).use { input ->
            FileOutputStream(dest).use { output -> input.copyTo(output) }
        }
    }

    /** Same symlink-capable extract youtubedl-android uses (commons-compress). */
    private fun unzipSymlinkAware(zipFile: File, targetDirectory: File) {
        ZipFile(zipFile).use { zip ->
            val entries = zip.entries
            while (entries.hasMoreElements()) {
                val entry = entries.nextElement() as ZipArchiveEntry
                val out = File(targetDirectory, entry.name)
                val canonicalOut = out.canonicalPath
                val canonicalRoot = targetDirectory.canonicalPath + File.separator
                if (!canonicalOut.startsWith(canonicalRoot) && canonicalOut != targetDirectory.canonicalPath) {
                    throw IllegalAccessException("Entry is outside of the target dir: ${entry.name}")
                }
                when {
                    entry.isDirectory -> out.mkdirs()
                    entry.isUnixSymlink -> {
                        out.parentFile?.mkdirs()
                        val target = zip.getUnixSymlink(entry)
                            ?: throw IllegalStateException("symlink without target: ${entry.name}")
                        if (out.exists()) out.delete()
                        Os.symlink(target, out.absolutePath)
                    }
                    else -> {
                        out.parentFile?.mkdirs()
                        zip.getInputStream(entry).use { input ->
                            FileOutputStream(out).use { output -> input.copyTo(output) }
                        }
                    }
                }
            }
        }
    }
}
