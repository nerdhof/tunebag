package dev.tunebag.tunebag_device_core

import org.json.JSONArray
import org.json.JSONObject

/**
 * JNI/Chaquopy façade → [tunebag.device_shell_host.bridge_*] (ADR-0013).
 *
 * Wiring plan:
 * 1. Run [scripts/bundle_python_android.sh] before release.
 * 2. Enable Chaquopy in [apps/shell/android] and pip-install the staged tree.
 * 3. Hold the GIL around every bridge call from platform-channel threads.
 * 4. Do not finalize Python on activity [onStop] while the media foreground service plays.
 */
class PythonHostBridge {

    class BridgeException(message: String) : Exception(message)

    private var initialized = false

  fun bridgeStart(name: String, dataDir: String?, originFetch: Boolean): Map<String, String> {
        ensurePythonEmbedded()
        return invokeBridgeMap("bridge_start", JSONObject().apply {
            put("name", name)
            if (dataDir != null) put("data_dir", dataDir)
            put("origin_fetch", originFetch)
        })
    }

    fun bridgeStop() {
        if (!initialized) return
        runPythonBridge("bridge_stop", null)
    }

    fun bridgePing(): Boolean {
        if (!initialized) return false
        return runPythonBridge("bridge_ping", null)?.toString() == "true"
    }

    fun bridgeInvoke(method: String, args: Map<String, Any>?): Any {
        ensurePythonEmbedded()
        val payload = args?.let { mapToJson(it) }
        val raw = runPythonBridge("bridge_invoke_json", JSONObject().apply {
            put("method", method)
            put("args", payload ?: JSONObject())
        }) ?: throw BridgeException("bridge_invoke returned null")
        return parseJsonValue(raw.toString())
    }

    private fun ensurePythonEmbedded() {
        if (initialized) return
        // TODO(chaquopy): Python.start(AndroidPlatform(ctx)); import tunebag.device_shell_host
        throw BridgeException(
            "Android CPython embed not bundled yet. " +
                "Run scripts/bundle_python_android.sh and wire Chaquopy per apps/shell/android/README.md",
        )
    }

    @Suppress("UNUSED_PARAMETER")
    private fun runPythonBridge(attr: String, args: JSONObject?): Any? {
        // Placeholder until Chaquopy pip block is enabled in the app Gradle file.
        initialized = false
        return null
    }

    private fun invokeBridgeMap(attr: String, args: JSONObject): Map<String, String> {
        val value = runPythonBridge(attr, args)
            ?: throw BridgeException("$attr returned null")
        val obj = JSONObject(value.toString())
        val out = linkedMapOf<String, String>()
        obj.keys().forEach { key -> out[key] = obj.getString(key) }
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