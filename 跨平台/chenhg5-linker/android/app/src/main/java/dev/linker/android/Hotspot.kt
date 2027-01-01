package dev.linker.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.util.Log
import androidx.core.content.ContextCompat
import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface

/**
 * The networks of devices this phone shares its connection with (Wi-Fi
 * hotspot, USB, Bluetooth). They stay out of the VPN's routes (#622):
 * Android forwards those devices' traffic around the VPN, but what the
 * phone's kernel itself answers them, such as "this packet is too big for
 * mobile data", followed the VPN's routes into Linker and never arrived.
 * Their connections then waited a second to find the size out by
 * themselves.
 *
 * IPv4 only: Android tells hotspot devices the size to use for IPv6.
 */
object Hotspot {
    /** An IPv4 network: address and mask bits, host bits zero. */
    data class Net4(val address: Int, val bits: Int) {
        fun contains(o: Net4): Boolean = bits <= o.bits && masked(o.address, bits) == address
        fun overlaps(o: Net4): Boolean = contains(o) || o.contains(this)
        val inet: InetAddress
            get() = InetAddress.getByAddress(ByteArray(4) { (address ushr (24 - 8 * it)).toByte() })

        override fun toString(): String = "${inet.hostAddress}/$bits"
    }

    private fun masked(address: Int, bits: Int): Int = if (bits == 0) 0 else address and (-1 shl (32 - bits))

    fun net4(a: InetAddress, bits: Int): Net4? {
        if (a !is Inet4Address || bits !in 0..32) return null
        val n = a.address.fold(0) { acc, b -> (acc shl 8) or (b.toInt() and 0xff) }
        return Net4(masked(n, bits), bits)
    }

    /** An interface of the phone: its name and IPv4 networks. */
    data class Iface(val name: String, val nets: List<Net4>)

    // How phones name the interfaces they share on, for a phone that does
    // not say which they are: wlan1, swlan0 (Samsung), ap0, softap0, rndis0,
    // usb0, ncm0, bt-pan, p2p-wlan0-0.
    private val shared = Regex("^(s?wlan|ap|softap|rndis|usb|ncm|bt-pan|bnep|p2p)")

    /**
     * The networks shared on: tethered are the interfaces Android names,
     * online those of networks the phone itself is on (never shared on).
     * own is the VPN's address: a network around it stays in the VPN, which
     * would lose its DNS server otherwise.
     */
    fun networks(ifaces: List<Iface>, tethered: Set<String>, online: Set<String>, own: List<Net4>): List<Net4> =
        ifaces.filter { it.name in tethered || (it.name !in online && shared.containsMatchIn(it.name)) }
            .flatMap { it.nets }
            .filter { n -> n.bits in 8..32 && n.inet.isSiteLocalAddress && own.none { it.overlaps(n) } }
            .distinct()

    /** Every IPv4 address but those in out, as routes. */
    fun routesAround(out: List<Net4>): List<Net4> {
        fun split(n: Net4): List<Net4> = when {
            out.any { it.contains(n) } -> emptyList()
            out.none { n.contains(it) } -> listOf(n)
            else -> split(Net4(n.address, n.bits + 1)) + split(Net4(n.address or (1 shl (31 - n.bits)), n.bits + 1))
        }
        return split(Net4(0, 0))
    }

    /** The networks shared on now. */
    fun current(context: Context, own: List<Net4>): List<Net4> = try {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        @Suppress("DEPRECATION")
        val online = cm.allNetworks.mapNotNull { cm.getLinkProperties(it)?.interfaceName }.toSet()
        val ifaces = NetworkInterface.getNetworkInterfaces()?.toList().orEmpty().filter { it.isUp }.map { i ->
            Iface(i.name, i.interfaceAddresses.mapNotNull { a -> a.address?.let { net4(it, a.networkPrefixLength.toInt()) } })
        }
        networks(ifaces, tethered(ContextCompat.registerReceiver(context, null, IntentFilter(CHANGED), ContextCompat.RECEIVER_NOT_EXPORTED)), online, own)
    } catch (e: Exception) {
        Log.w("LinkerVpn", "hotspot: ${e.message}")
        emptyList()
    }

    /** Calls changed when sharing starts or stops, until unregistered. */
    fun watch(context: Context, changed: () -> Unit): BroadcastReceiver {
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) = changed()
        }
        ContextCompat.registerReceiver(context, r, IntentFilter(CHANGED), ContextCompat.RECEIVER_NOT_EXPORTED)
        return r
    }

    private fun tethered(i: Intent?): Set<String> = i?.getStringArrayListExtra("tetherArray").orEmpty().toSet()

    // TetheringManager.ACTION_TETHER_STATE_CHANGED and EXTRA_ACTIVE_TETHER:
    // sent to every app, but not in the SDK.
    private const val CHANGED = "android.net.conn.TETHER_STATE_CHANGED"
}
