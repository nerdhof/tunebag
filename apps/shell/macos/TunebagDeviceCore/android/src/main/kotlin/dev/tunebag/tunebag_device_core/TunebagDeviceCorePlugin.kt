package dev.tunebag.tunebag_device_core

import android.bluetooth.BluetoothAdapter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import java.util.concurrent.Executors

/**
 * Android MethodChannel bridge for Device core (ADR-0013 / ADR-0014).
 * Host is tunebag-core via [RustHostBridge] (dogfood 07).
 *
 * All FFI work runs on a dedicated single-thread executor (macOS ``hostQueue`` parity).
 * [EventChannel.EventSink] stays main-only.
 */
class TunebagDeviceCorePlugin : FlutterPlugin, MethodCallHandler, EventChannel.StreamHandler {
    private lateinit var channel: MethodChannel
    private lateinit var noticeChannel: EventChannel
    private val mainHandler = Handler(Looper.getMainLooper())
    /** Serial queue for all tunebag-core FFI (never block main waiting on it). */
    private val hostExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "dev.tunebag.device_core.host").apply { isDaemon = true }
    }
    /** Main thread only. */
    private var noticeSink: EventChannel.EventSink? = null
    private var applicationContext: android.content.Context? = null
    private var deviceId: String? = null
    private val host = RustHostBridge()
    private var lanDiscovery: TunebagLanDiscovery? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = binding.applicationContext
        lanDiscovery = TunebagLanDiscovery(binding.applicationContext)
        channel = MethodChannel(binding.binaryMessenger, "dev.tunebag/device_core")
        channel.setMethodCallHandler(this)
        // Host→Dart section-id push (ids only; Dart pulls snapshots with ``invoke``).
        noticeChannel = EventChannel(binding.binaryMessenger, "dev.tunebag/device_core/notices")
        noticeChannel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        noticeSink = events
        // Never hostExecutor.get() from main: start/invoke already occupy that thread.
        hostExecutor.execute {
            try {
                host.subscribeNotices { json ->
                    // Host callback thread -> platform (main) thread; EventSink is main-only.
                    mainHandler.post { noticeSink?.success(json) }
                }
            } catch (e: RustHostBridge.BridgeException) {
                mainHandler.post {
                    noticeSink = null
                    events.error("NOTICES_FAILED", e.message, null)
                }
            }
        }
    }

    override fun onCancel(arguments: Any?) {
        noticeSink = null
        hostExecutor.execute { host.unsubscribeNotices() }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        noticeSink = null
        hostExecutor.execute { host.unsubscribeNotices() }
        noticeChannel.setStreamHandler(null)
        channel.setMethodCallHandler(null)
        lanDiscovery?.shutdown()
        lanDiscovery = null
        applicationContext = null
        hostExecutor.shutdown()
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "start" -> start(call, result)
            "systemDeviceName" -> result.success(readSystemDeviceName())
            "stop" -> {
                hostExecutor.execute {
                    host.bridgeStop()
                    mainHandler.post {
                        lanDiscovery?.withdraw()
                        deviceId = null
                        result.success(null)
                    }
                }
            }
            "deviceId" -> {
                val id = deviceId
                if (id != null) {
                    result.success(id)
                } else {
                    result.error("NOT_STARTED", "Device core not started", null)
                }
            }
            "ping" -> {
                hostExecutor.execute {
                    val alive = host.bridgePing()
                    mainHandler.post { result.success(alive) }
                }
            }
            "invoke" -> invokeBridge(call, result)
            else -> result.notImplemented()
        }
    }

    /** User-visible device name (Settings), else Bluetooth name; never Build.MODEL. */
    private fun readSystemDeviceName(): String? {
        val ctx = applicationContext ?: return null
        val global = Settings.Global.getString(ctx.contentResolver, Settings.Global.DEVICE_NAME)
            ?.trim()
        if (!global.isNullOrEmpty()) return global
        return try {
            @Suppress("DEPRECATION")
            val adapter = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                ctx.getSystemService(android.bluetooth.BluetoothManager::class.java)?.adapter
            } else {
                BluetoothAdapter.getDefaultAdapter()
            }
            adapter?.name?.trim()?.takeIf { it.isNotEmpty() }
        } catch (_: SecurityException) {
            null
        }
    }

    private fun invokeBridge(call: MethodCall, result: Result) {
        val args = call.arguments as? Map<*, *>
        val method = args?.get("method") as? String
        if (method == null) {
            result.error("BAD_ARGS", "invoke requires method", null)
            return
        }
        @Suppress("UNCHECKED_CAST")
        val payload = args["args"] as? Map<String, Any?>
        if (method == "refreshDiscovery") {
            browseThenRefresh(result)
            return
        }
        hostExecutor.execute {
            try {
                val value = host.bridgeInvoke(method, payload)
                if (method.startsWith("pairSession")) {
                    publishAdvertisement()
                }
                mainHandler.post { result.success(value) }
            } catch (e: RustHostBridge.BridgeException) {
                mainHandler.post { result.error("INVOKE_FAILED", e.message, null) }
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun browseThenRefresh(result: Result) {
        val nsd = lanDiscovery
        if (nsd == null) {
            hostExecutor.execute {
                try {
                    val value = host.bridgeInvoke("refreshDiscovery", null)
                    mainHandler.post { result.success(value) }
                } catch (e: RustHostBridge.BridgeException) {
                    mainHandler.post { result.error("INVOKE_FAILED", e.message, null) }
                }
            }
            return
        }
        nsd.browse { ads ->
            hostExecutor.execute {
                try {
                    val value = host.bridgeInvoke("refreshDiscovery", mapOf("ads" to ads))
                    publishAdvertisement()
                    mainHandler.post { result.success(value) }
                } catch (e: RustHostBridge.BridgeException) {
                    mainHandler.post { result.error("INVOKE_FAILED", e.message, null) }
                }
            }
        }
    }

    private fun firstBrowse() {
        val nsd = lanDiscovery ?: return
        mainHandler.post {
            nsd.browse { ads ->
                hostExecutor.execute {
                    try {
                        host.bridgeInvoke("refreshDiscovery", mapOf("ads" to ads))
                    } catch (_: RustHostBridge.BridgeException) {
                    }
                }
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun publishAdvertisement() {
        val nsd = lanDiscovery ?: return
        try {
            val ad = host.bridgeInvoke("discoveryAdvertisement", null) as? Map<String, Any?> ?: return
            mainHandler.post { nsd.advertise(ad) }
        } catch (_: RustHostBridge.BridgeException) {
        }
    }

    private fun start(call: MethodCall, result: Result) {
        @Suppress("UNCHECKED_CAST")
        val args = call.arguments as? Map<String, Any>
        val name = (args?.get("deviceName") as? String) ?: "DoridBag"
        val dataDir = args?.get("dataDir") as? String
        val originFetch = readOriginFetchCapability()
        hostExecutor.execute {
            try {
                if (originFetch) {
                    prepareYtdlpForOrigin()
                }
                val payload = host.bridgeStart(name, dataDir, originFetch)
                publishAdvertisement()
                mainHandler.post {
                    deviceId = payload["deviceId"]
                    result.success(null)
                }
                firstBrowse()
            } catch (e: RustHostBridge.BridgeException) {
                mainHandler.post { result.error("START_FAILED", e.message, null) }
            } catch (e: UnsatisfiedLinkError) {
                mainHandler.post {
                    result.error(
                        "START_FAILED",
                        "libtunebag_core not loaded (build NDK arm64 via scripts/build_tunebag_core_android.sh): ${e.message}",
                        null,
                    )
                }
            }
        }
    }

    /** SKU flavor sets ``dev.tunebag.origin_fetch`` in the app manifest (full vs restricted). */
    private fun readOriginFetchCapability(): Boolean {
        val ctx = applicationContext ?: return true
        return try {
            val info = ctx.packageManager.getApplicationInfo(
                ctx.packageName,
                PackageManager.GET_META_DATA,
            )
            info.metaData?.getBoolean("dev.tunebag.origin_fetch", true) ?: true
        } catch (_: PackageManager.NameNotFoundException) {
            true
        }
    }

    /**
     * Full SKU may ship `assets/yt-dlp` (see `scripts/bundle_ytdlp_android.sh`). Extract to
     * files dir and export `TUNEBAG_YTDLP` so Rust origin residual can spawn it.
     * Restricted never calls this (`originFetch` false).
     */
    private fun prepareYtdlpForOrigin() {
        val ctx = applicationContext ?: return
        val out = java.io.File(ctx.filesDir, "yt-dlp")
        try {
            ctx.assets.open("yt-dlp").use { input ->
                java.io.FileOutputStream(out).use { output -> input.copyTo(output) }
            }
            out.setExecutable(true, false)
            android.system.Os.setenv("TUNEBAG_YTDLP", out.absolutePath, true)
        } catch (_: java.io.FileNotFoundException) {
            // Asset optional until bundled; hearthis/Bandcamp still work via native HTTP.
        } catch (_: Exception) {
        }
    }
}
