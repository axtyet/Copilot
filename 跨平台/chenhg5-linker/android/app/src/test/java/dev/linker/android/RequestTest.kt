package dev.linker.android

import dev.linker.android.ui.bytes
import dev.linker.android.ui.reasonText
import dev.linker.android.ui.shortDuration
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.Duration

class RequestTest {
    private val json = """{"requests": [
      {"id": "1", "network": "tcp", "host": "example.com", "dest_port": "443", "process": "org.telegram.messenger",
       "app": "Telegram", "rule": "DOMAIN-SUFFIX,example.com", "chain": ["Proxy", "Auto", "jp-1"], "via": "proxy",
       "upload": 1200, "download": 3400000, "start": "2026-12-02T05:00:00Z", "active": true},
      {"id": "2", "network": "tcp", "host": "", "dest_ip": "203.0.113.5", "dest_port": "18080", "rule": "MATCH",
       "chain": ["DIRECT"], "via": "direct", "upload": 0, "download": 0, "start": "2026-12-02T05:00:00Z",
       "end": "2026-12-02T05:00:06Z", "error": "jp-1: timeout", "error_code": "conn.timeout"}
    ], "total": 2}"""

    @Test
    fun parsesRequests() {
        val rs = parseRequests(JSONObject(json))
        assertEquals(2, rs.size)
        val a = rs[0]
        assertEquals("example.com:443", a.target)
        assertEquals("jp-1", a.line)
        assertEquals("org.telegram.messenger", a.pkg)
        val b = rs[1]
        assertEquals("203.0.113.5:18080", b.target) // no host: the address
        assertNull(b.line) // direct
        assertNull(b.pkg)
        assertEquals("conn.timeout", b.errorCode)
    }

    @Test
    fun sumsByApp() {
        val apps = parseRequestApps(JSONObject("""{"apps": [
          {"app": "org.telegram.messenger", "process": "org.telegram.messenger", "active": 2, "requests": 5,
           "up_bps": 100, "down_bps": 2000, "upload": 1000, "download": 3000},
          {"active": 0, "requests": 1, "up_bps": 0, "down_bps": 0, "upload": 0, "download": 7}
        ]}"""))
        assertEquals("org.telegram.messenger", apps[0].pkg)
        assertEquals(4000L, apps[0].bytes)
        assertEquals(2, apps[0].active)
        assertEquals("", apps[1].key) // unknown apps are one row
        assertNull(apps[1].pkg)
        // Opening a row finds its requests by the same key.
        val rs = parseRequests(JSONObject(json))
        assertEquals("Telegram", rs[0].appKey)
        assertEquals("", rs[1].appKey)
    }

    @Test
    fun reasonsAndFormats() {
        assertEquals(R.string.conn_timeout, reasonText("conn.timeout"))
        assertEquals(R.string.conn_failed, reasonText("conn.something-new"))
        assertNull(reasonText(null))
        assertEquals("12s", shortDuration(Duration.ofSeconds(12)))
        assertEquals("3m 5s", shortDuration(Duration.ofSeconds(185)))
        assertEquals("2h 4m", shortDuration(Duration.ofMinutes(124)))
        assertEquals("3.4 MB", bytes(3_400_000))
    }
}
