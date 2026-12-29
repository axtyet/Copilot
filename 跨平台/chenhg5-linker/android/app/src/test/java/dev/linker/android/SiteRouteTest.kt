package dev.linker.android

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.OffsetDateTime
import java.time.ZonedDateTime

class SiteRouteTest {
    private val sites = JSONObject("""{"sites": [{"domain": "openai.com", "exact": true, "route": "US"},
      {"domain": "openai.com", "route": "JP"}, {"domain": "a.com", "exact": true, "route": "direct"}]}""")
    private val temporary = JSONObject("""{"rules": [{"id": "t0", "subject": "category:ai", "via": "Auto", "expires": "2026-12-29T21:00:00Z"},
      {"id": "t1", "subject": "site:github.com", "via": "DIRECT", "expires": "2026-12-29T20:45:00.123456789+08:00"}]}""")

    @Test
    fun howASiteGoesNow() {
        assertEquals(SiteRoute("JP", null), siteRoute("openai.com", sites, temporary)) // the rule with subdomains first
        assertEquals("direct", siteRoute("a.com", sites, temporary).route)
        val github = siteRoute("github.com", sites, temporary)
        assertEquals("off", github.route)
        assertEquals("t1", github.temporary?.id)
        assertEquals("DIRECT", github.temporary?.via)
        assertEquals(SiteRoute("off", null), siteRoute("b.com", JSONObject(), JSONObject()))
    }

    @Test
    fun howLongAsTheApiTakesIt() {
        val now = ZonedDateTime.parse("2026-12-29T20:00:00+08:00")
        assertNull(RouteDuration.Always.limit(now))
        assertEquals("for" to "1h", RouteDuration.Hour.limit(now))
        assertEquals("for" to "4h", RouteDuration.FourHours.limit(now))
        assertEquals("until" to "2026-12-29T15:59:00Z", RouteDuration.Tonight.limit(now))
        assertTrue(RouteDuration.Tonight in RouteDuration.choices(now))
        assertFalse(RouteDuration.Tonight in RouteDuration.choices(now.withHour(23).withMinute(58)))
        assertFalse(RouteDuration.Tonight in RouteDuration.choices(now.withHour(23).withMinute(59).withSecond(30)))
    }

    @Test
    fun theTimeLeft() {
        val now = OffsetDateTime.parse("2026-12-29T20:00:00Z")
        assertEquals(TimeLeft(0, 0, 45), timeLeft(now.plusMinutes(45), now))
        assertEquals(TimeLeft(0, 3, 59), timeLeft(now.plusMinutes(239), now))
        assertEquals(TimeLeft(4, 5, 0), timeLeft(now.plusHours(101), now))
        assertEquals(TimeLeft(0, 0, 0), timeLeft(now.minusHours(1), now))
    }

    @Test
    fun aRequestsSite() {
        val rs = parseRequests(JSONObject("""{"requests": [
          {"id": "1", "host": "www.example.com", "site": "example.com", "rule": "PROCESS-NAME,org.example,Auto"},
          {"id": "2", "host": "", "dest_ip": "203.0.113.5", "rule": "MATCH"},
          {"id": "3", "host": "a.com", "site": "a.com", "rule": "PROCESS-NAME,org.example,Auto", "layer": "module:Work"}]}"""))
        assertEquals("example.com", rs[0].site)
        assertTrue(rs[0].byApp)
        assertNull(rs[1].site)
        assertFalse(rs[1].byApp)
        assertFalse(rs[2].byApp) // a module's rule, not the person's
    }
}
