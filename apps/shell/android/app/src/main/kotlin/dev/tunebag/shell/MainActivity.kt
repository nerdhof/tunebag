package dev.tunebag.shell

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** audio_service base + peer-online FGS MethodChannel (shell-dogfood ticket 13). */
class MainActivity : AudioServiceActivity() {
    private var channel: MethodChannel? = null
    private var pathsChannel: MethodChannel? = null
    private var wifiNetworkCallback: ConnectivityManager.NetworkCallback? = null
    private var defaultNetworkCallback: ConnectivityManager.NetworkCallback? = null
    private var exitReceiver: BroadcastReceiver? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val methodChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL,
        )
        channel = methodChannel
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    ensureNotificationPermission()
                    startOnlineFromCall(call.arguments)
                    result.success(null)
                }
                "stop" -> {
                    TunebagOnlineService.stop(this)
                    result.success(null)
                }
                "setState" -> {
                    startOnlineFromCall(call.arguments)
                    result.success(null)
                }
                "isUnmeteredWifi" -> {
                    result.success(isUnmeteredWifi())
                }
                "isMeteredNetwork" -> {
                    result.success(isMeteredNetwork())
                }
                else -> result.notImplemented()
            }
        }
        val devicePaths = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PATHS_CHANNEL,
        )
        pathsChannel = devicePaths
        devicePaths.setMethodCallHandler { call, result ->
            when (call.method) {
                "sharedMediaMusicDir" -> {
                    try {
                        result.success(sharedMediaMusicDirPath())
                    } catch (e: Exception) {
                        result.error("PATHS_FAILED", e.message, null)
                    }
                }
                "needsSeekableAudio" -> {
                    val path = (call.arguments as? Map<*, *>)?.get("path") as? String
                    if (path.isNullOrBlank()) {
                        result.error("BAD_ARGS", "path required", null)
                        return@setMethodCallHandler
                    }
                    // Scan can take seconds on large progressive files — off UI.
                    Thread {
                        try {
                            val needs = SeekableAudioRemux.needsSeekable(path)
                            mainHandler.post { result.success(needs) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("SEEKABLE_PROBE_FAILED", e.message, null)
                            }
                        }
                    }.start()
                }
                "remuxSeekableAudio" -> {
                    val path = (call.arguments as? Map<*, *>)?.get("path") as? String
                    if (path.isNullOrBlank()) {
                        result.error("BAD_ARGS", "path required", null)
                        return@setMethodCallHandler
                    }
                    // Remux can take seconds on ~70MB podcasts — keep UI thread free.
                    Thread {
                        try {
                            val rewritten = SeekableAudioRemux.remuxSeekable(path)
                            mainHandler.post { result.success(rewritten) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("REMUX_FAILED", e.message, null)
                            }
                        }
                    }.start()
                }
                // Legacy single-shot (probe + remux); prefer split methods above.
                "ensureSeekableAudio" -> {
                    val path = (call.arguments as? Map<*, *>)?.get("path") as? String
                    if (path.isNullOrBlank()) {
                        result.error("BAD_ARGS", "path required", null)
                        return@setMethodCallHandler
                    }
                    Thread {
                        try {
                            val rewritten = SeekableAudioRemux.ensureSeekable(path)
                            mainHandler.post { result.success(rewritten) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("REMUX_FAILED", e.message, null)
                            }
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
        registerExitReceiver()
        registerNetworkCallbacks()
    }

    override fun onDestroy() {
        unregisterNetworkCallbacks()
        unregisterExitReceiver()
        pathsChannel?.setMethodCallHandler(null)
        pathsChannel = null
        channel = null
        super.onDestroy()
    }

    /**
     * App-specific external media music root — POSIX-writable without all-files
     * access (unlike SAF tree paths from the document picker).
     */
    @Suppress("DEPRECATION")
    private fun sharedMediaMusicDirPath(): String {
        val mediaRoots = externalMediaDirs.filterNotNull()
        val root = mediaRoots.firstOrNull() ?: getExternalFilesDir(null) ?: filesDir
        val music = File(root, "music")
        if (!music.exists() && !music.mkdirs()) {
            throw IllegalStateException("Cannot create ${music.absolutePath}")
        }
        return music.absolutePath
    }

    private fun registerExitReceiver() {
        if (exitReceiver != null) {
            return
        }
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action == TunebagOnlineService.ACTION_USER_EXITED) {
                    mainHandler.post {
                        channel?.invokeMethod("onUserExited", null)
                    }
                }
            }
        }
        exitReceiver = receiver
        val filter = IntentFilter(TunebagOnlineService.ACTION_USER_EXITED)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(receiver, filter)
        }
    }

    private fun unregisterExitReceiver() {
        exitReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: IllegalArgumentException) {
            }
        }
        exitReceiver = null
    }

    private fun registerNetworkCallbacks() {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        if (wifiNetworkCallback == null) {
            val wifiRequest = NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .build()
            val wifiCallback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    pushUnmeteredWifi()
                }

                override fun onLost(network: Network) {
                    pushUnmeteredWifi()
                }

                override fun onCapabilitiesChanged(
                    network: Network,
                    networkCapabilities: NetworkCapabilities,
                ) {
                    pushUnmeteredWifi()
                }
            }
            wifiNetworkCallback = wifiCallback
            cm.registerNetworkCallback(wifiRequest, wifiCallback)
            pushUnmeteredWifi()
        }
        if (defaultNetworkCallback == null) {
            // Default network: Cache Metered (cellular / metered Wi‑Fi), not FGS Wi‑Fi gate.
            val defaultCallback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    pushMeteredNetwork()
                }

                override fun onLost(network: Network) {
                    pushMeteredNetwork()
                }

                override fun onCapabilitiesChanged(
                    network: Network,
                    networkCapabilities: NetworkCapabilities,
                ) {
                    pushMeteredNetwork()
                }
            }
            defaultNetworkCallback = defaultCallback
            cm.registerDefaultNetworkCallback(defaultCallback)
            pushMeteredNetwork()
        }
    }

    private fun unregisterNetworkCallbacks() {
        val cm = getSystemService(ConnectivityManager::class.java)
        wifiNetworkCallback?.let { callback ->
            wifiNetworkCallback = null
            try {
                cm?.unregisterNetworkCallback(callback)
            } catch (_: IllegalArgumentException) {
            }
        }
        defaultNetworkCallback?.let { callback ->
            defaultNetworkCallback = null
            try {
                cm?.unregisterNetworkCallback(callback)
            } catch (_: IllegalArgumentException) {
            }
        }
    }

    private fun pushUnmeteredWifi() {
        // NetworkCallback runs on ConnectivityThread; FlutterJNI is main-only.
        val unmetered = isUnmeteredWifi()
        mainHandler.post {
            channel?.invokeMethod("onUnmeteredWifi", unmetered)
        }
    }

    private fun pushMeteredNetwork() {
        val metered = isMeteredNetwork()
        mainHandler.post {
            channel?.invokeMethod("onMetered", metered)
        }
    }

    private fun isUnmeteredWifi(): Boolean {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return false
        val network = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(network) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }

    private fun isMeteredNetwork(): Boolean {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return false
        return cm.isActiveNetworkMetered
    }

    private fun startOnlineFromCall(arguments: Any?) {
        val args = arguments as? Map<*, *>
        val reason = args?.get("reason") as? String
            ?: TunebagOnlineService.REASON_ONLINE
        val title = args?.get("title") as? String
        val text = args?.get("text") as? String
        val progress = (args?.get("progress") as? Number)?.toInt()
        val max = (args?.get("max") as? Number)?.toInt()
        TunebagOnlineService.start(
            this,
            reason = reason,
            title = title,
            text = text,
            progress = progress,
            max = max,
        )
    }

    private fun ensureNotificationPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            return
        }
        val granted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQUEST_POST_NOTIFICATIONS,
            )
        }
    }

    companion object {
        private const val CHANNEL = "dev.tunebag/online_fgs"
        private const val PATHS_CHANNEL = "dev.tunebag/device_paths"
        private const val REQUEST_POST_NOTIFICATIONS = 13013
    }
}
