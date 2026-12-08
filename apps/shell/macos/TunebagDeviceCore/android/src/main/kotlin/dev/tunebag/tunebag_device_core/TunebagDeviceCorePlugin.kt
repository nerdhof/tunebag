package dev.tunebag.tunebag_device_core

import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result

/** Android MethodChannel bridge to in-process ``tunebag.device_shell_host`` (CPython embed). */
class TunebagDeviceCorePlugin : FlutterPlugin, MethodCallHandler, EventChannel.StreamHandler {
    private lateinit var channel: MethodChannel
    private lateinit var noticeChannel: EventChannel
    private val mainHandler = Handler(Looper.getMainLooper())
    /** Main thread only. */
    private var noticeSink: EventChannel.EventSink? = null
    private var applicationContext: android.content.Context? = null
    private var deviceId: String? = null
    private val python = PythonHostBridge()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = binding.applicationContext
        python.attachContext(binding.applicationContext)
        channel = MethodChannel(binding.binaryMessenger, "dev.tunebag/device_core")
        channel.setMethodCallHandler(this)
        // Host→Dart section-id push (ids only; Dart pulls snapshots with ``invoke``).
        noticeChannel = EventChannel(binding.binaryMessenger, "dev.tunebag/device_core/notices")
        noticeChannel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        noticeSink = events
        try {
            python.subscribeNotices { json ->
                // Python callback thread -> platform (main) thread; EventSink is main-only.
                mainHandler.post { noticeSink?.success(json) }
            }
        } catch (e: PythonHostBridge.BridgeException) {
            noticeSink = null
            events.error("NOTICES_FAILED", e.message, null)
        }
    }

    override fun onCancel(arguments: Any?) {
        noticeSink = null
        python.unsubscribeNotices()
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        noticeSink = null
        python.unsubscribeNotices()
        noticeChannel.setStreamHandler(null)
        channel.setMethodCallHandler(null)
        applicationContext = null
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "start" -> start(call, result)
            "stop" -> {
                // Ends the host subscription; Dart re-attaches after the next start.
                python.bridgeStop()
                deviceId = null
                result.success(null)
            }
            "deviceId" -> {
                val id = deviceId
                if (id != null) {
                    result.success(id)
                } else {
                    result.error("NOT_STARTED", "Device core not started", null)
                }
            }
            "ping" -> result.success(python.bridgePing())
            "invoke" -> invokeBridge(call, result)
            else -> result.notImplemented()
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
        val payload = args["args"] as? Map<String, Any>
        try {
            result.success(python.bridgeInvoke(method, payload))
        } catch (e: PythonHostBridge.BridgeException) {
            result.error("INVOKE_FAILED", e.message, null)
        }
    }

    private fun start(call: MethodCall, result: Result) {
        @Suppress("UNCHECKED_CAST")
        val args = call.arguments as? Map<String, Any>
        val name = (args?.get("deviceName") as? String) ?: "Tunebag"
        val dataDir = args?.get("dataDir") as? String
        try {
            val originFetch = readOriginFetchCapability()
            val payload = python.bridgeStart(name, dataDir, originFetch)
            deviceId = payload["deviceId"]
            result.success(null)
        } catch (e: PythonHostBridge.BridgeException) {
            result.error("START_FAILED", e.message, null)
        }
    }

    /** SKU flavor sets ``dev.tunebag.origin_fetch`` in the app manifest (ticket 08). */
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
}