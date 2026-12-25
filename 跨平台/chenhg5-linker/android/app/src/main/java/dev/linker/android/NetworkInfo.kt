package dev.linker.android

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import org.json.JSONArray
import org.json.JSONObject
import java.net.Inet4Address

/**
 * The phone's physical network (not Linker's VPN) for the daemon: network
 * policies and SUBNET rules (Host.networkJSON, internal/netinfo.Snapshot),
 * and a callback when it changes (Manager.networkChanged).
 */
object NetworkInfo {
    private fun request(): NetworkRequest = NetworkRequest.Builder()
        .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
        .build()

    /** The best non-VPN network with internet, or null. */
    private fun physical(cm: ConnectivityManager): Network? {
        cm.activeNetwork?.let { n ->
            val caps = cm.getNetworkCapabilities(n)
            if (caps != null && !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return n
        }
        // With the VPN up, the active network is the VPN: use what it runs on.
        @Suppress("DEPRECATION")
        return cm.allNetworks.firstOrNull { n ->
            val caps = cm.getNetworkCapabilities(n) ?: return@firstOrNull false
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        }
    }

    /** internal/netinfo.Snapshot as JSON; "" when there is no network. */
    fun snapshotJSON(context: Context): String {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        val n = physical(cm) ?: return ""
        val caps = cm.getNetworkCapabilities(n)
        val lp = cm.getLinkProperties(n) ?: return ""
        val o = JSONObject()
        lp.interfaceName?.let { o.put("interface", it) }
        o.put(
            "type",
            when {
                caps == null -> "other"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                else -> "other"
            },
        )
        val addrs = JSONArray()
        for (la in lp.linkAddresses) {
            val a = la.address
            if (a.isLinkLocalAddress || a.isLoopbackAddress) continue
            addrs.put("${a.hostAddress?.substringBefore('%')}/${la.prefixLength}")
        }
        if (addrs.length() > 0) o.put("addrs", addrs)
        // The IPv4 default route's gateway.
        lp.routes.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }?.gateway?.hostAddress
            ?.let { o.put("gateway", it) }
        // Wi-Fi names need location permission on Android: v0.2, opt-in.
        return o.toString()
    }

    /** Calls changed whenever the physical network changes, until unregistered. */
    fun watch(context: Context, changed: () -> Unit): ConnectivityManager.NetworkCallback {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = changed()
            override fun onLost(network: Network) = changed()
            override fun onLinkPropertiesChanged(network: Network, lp: android.net.LinkProperties) = changed()
        }
        if (Build.VERSION.SDK_INT >= 31) {
            cm.registerBestMatchingNetworkCallback(request(), cb, Handler(Looper.getMainLooper()))
        } else {
            cm.requestNetwork(request(), cb)
        }
        return cb
    }
}
