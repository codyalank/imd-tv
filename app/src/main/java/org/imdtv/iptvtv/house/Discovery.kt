package org.imdtv.iptvtv.house

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.util.Log
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Finds the relay by mDNS: `_housechannel._tcp`, advertised by the relay host's Avahi. mDNS rarely crosses VLANs,
 * so a TV on another VLAN needs the server set in House settings (or by ADB provisioning).
 */
object Discovery {
    private const val SERVICE_TYPE = "_housechannel._tcp."

    suspend fun find(context: Context, timeoutMs: Long = 4_000): String? {
        val nsd = context.getSystemService(Context.NSD_SERVICE) as NsdManager
        val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        val lock = wifi.createMulticastLock("housechannel-nsd").apply { setReferenceCounted(false); acquire() }
        val found = CompletableDeferred<String?>()
        var resolving = false
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onServiceLost(serviceInfo: NsdServiceInfo) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                Log.w(TAG, "mDNS discovery failed to start: $errorCode")
                found.complete(null)
            }
            override fun onServiceFound(info: NsdServiceInfo) {
                if (resolving) return
                resolving = true
                @Suppress("DEPRECATION")
                nsd.resolveService(info, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(si: NsdServiceInfo, errorCode: Int) {
                        Log.w(TAG, "mDNS resolve failed: $errorCode")
                        resolving = false
                    }
                    override fun onServiceResolved(si: NsdServiceInfo) {
                        @Suppress("DEPRECATION")
                        si.host?.hostAddress?.let { found.complete("http://$it:${si.port}") }
                    }
                })
            }
        }
        nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        try {
            return withTimeoutOrNull(timeoutMs) { found.await() }
        } finally {
            try {
                nsd.stopServiceDiscovery(listener)
            } catch (e: IllegalArgumentException) {
                Log.d(TAG, "mDNS discovery already stopped")
            }
            lock.release()
        }
    }
}
