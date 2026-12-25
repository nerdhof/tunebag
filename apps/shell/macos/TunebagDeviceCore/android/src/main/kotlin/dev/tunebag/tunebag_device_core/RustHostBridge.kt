package dev.tunebag.tunebag_device_core

import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.io.File

/**
 * Android Device core host over **tunebag-core** (Rust) — dogfood 07 / ADR-0014.
 *
 * Loads `libtunebag_core.so` (`System.loadLibrary`) and calls the same C ABI as macOS
 * `RustHostBridge.swift` via JNI wrappers compiled into that cdylib.
 */
class RustHostBridge {

    class BridgeException(message: String) : Exception(message)

    /**
     * JNI notice sink. Concrete class (not a SAM/`invoke`) so R8 cannot rename
     * the method the native trampoline looks up by name.
     */
    class NoticeCallback(private val handler: (String) -> Unit) {
        @Suppress("unused") // called from JNI by exact name
        fun onNotice(json: String) {
            handler(json)
        }
    }

    /**
     * JNI remux port for Cache fill (a File must be seekable). Concrete class for the same
     * R8 reason as [NoticeCallback]. Called on the Rust download thread; blocks it.
     */
    class FillRemuxCallback {
        /** Writes a progressive copy of [srcPath] to [dstPath]. Null on success, else why not. */
        @Suppress("unused") // called from JNI by exact name
        fun remux(srcPath: String, dstPath: String): String? {
            return try {
                ProgressiveMp4Muxer.remux(File(srcPath), File(dstPath))
                null
            } catch (t: Throwable) {
                t.message ?: t.javaClass.simpleName
            }
        }
    }

    companion object {
        init {
            System.loadLibrary("tunebag_core")
        }

        @JvmStatic
        private external fun nativeEnsureInitialized(): Boolean

        @JvmStatic
        private external fun nativeLastError(): String

        @JvmStatic
        private external fun nativeBridgeStart(
            name: String,
            dataDir: String?,
            originFetch: Boolean,
        ): String?

        @JvmStatic
        private external fun nativeSetFillRemuxer(callback: FillRemuxCallback): Boolean

        @JvmStatic
        private external fun nativeBridgeStop()

        @JvmStatic
        private external fun nativeBridgePing(): Boolean

        @JvmStatic
        private external fun nativeBridgeInvokeJson(method: String, argsJson: String?): String?

        @JvmStatic
        private external fun nativeSubscribeNotices(callback: NoticeCallback): Boolean

        @JvmStatic
        private external fun nativeUnsubscribeNotices()
    }

    fun bridgeStart(name: String, dataDir: String?, originFetch: Boolean): Map<String, String> {
        if (!nativeEnsureInitialized()) {
            throw BridgeException("tunebag-core init failed: ${nativeLastError()}")
        }
        // Before start: start can already kick a Cache fill.
        if (!nativeSetFillRemuxer(FillRemuxCallback())) {
            throw BridgeException(nativeLastError())
        }
        val json = nativeBridgeStart(name, dataDir, originFetch)
            ?: throw BridgeException(nativeLastError())
        return decodeStringMap(json)
    }

    fun bridgeStop() {
        nativeBridgeStop()
    }

    fun bridgePing(): Boolean = nativeBridgePing()

    fun bridgeInvoke(method: String, args: Map<String, Any?>?): Any? {
        val argsJson = if (args == null) {
            "{}"
        } else {
            jsonValue(args).toString()
        }
        val json = nativeBridgeInvokeJson(method, argsJson)
            ?: throw BridgeException(nativeLastError())
        return parseJsonValue(json)
    }

    /**
     * Host→Dart section-id push (ids only, JSON ``{"section": "<id>"}``).
     * Caller must hop to the main looper before touching an EventSink.
     */
    fun subscribeNotices(onNotice: (String) -> Unit) {
        val ok = nativeSubscribeNotices(NoticeCallback(onNotice))
        if (!ok) {
            throw BridgeException(nativeLastError())
        }
    }

    fun unsubscribeNotices() {
        nativeUnsubscribeNotices()
    }

    private fun decodeStringMap(json: String): Map<String, String> {
        val obj = JSONObject(json)
        val out = LinkedHashMap<String, String>()
        for (key in obj.keys()) {
            out[key] = obj.opt(key)?.toString() ?: ""
        }
        return out
    }

    private fun jsonValue(value: Any?): Any {
        return when (value) {
            null -> JSONObject.NULL
            is JSONObject, is JSONArray -> value
            is Map<*, *> -> {
                val obj = JSONObject()
                for ((k, v) in value) {
                    obj.put(k.toString(), jsonValue(v))
                }
                obj
            }
            is Collection<*> -> {
                val arr = JSONArray()
                for (item in value) {
                    arr.put(jsonValue(item))
                }
                arr
            }
            else -> value
        }
    }

    private fun parseJsonValue(json: String): Any? = unwrap(JSONTokener(json).nextValue())

    private fun unwrap(value: Any?): Any? {
        return when (value) {
            null, JSONObject.NULL -> null
            is JSONObject -> {
                val map = HashMap<String, Any?>()
                for (key in value.keys()) {
                    map[key] = unwrap(value.opt(key))
                }
                map
            }
            is JSONArray -> {
                val list = ArrayList<Any?>(value.length())
                for (i in 0 until value.length()) {
                    list.add(unwrap(value.opt(i)))
                }
                list
            }
            else -> value
        }
    }
}
