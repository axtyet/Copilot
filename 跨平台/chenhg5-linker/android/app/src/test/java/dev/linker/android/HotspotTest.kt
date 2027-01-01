package dev.linker.android

import dev.linker.android.Hotspot.Iface
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress

class HotspotTest {
    private fun net(s: String): Hotspot.Net4 {
        val (a, n) = s.split("/")
        return Hotspot.net4(InetAddress.getByName(a), n.toInt())!!
    }

    private val own = listOf(net("172.19.0.1/30"))

    @Test
    fun onlyWhatThePhoneShares() {
        val ifaces = listOf(
            Iface("lo", listOf(net("127.0.0.1/8"))),
            Iface("rmnet_data7", listOf(net("10.20.30.40/29"))),
            Iface("wlan0", listOf(net("192.168.1.5/24"))),
            Iface("tun0", own),
            Iface("swlan0", listOf(net("10.88.138.184/24"))),
            Iface("odd0", listOf(net("192.168.77.1/24"))),
        )
        val online = setOf("rmnet_data7", "wlan0", "tun0")
        // Named by Android, or by its usual name when Android does not say.
        assertEquals(listOf("10.88.138.0/24", "192.168.77.0/24"), Hotspot.networks(ifaces, setOf("swlan0", "odd0"), online, own).map { "$it" })
        assertEquals(listOf("10.88.138.0/24"), Hotspot.networks(ifaces, emptySet(), online, own).map { "$it" })
        // Mobile data that is not among the phone's networks (IMS) stays in.
        assertEquals(emptyList<String>(), Hotspot.networks(ifaces.take(2), emptySet(), emptySet(), own).map { "$it" })
    }

    @Test
    fun neverTheVpnsOwnNetworkNorThePublicInternet() {
        val ifaces = listOf(Iface("swlan0", listOf(net("172.19.0.1/16"), net("8.8.8.8/24"), net("10.0.0.1/0"))))
        assertEquals(emptyList<String>(), Hotspot.networks(ifaces, setOf("swlan0"), emptySet(), own).map { "$it" })
    }

    @Test
    fun routesCoverAllButTheHotspot() {
        assertEquals(listOf("0.0.0.0/0"), Hotspot.routesAround(emptyList()).map { "$it" })
        assertEquals(listOf("0.0.0.0/1", "192.0.0.0/2"), Hotspot.routesAround(listOf(net("128.0.0.0/2"))).map { "$it" })

        val out = listOf(net("10.88.138.0/24"), net("192.168.77.0/24"))
        val routes = Hotspot.routesAround(out)
        // No address in twice or left out by mistake.
        assertEquals((1L shl 32) - 512, routes.sumOf { 1L shl (32 - it.bits) })
        assertTrue(routes.indices.none { i -> routes.indices.any { j -> i != j && routes[i].overlaps(routes[j]) } })
        assertFalse(routes.any { r -> out.any { it.overlaps(r) } })
        for (a in listOf("10.88.137.255/32", "10.88.139.0/32", "0.0.0.0/32", "255.255.255.255/32", "172.19.0.2/32", "192.168.1.1/32")) {
            assertEquals(a, 1, routes.count { it.contains(net(a)) })
        }
    }
}
