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
        private const val BROWSE_MS = 2000L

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
    }

    private val appContext = context.applicationContext
    private val nsd = appContext.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val main = Handler(Looper.getMainLooper())
    private var multicastLock: WifiManager.MulticastLock? = null
    private var registered: NsdServiceInfo? = null
    private var registrationListener: NsdManager.RegistrationListener? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null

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
        val found = LinkedHashMap<String, Map<String, Any?>>()
        val listener = object : NsdManager.DiscoveryListener {
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onServiceLost(serviceInfo: NsdServiceInfo) {}
            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                nsd.resolveService(
                    serviceInfo,
                    object : NsdManager.ResolveListener {
                        override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
                        override fun onServiceResolved(resolved: NsdServiceInfo) {
                            adFrom(resolved)?.let { ad ->
                                val locator = ad["locator"] as? String ?: return
                                synchronized(found) { found[locator] = ad }
                            }
                        }
                    },
                )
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
            stopBrowse()
            val ads = synchronized(found) { found.values.toList() }
            completion(ads)
        }, BROWSE_MS)
    }

    fun shutdown() {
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
        var locator = str("locator")
        if (locator.isEmpty()) {
            val host = info.host?.hostAddress
            if (!host.isNullOrEmpty() && info.port > 0) {
                locator = "https://$host:${info.port}"
            }
        }
        if (locator.isEmpty()) return null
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
