package dev.tunebag.tunebag_device_core

import android.content.Context
import com.chaquo.python.Kwarg
import com.chaquo.python.PyException
import com.chaquo.python.PyObject
import com.chaquo.python.Python
import com.chaquo.python.android.AndroidPlatform
import org.json.JSONArray
import org.json.JSONObject

/**
 * Chaquopy façade → [tunebag.device_shell_host.bridge_*] (ADR-0013).
 *
 * - Run [scripts/bundle_python_android.sh] before `flutter build apk`.
 * - App module applies `com.chaquo.python` and pip-installs the staged tree.
 * - Do not finalize Python on activity [onStop] while the media foreground service plays.
 */
class PythonHostBridge {

    class BridgeException(message: String, cause: Throwable? = null) : Exception(message, cause)

    /**
     * Chaquopy treats a Java/Kotlin object as a Python callable when it exposes `__call__`.
     * Invoked from the Python thread that mutated state — hop to main before EventSink use.
     */
    class NoticeCallable(private val onNotice: (String) -> Unit) {
        @Suppress("FunctionName")
        fun `__call__`(json: String) {
            onNotice(json)
        }
    }

    private var applicationContext: Context? = null
    private var initialized = false
    private var hostModule: PyObject? = null
    private var noticeUnsubscribe: PyObject? = null

    fun attachContext(context: Context) {
        applicationContext = context.applicationContext
    }

    fun bridgeStart(name: String, dataDir: String?, originFetch: Boolean): Map<String, String> {
        ensurePythonEmbedded()
        val module = hostModule ?: throw BridgeException("device_shell_host not loaded")
        return try {
            val kwargs = mutableListOf<Kwarg>()
            if (dataDir != null) {
                kwargs.add(Kwarg("data_dir", dataDir))
            }
            kwargs.add(Kwarg("origin_fetch", originFetch))
            val result = module.callAttr("bridge_start", name, *kwargs.toTypedArray())
            pyObjectToStringMap(result)
        } catch (e: PyException) {
            throw BridgeException("bridge_start failed: ${e.message}", e)
        }
    }

    fun bridgeStop() {
        unsubscribeNotices()
        if (!initialized) return
        val module = hostModule ?: return
        try {
            module.callAttr("bridge_stop")
        } catch (_: PyException) {
            // Best-effort teardown; process may be exiting.
        }
    }

    fun bridgePing(): Boolean {
        if (!initialized) return false
        val module = hostModule ?: return false
        return try {
            module.callAttr("bridge_ping").toBoolean()
        } catch (_: PyException) {
            false
        }
    }

    fun bridgeInvoke(method: String, args: Map<String, Any>?): Any {
        ensurePythonEmbedded()
        val module = hostModule ?: throw BridgeException("device_shell_host not loaded")
        val argsJson = args?.let { mapToJson(it).toString() } ?: "{}"
        return try {
            val raw = module.callAttr("bridge_invoke_json", method, argsJson).toString()
            parseJsonValue(raw)
        } catch (e: PyException) {
            throw BridgeException("bridge_invoke failed: ${e.message}", e)
        }
    }

    /**
     * Host→Dart section-id push: ``bridge_subscribe_notices`` (ids only, JSON
     * ``{"section": "<id>"}``). [onNotice] runs on the Python thread that mutated state,
     * so the caller must hop to the main looper before touching an EventSink.
     */
    fun subscribeNotices(onNotice: (String) -> Unit) {
        ensurePythonEmbedded()
        val module = hostModule ?: throw BridgeException("device_shell_host not loaded")
        unsubscribeNotices()
        try {
            val callable = NoticeCallable(onNotice)
            noticeUnsubscribe = module.callAttr("bridge_subscribe_notices", callable)
        } catch (e: PyException) {
            throw BridgeException("bridge_subscribe_notices failed: ${e.message}", e)
        }
    }

    /** Idempotent; the Python side also ends the subscription on ``bridge_stop``. */
    fun unsubscribeNotices() {
        val unsub = noticeUnsubscribe ?: return
        noticeUnsubscribe = null
        try {
            unsub.callAttr("__call__")
        } catch (_: PyException) {
            try {
                unsub.call()
            } catch (_: PyException) {
                // Ignore — bridge_stop may have already cleared the subscription.
            }
        }
    }

    private fun ensurePythonEmbedded() {
        if (initialized) return
        val ctx = applicationContext
            ?: throw BridgeException(
                "Android CPython embed missing application Context. " +
                    "TunebagDeviceCorePlugin must call attachContext before start.",
            )
        try {
            if (!Python.isStarted()) {
                Python.start(AndroidPlatform(ctx))
            }
            val python = Python.getInstance()
            hostModule = python.getModule("tunebag.device_shell_host")
            initialized = true
        } catch (e: PyException) {
            initialized = false
            hostModule = null
            throw BridgeException(
                "Android CPython embed failed to import tunebag.device_shell_host: ${e.message}. " +
                    "Run scripts/bundle_python_android.sh and rebuild the APK.",
                e,
            )
        } catch (e: RuntimeException) {
            initialized = false
            hostModule = null
            throw BridgeException(
                "Android CPython embed not started: ${e.message}. " +
                    "Run scripts/bundle_python_android.sh and wire Chaquopy per apps/shell/android/README.md",
                e,
            )
        }
    }

    private fun pyObjectToStringMap(value: PyObject): Map<String, String> {
        val jsonModule = Python.getInstance().getModule("json")
        val json = jsonModule.callAttr("dumps", value).toString()
        val obj = JSONObject(json)
        val out = linkedMapOf<String, String>()
        obj.keys().forEach { key -> out[key] = obj.get(key).toString() }
        return out
    }

    private fun mapToJson(map: Map<String, Any>): JSONObject {
        val o = JSONObject()
        map.forEach { (k, v) -> o.put(k, valueToJson(v)) }
        return o
    }

    private fun valueToJson(value: Any): Any = when (value) {
        is Map<*, *> -> {
            val o = JSONObject()
            @Suppress("UNCHECKED_CAST")
            (value as Map<String, Any>).forEach { (k, v) -> o.put(k, valueToJson(v)) }
            o
        }
        is List<*> -> JSONArray().apply { value.forEach { put(valueToJson(it!!)) } }
        else -> value
    }

    private fun parseJsonValue(json: String): Any {
        val trimmed = json.trim()
        return when {
            trimmed.startsWith("{") -> jsonObjectToMap(JSONObject(trimmed))
            trimmed.startsWith("[") -> jsonArrayToList(JSONArray(trimmed))
            trimmed == "true" -> true
            trimmed == "false" -> false
            trimmed == "null" -> JSONObject.NULL
            else -> trimmed.trim('"')
        }
    }

    private fun jsonObjectToMap(obj: JSONObject): Map<String, Any?> {
        val out = linkedMapOf<String, Any?>()
        obj.keys().forEach { key ->
            out[key] = when (val v = obj.get(key)) {
                is JSONObject -> jsonObjectToMap(v)
                is JSONArray -> jsonArrayToList(v)
                JSONObject.NULL -> null
                else -> v
            }
        }
        return out
    }

    private fun jsonArrayToList(arr: JSONArray): List<Any?> {
        val out = ArrayList<Any?>(arr.length())
        for (i in 0 until arr.length()) {
            out.add(
                when (val v = arr.get(i)) {
                    is JSONObject -> jsonObjectToMap(v)
                    is JSONArray -> jsonArrayToList(v)
                    JSONObject.NULL -> null
                    else -> v
                },
            )
        }
        return out
    }
}
