package dev.tunebag.tunebag_device_core

/**
 * Android Device core host seam (ADR-0013 MethodChannel surface).
 *
 * In-process CPython-on-Android was tried and parked (dogfood 06 `wontfix`).
 * Product path is **`tunebag-core` (Rust)** — see dogfood 07. Until that host
 * is wired, every bridge call fails closed with [BridgeException].
 */
class PythonHostBridge {

    class BridgeException(message: String) : Exception(message)

    @Suppress("UNUSED_PARAMETER")
    fun bridgeStart(name: String, dataDir: String?, originFetch: Boolean): Map<String, String> {
        throw notWired()
    }

    fun bridgeStop() {
        // No-op until a Device core host is attached.
    }

    fun bridgePing(): Boolean = false

    @Suppress("UNUSED_PARAMETER")
    fun bridgeInvoke(method: String, args: Map<String, Any>?): Any {
        throw notWired()
    }

    /**
     * Host→Dart section-id push (ids only, JSON ``{"section": "<id>"}``).
     * Caller must hop to the main looper before touching an EventSink.
     */
    @Suppress("UNUSED_PARAMETER")
    fun subscribeNotices(onNotice: (String) -> Unit) {
        throw notWired()
    }

    fun unsubscribeNotices() {
        // No-op until a Device core host is attached.
    }

    private fun notWired(): BridgeException =
        BridgeException(
            "Android Device core host not wired. " +
                "Product path is tunebag-core (Rust); see " +
                ".scratch/shell-dogfood/issues/07-android-rust-device-core.md",
        )
}
