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

/** audio_service base + peer-online FGS MethodChannel (shell-dogfood ticket 13). */
class MainActivity : AudioServiceActivity() {
    private var channel: MethodChannel? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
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
                else -> result.notImplemented()
            }
        }
        registerExitReceiver()
        registerNetworkCallback()
    }

    override fun onDestroy() {
        unregisterNetworkCallback()
        unregisterExitReceiver()
        channel = null
        super.onDestroy()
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

    private fun registerNetworkCallback() {
        if (networkCallback != null) {
            return
        }
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .build()
        val callback = object : ConnectivityManager.NetworkCallback() {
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
        networkCallback = callback
        cm.registerNetworkCallback(request, callback)
        pushUnmeteredWifi()
    }

    private fun unregisterNetworkCallback() {
        val callback = networkCallback ?: return
        networkCallback = null
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        try {
            cm.unregisterNetworkCallback(callback)
        } catch (_: IllegalArgumentException) {
        }
    }

    private fun pushUnmeteredWifi() {
        // NetworkCallback runs on ConnectivityThread; FlutterJNI is main-only.
        val unmetered = isUnmeteredWifi()
        mainHandler.post {
            channel?.invokeMethod("onUnmeteredWifi", unmetered)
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
        private const val REQUEST_POST_NOTIFICATIONS = 13013
    }
}
