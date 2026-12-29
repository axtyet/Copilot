package dev.linker.android

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class UpdateTest {
    private fun of(s: String) = Update.parse(JSONObject(s))
    private val page = "https://github.com/chenhg5/linker/releases/tag/android-v1.1.0"

    @Test
    fun aNewerVersionIsOffered() {
        val u = of("""{"current":"v1.0.0","latest":"v1.1.0","newer":true,"url":"$page","checked_at":"2026-12-28T00:00:00Z","reminders":true}""")
        assertEquals("v1.1.0", u.offer)
        assertTrue(u.checked && u.reminders && !u.failed && !u.off)
    }

    @Test
    fun nothingIsOfferedOtherwise() {
        assertNull(of("""{"latest":"v1.0.0","newer":false,"url":"$page"}""").offer)
        assertNull(of("""{"latest":"v1.1.0","newer":true,"url":"$page","disabled":"a development build"}""").offer)
        // Only a page on GitHub is opened.
        assertNull(of("""{"latest":"v1.1.0","newer":true,"url":"intent://x"}""").offer)
        assertNull(of("""{"latest":"v1.1.0","newer":true}""").offer)
    }

    @Test
    fun aFailedCheckKeepsItsReason() {
        val u = of("""{"error":"HTTP 403","error_kind":"rate_limited","checked_at":"0001-01-01T00:00:00Z"}""")
        assertTrue(u.failed)
        assertFalse(u.checked)
        assertEquals("rate_limited", u.errorKind)
    }
}
