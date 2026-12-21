package dev.tunebag.tunebag_device_core

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import java.net.URI

/**
 * Android DNS-SD for `_tunebag._tcp` (Python zeroconf `SERVICE_TYPE`).
 */
class TunebagLanDiscovery(context: Context) {
    companion object {
        const val SERVICE_TYPE = "_tunebag._tcp"
        /** Empty LAN returns after this. In-flight resolves may run until the cap. */
        private const val BROWSE_QUIET_MS = 2500L
        private const val BROWSE_CAP_MS = 5000L
        private const val BROWSE_SETTLE_MS = 600L

        fun safeName(name: String): String {
            val mapped = name.map { ch ->
                if (ch.isLetterOrDigit() || ch == '-' || ch == '_') ch else '-'
            }.joinToString("")
            return mapped.trim('-').ifEmpty { "tunebag" }
        }

        fun portFromLocator(locator: String): Int? {
            return try {
                val port = URI(locator).port
                if (port > 0) port else null
            } catch (_: Exception) {
                null
            }
        }

        /**
         * Prefer NSD-resolved host:port when TXT locator host disagrees (stale
         * advertise after WLAN change) or TXT is empty.
         */
        fun preferredLocator(
            txtLocator: String,
            resolvedHost: String?,
            resolvedPort: Int?,
        ): String? {
            val txt = txtLocator.trim().trimEnd('/')
            if (!resolvedHost.isNullOrEmpty() && resolvedPort != null && resolvedPort > 0) {
                val host = if (resolvedHost.contains(':') && !resolvedHost.startsWith('[')) {
                    "[$resolvedHost]"
                } else {
                    resolvedHost
                }
                val fromResolve = "https://$host:$resolvedPort"
                if (txt.isEmpty()) return fromResolve
                val txtHost = try {
                    URI(txt).host?.trim()?.lowercase()
                } catch (_: Exception) {
                    null
                }
                val resolvedNorm = resolvedHost.trim().lowercase().removePrefix("[").removeSuffix("]")
                val txtNorm = txtHost?.removePrefix("[")?.removeSuffix("]")
                if (txtNorm == null || txtNorm != resolvedNorm) {
                    return fromResolve
                }
                return txt
            }
            return txt.takeIf { it.isNotEmpty() }
        }
    }

    private val appContext = context.applicationContext
    private val nsd = appContext.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val main = Handler(Looper.getMainLooper())
    private var multicastLock: WifiManager.MulticastLock? = null
    private var registered: NsdServiceInfo? = null
    private var registrationListener: NsdManager.RegistrationListener? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private var browseToken = 0
    private var pendingResolves = 0

    fun advertise(ad: Map<String, Any?>) {
        val locator = ad["locator"] as? String ?: ""
        val port = portFromLocator(locator) ?: run {
            withdraw()
            return
        }
        val info = NsdServiceInfo().apply {
            serviceType = SERVICE_TYPE
            serviceName = safeName((ad["name"] as? String) ?: "tunebag")
            this.port = port
            val fingerprint = (ad["fingerprint"] as? String)
                ?: (ad["short_code"] as? String)
                ?: ""
            val pairing = ad["pairing"] == true
            setAttribute("name", (ad["name"] as? String) ?: "")
            setAttribute("fingerprint", fingerprint)
            setAttribute("short_code", fingerprint)
            setAttribute("locator", locator)
            setAttribute("pairing", if (pairing) "1" else "0")
        }
        withdraw()
        val listener = object : NsdManager.RegistrationListener {
            override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
            override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
            override fun onServiceRegistered(serviceInfo: NsdServiceInfo) {
                registered = serviceInfo
            }
            override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) {
                registered = null
            }
        }
        registrationListener = listener
        try {
            nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (_: Exception) {
            registrationListener = null
        }
    }

