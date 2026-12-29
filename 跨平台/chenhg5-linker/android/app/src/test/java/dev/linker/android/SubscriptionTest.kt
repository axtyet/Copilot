package dev.linker.android

import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SubscriptionTest {
    @Test
    fun aSingleAddressIsASubscription() {
        assertTrue(looksLikeSubscription("  https://example.com/sub?token=x \n"))
        assertTrue(looksLikeSubscription("http://10.0.2.2:18080/sub"))
        assertFalse(looksLikeSubscription("ss://abc@1.2.3.4:8388#a"))
        assertFalse(looksLikeSubscription("https://a.example/sub\nhttps://b.example/sub"))
    }

    @Test
    fun parsesSubscriptions() {
        val s = parseSubscriptions(
            JSONArray("""[{"name": "airport", "url": "https://example.com/…", "nodes": 12, "updated_at": "2026-12-02T05:00:00Z"},
                          {"name": "broken", "url": "https://x/…", "nodes": 0, "last_error": "HTTP 403", "failures": 2}]"""),
        )
        assertEquals(12, s[0].nodes)
        assertNull(s[0].lastError)
        assertEquals("HTTP 403", s[1].lastError)
        assertNull(s[1].updatedAt)
        assertEquals(2, s[1].failures)
    }

    @Test
    fun parsesThePlan() {
        val gb = 1024L * 1024 * 1024
        val s = parseSubscriptions(
            JSONArray(
                """[{"name": "a", "nodes": 1, "usage": {"used": ${95 * gb}, "total": ${100 * gb}, "remaining": ${5 * gb}, "expire": "2026-12-31T00:00:00Z", "days_left": 3, "alert": "expiring"}},
                    {"name": "over", "nodes": 1, "usage": {"used": ${2 * gb}, "total": $gb, "remaining": 0, "alert": "exhausted"}},
                    {"name": "date only", "nodes": 1, "usage": {"used": 0, "total": 0, "remaining": 0, "expire": "2026-01-01T00:00:00Z", "days_left": 0, "alert": "expired"}},
                    {"name": "nothing given", "nodes": 1, "usage": {"used": 5, "total": 0, "remaining": 0}},
                    {"name": "none", "nodes": 1}]""",
            ),
        ).map { it.plan }
        assertEquals(Plan(95 * gb, 100 * gb, 5 * gb, "2026-12-31", 3, "expiring"), s[0])
        assertEquals(0.95f, s[0]!!.share, 0.001f)
        assertFalse(s[0]!!.ended)
        assertEquals(1f, s[1]!!.share, 0f)
        assertNull(s[1]!!.daysLeft)
        assertTrue(s[1]!!.ended)
        assertEquals(0, s[2]!!.daysLeft)
        assertEquals(0f, s[2]!!.share, 0f)
        assertNull(s[3])
        assertNull(s[4])
    }

    @Test
    fun aPlanIsInTheUnitsItIsSoldIn() {
        val was = java.util.Locale.getDefault()
        java.util.Locale.setDefault(java.util.Locale.US)
        try {
            assertEquals("100 GB", planBytes(100L * 1024 * 1024 * 1024))
            assertEquals("1.5 TB", planBytes(3L * 512 * 1024 * 1024 * 1024))
            assertEquals("0 B", planBytes(0))
        } finally {
            java.util.Locale.setDefault(was)
        }
    }

    @Test
    fun aSubscriptionIsNamedAfterItsHost() {
        assertEquals("example.com", subscriptionName(" https://www.example.com/sub?token=x "))
        assertEquals("10.0.2.2", subscriptionName("http://10.0.2.2:18080/sub"))
        assertNull(subscriptionName("https:///sub"))
        assertNull(subscriptionName("https://exa mple/sub"))
    }

    @Test
    fun parsesHowEachUpdateWent() {
        val r = parseUpdates(JSONArray("""[{"name":"a","nodes":12},{"name":"b","nodes":0,"error":"HTTP 403","error_code":"sub.http","error_args":{"status":"403"}}]"""))
        assertEquals(SubscriptionUpdate("a", 12, null), r[0])
        assertEquals(SubscriptionUpdate("b", 0, "HTTP 403", "sub.http", mapOf("status" to "403")), r[1])
        assertEquals(emptyList<SubscriptionUpdate>(), parseUpdates(null))
    }
}
