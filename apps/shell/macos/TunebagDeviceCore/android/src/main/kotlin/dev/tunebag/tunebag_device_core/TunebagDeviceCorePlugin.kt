package dev.tunebag.tunebag_device_core

import android.bluetooth.BluetoothAdapter
import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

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
    /** yt-dlp prep, off the host lane. One thread: a restart must not unzip concurrently. */
    private val ytdlpExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "dev.tunebag.device_core.ytdlp_prep").apply { isDaemon = true }
    }
    /** Off unless `adb shell setprop log.tag.TunebagStartup DEBUG` before launch. */
    private val trace = HostLaneTrace(
        enabled = Log.isLoggable(STARTUP_TRACE_TAG, Log.DEBUG),
        nowMs = { SystemClock.elapsedRealtime() - Process.getStartElapsedRealtime() },
        log = { line -> Log.i(STARTUP_TRACE_TAG, line) },
    )
    private val tickScheduler: ScheduledExecutorService =
        Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "dev.tunebag.device_core.discovery_tick").apply { isDaemon = true }
        }
    /** Main thread only. */
    private var noticeSink: EventChannel.EventSink? = null
    private var applicationContext: android.content.Context? = null
    private var deviceId: String? = null
    private val host = RustHostBridge()
    private var lanDiscovery: TunebagLanDiscovery? = null

    private var wifiNetworkCallback: ConnectivityManager.NetworkCallback? = null
    private var discoveryTick: ScheduledFuture<*>? = null
    private val browseInFlight = AtomicBoolean(false)
    private val networkDebounce = Runnable { passiveRediscovery() }
    /** Null until first Wi‑Fi callback (baseline); then only act on fingerprint change. */
    private var lastWifiFingerprint: String? = null
    /** Seconds until next offline tick; doubles after each offline browse, capped. */
    private var discoveryBackoffSec = DISCOVERY_TICK_MIN_SEC

    companion object {
        private const val STARTUP_TRACE_TAG = "TunebagStartup"
        private const val DISCOVERY_TICK_MIN_SEC = 60L
        private const val DISCOVERY_TICK_MAX_SEC = 15L * 60L
    }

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
        onHostLane("subscribeNotices") {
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
        onHostLane("unsubscribeNotices") { host.unsubscribeNotices() }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        noticeSink = null
        stopDiscoveryMaintenance()
        onHostLane("unsubscribeNotices") { host.unsubscribeNotices() }
        noticeChannel.setStreamHandler(null)
        channel.setMethodCallHandler(null)
        lanDiscovery?.shutdown()
        lanDiscovery = null
        applicationContext = null
        // On the lane, so a `start` job still running can hand off its prep first.
        onHostLane("shutdownYtdlpPrep") { ytdlpExecutor.shutdown() }
        hostExecutor.shutdown()
        tickScheduler.shutdownNow()
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "start" -> start(call, result)
            "systemDeviceName" -> result.success(readSystemDeviceName())
            "stop" -> {
                onHostLane("stop") {
                    stopDiscoveryMaintenance()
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
                onHostLane("ping") {
                    val alive = host.bridgePing()
                    mainHandler.post { result.success(alive) }
                }
            }
            "invoke" -> invokeBridge(call, result)
            else -> result.notImplemented()
        }
    }

    /** All FFI work goes through here so [trace] sees every job that can delay another. */
    private fun onHostLane(label: String, block: () -> Unit) {
        trace.execute(hostExecutor, label, block)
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
        onHostLane(method) {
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
            onHostLane("refreshDiscovery") {
                try {
                    val value = host.bridgeInvoke("refreshDiscovery", null)
                    mainHandler.post { result.success(value) }
                } catch (e: RustHostBridge.BridgeException) {
                    mainHandler.post { result.error("INVOKE_FAILED", e.message, null) }
                }
            }
            return
        }
        browseInFlight.set(true)
        trace.mark("nsd browse start")
        nsd.browse { ads ->
            trace.mark("nsd browse done ads=${ads.size}")
            onHostLane("refreshDiscovery") {
                try {
                    val value = host.bridgeInvoke("refreshDiscovery", mapOf("ads" to ads))
                    publishAdvertisement()
                    mainHandler.post { result.success(value) }
                } catch (e: RustHostBridge.BridgeException) {
                    mainHandler.post { result.error("INVOKE_FAILED", e.message, null) }
                } finally {
                    browseInFlight.set(false)
                }
            }
        }
    }

    /** Fire-and-forget browse + republish (start / Wi‑Fi change / offline tick). */
    private fun passiveRediscovery() {
        if (lanDiscovery == null) return
        if (browseInFlight.get()) return
        trace.mark("passiveRediscovery")
        browseThenRefresh(
            object : Result {
                override fun success(result: Any?) {}
                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {}
                override fun notImplemented() {}
            },
        )
    }

    private fun schedulePassiveRediscovery() {
        resetDiscoveryBackoff()
        // Path change: browse soon, and don't leave a long offline backoff pending.
        scheduleDiscoveryTick(DISCOVERY_TICK_MIN_SEC)
        mainHandler.removeCallbacks(networkDebounce)
        mainHandler.postDelayed(networkDebounce, 1500L)
    }

    private fun resetDiscoveryBackoff() {
        discoveryBackoffSec = DISCOVERY_TICK_MIN_SEC
    }

    private fun startDiscoveryMaintenance() {
        stopDiscoveryMaintenance()
        if (lanDiscovery == null) return
        val ctx = applicationContext ?: return
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        lastWifiFingerprint = null
        resetDiscoveryBackoff()
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                val caps = cm.getNetworkCapabilities(network)
                onWifiPathChanged(wifiFingerprint(network, caps))
            }

            override fun onLost(network: Network) {
                onWifiPathChanged("lost|$network")
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                onWifiPathChanged(wifiFingerprint(network, caps))
            }
        }
        wifiNetworkCallback = callback
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .build()
        try {
            cm.registerNetworkCallback(request, callback)
        } catch (_: Exception) {
            wifiNetworkCallback = null
        }

        scheduleDiscoveryTick(DISCOVERY_TICK_MIN_SEC)
    }

    /**
     * Stable fingerprint for rediscovery (macOS `pathFingerprint` parity).
     * Omit signal / bandwidth — those churn without a real path change.
     */
    private fun wifiFingerprint(network: Network, caps: NetworkCapabilities?): String {
        if (caps == null) return "net|$network"
        val validated = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
        val internet = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        val notMetered = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
        return "net|$network|v=$validated|i=$internet|u=$notMetered"
    }

    private fun onWifiPathChanged(fingerprint: String) {
        val previous = lastWifiFingerprint
        lastWifiFingerprint = fingerprint
        // Skip the first callback (baseline after start); act on later changes.
        if (previous == null || previous == fingerprint) return
        schedulePassiveRediscovery()
    }

    private fun stopDiscoveryMaintenance() {
        mainHandler.removeCallbacks(networkDebounce)
        val ctx = applicationContext
        val callback = wifiNetworkCallback
        wifiNetworkCallback = null
        if (callback != null && ctx != null) {
            try {
                val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                cm?.unregisterNetworkCallback(callback)
            } catch (_: Exception) {
            }
        }
        lastWifiFingerprint = null
        discoveryTick?.cancel(false)
        discoveryTick = null
        resetDiscoveryBackoff()
    }

    private fun scheduleDiscoveryTick(delaySec: Long) {
        discoveryTick?.cancel(false)
        discoveryTick = tickScheduler.schedule(
            { tickDiscovery() },
            delaySec.coerceAtLeast(1L),
            TimeUnit.SECONDS,
        )
    }

    /**
     * Python `tick_discovery`: browse when no trusted Peer is currently live.
     * While offline, exponential backoff (60s → 15m) so failed meet storms cool down.
     */
    private fun tickDiscovery() {
        if (browseInFlight.get()) {
            scheduleDiscoveryTick(discoveryBackoffSec)
            return
        }
        onHostLane("discoveryTick") {
            if (anyTrustedPeerLive()) {
                resetDiscoveryBackoff()
                scheduleDiscoveryTick(DISCOVERY_TICK_MIN_SEC)
                return@onHostLane
            }
            mainHandler.post { passiveRediscovery() }
            discoveryBackoffSec =
                (discoveryBackoffSec * 2).coerceAtMost(DISCOVERY_TICK_MAX_SEC)
            scheduleDiscoveryTick(discoveryBackoffSec)
        }
    }

    /** Must run on [hostExecutor]. */
    @Suppress("UNCHECKED_CAST")
    private fun anyTrustedPeerLive(): Boolean {
        return try {
            val snap = host.bridgeInvoke("peersSnapshot", null) as? Map<*, *> ?: return false
            val peers = snap["peers"] as? List<*> ?: return false
            peers.any { peer ->
                val row = peer as? Map<*, *> ?: return@any false
                row["status"] == "online"
            }
        } catch (_: RustHostBridge.BridgeException) {
            false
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
        onHostLane("start") {
            try {
                phasedStart(
                    originFetch = originFetch,
                    bridgeStart = {
                        trace.span("bridgeStart") {
                            host.bridgeStart(name, dataDir, originFetch)
                        }
                    },
                    coldReady = { payload ->
                        publishAdvertisement()
                        mainHandler.post {
                            deviceId = payload["deviceId"]
                            startDiscoveryMaintenance()
                            result.success(null)
                        }
                    },
                    offLane = { ytdlpExecutor.execute(it) },
                    prepareYtdlp = {
                        trace.span("prepareYtdlpForOrigin") { prepareYtdlpForOrigin() }
                    },
                    kickWarmBoot = { mainHandler.post { kickWarmBoot() } },
                )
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

    /**
     * Main thread, like [onDetachedFromEngine] and `stop`'s reply, so neither can slip in
     * between the check and the submit. Discovery starts here too: its sync can kick a fill,
     * which needs the yt-dlp environment.
     */
    private fun kickWarmBoot() {
        if (hostExecutor.isShutdown || deviceId == null) return
        onHostLane("warmBoot") {
            try {
                // Returns at once: the work runs on core threads.
                host.bridgeInvoke("warmBoot", null)
            } catch (e: RustHostBridge.BridgeException) {
                Log.w(STARTUP_TRACE_TAG, "warmBoot failed: ${e.message}")
            }
        }
        passiveRediscovery()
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
     * Full SKU: init bionic Python + yt-dlp (youtubedl-android) and export
     * `TUNEBAG_YTDLP*` for Rust. Restricted never calls this (`originFetch` false);
     * also swallows linkage errors if the engine class is absent.
     */
    private fun prepareYtdlpForOrigin() {
        val ctx = applicationContext ?: return
        try {
            YtdlpAndroidEngine.prepare(ctx)
        } catch (_: Throwable) {
            // NoClassDefFoundError on restricted, or unexpected init failure.
        }
    }
}
