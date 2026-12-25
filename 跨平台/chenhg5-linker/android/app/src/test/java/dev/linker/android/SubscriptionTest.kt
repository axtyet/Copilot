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
}