    fun withdraw() {
        val listener = registrationListener
        registrationListener = null
        registered = null
        if (listener != null) {
            try {
                nsd.unregisterService(listener)
            } catch (_: Exception) {
            }
        }
    }

    fun browse(completion: (List<Map<String, Any?>>) -> Unit) {
        stopBrowse()
        acquireMulticast()
        val token = ++browseToken
        pendingResolves = 0
        val found = LinkedHashMap<String, Map<String, Any?>>()
        var delivered = false
        fun deliver() {
            if (delivered || token != browseToken) return
            delivered = true
            browseToken++
            stopBrowse()
            val ads = synchronized(found) { found.values.toList() }
            completion(ads)
        }
        fun scheduleSettle() {
            main.postDelayed({
                if (token == browseToken && pendingResolves == 0) deliver()
            }, BROWSE_SETTLE_MS)
        }
        val listener = object : NsdManager.DiscoveryListener {
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onServiceLost(serviceInfo: NsdServiceInfo) {}
            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                pendingResolves++
                try {
                    nsd.resolveService(
                        serviceInfo,
                        object : NsdManager.ResolveListener {
                            override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                                pendingResolves = (pendingResolves - 1).coerceAtLeast(0)
                                scheduleSettle()
                            }
                            override fun onServiceResolved(resolved: NsdServiceInfo) {
                                pendingResolves = (pendingResolves - 1).coerceAtLeast(0)
                                adFrom(resolved)?.let { ad ->
                                    val locator = ad["locator"] as? String ?: return@let
                                    synchronized(found) { found[locator] = ad }
                                }
                                scheduleSettle()
                            }
                        },
                    )
                } catch (_: Exception) {
                    pendingResolves = (pendingResolves - 1).coerceAtLeast(0)
                }
            }
        }
        discoveryListener = listener
        try {
            nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (_: Exception) {
            discoveryListener = null
            releaseMulticast()
            completion(emptyList())
            return
        }
        main.postDelayed({
            if (token == browseToken && pendingResolves == 0 && synchronized(found) { found.isEmpty() }) {
                deliver()
            }
        }, BROWSE_QUIET_MS)
        main.postDelayed({ deliver() }, BROWSE_CAP_MS)
    }

    fun shutdown() {
        browseToken++
        stopBrowse()
        withdraw()
        releaseMulticast()
    }

    private fun stopBrowse() {
        val listener = discoveryListener
        discoveryListener = null
        if (listener != null) {
            try {
                nsd.stopServiceDiscovery(listener)
            } catch (_: Exception) {
            }
        }
        releaseMulticast()
    }

    private fun acquireMulticast() {
        if (multicastLock?.isHeld == true) return
        val wifi = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
        val lock = wifi.createMulticastLock("tunebag-nsd").apply {
            setReferenceCounted(false)
        }
        try {
            lock.acquire()
            multicastLock = lock
        } catch (_: Exception) {
        }
    }

    private fun releaseMulticast() {
        try {
            multicastLock?.takeIf { it.isHeld }?.release()
        } catch (_: Exception) {
        }
        multicastLock = null
    }

    private fun adFrom(info: NsdServiceInfo): Map<String, Any?>? {
        val attrs = info.attributes ?: emptyMap()
        fun str(key: String): String {
            val raw = attrs[key] ?: return ""
            return String(raw, Charsets.UTF_8)
        }
        val txtLocator = str("locator")
        val resolvedHost = info.host?.hostAddress?.takeIf { it.isNotEmpty() }
        val resolvedPort = info.port.takeIf { it > 0 }
        val locator = preferredLocator(txtLocator, resolvedHost, resolvedPort) ?: return null
        val fingerprint = str("fingerprint").ifEmpty { str("short_code") }
        return mapOf(
            "name" to str("name").ifEmpty { info.serviceName },
            "fingerprint" to fingerprint,
            "short_code" to fingerprint,
            "locator" to locator,
            "pairing" to (str("pairing") == "1"),
        )
    }
}
