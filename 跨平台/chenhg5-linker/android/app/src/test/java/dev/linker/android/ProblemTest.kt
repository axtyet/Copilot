package dev.linker.android

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test

class ProblemTest {
    @Test
    fun aReasonCodeNamesItsText() {
        assertEquals("reason_core_not_running", reasonRes("core.not_running"))
        assertEquals("reason_sub_network", reasonRes("sub.network"))
    }

    @Test
    fun aRefusedSubscriptionSaysWhichStatus() {
        assertEquals("reason_sub_http_404", reasonRes("sub.http", mapOf("status" to "404")))
        assertEquals("reason_sub_http_denied", reasonRes("sub.http", mapOf("status" to "401")))
        assertEquals("reason_sub_http_denied", reasonRes("sub.http", mapOf("status" to "403")))
        assertEquals("reason_sub_http", reasonRes("sub.http", mapOf("status" to "500")))
        // Another code's status is only a value.
        assertEquals("reason_assistant_provider", reasonRes("assistant.provider", mapOf("status" to "404")))
    }

    @Test
    fun aFailedStartKeepsItsReason() {
        val s = Status.parse(JSONObject("""{"running":false,"last_error":"busy","last_error_code":"core.port_busy","last_error_args":{"addr":"127.0.0.1:7890"}}"""))
        assertEquals("core.port_busy", s.lastErrorCode)
        assertEquals(mapOf("addr" to "127.0.0.1:7890"), s.lastErrorArgs)
        val none = Status.parse(JSONObject("""{"running":true}"""))
        assertEquals("", none.lastErrorCode)
        assertEquals(emptyMap<String, String>(), none.lastErrorArgs)
    }

    @Test
    fun aFailedUpdateKeepsItsReason() {
        val s = parseSubscriptions(JSONArray("""[{"name":"a","nodes":2,"last_error":"HTTP 403","last_error_code":"sub.http","last_error_args":{"status":"403"},"failures":2}]""")).single()
        assertEquals("sub.http", s.lastErrorCode)
        assertEquals(mapOf("status" to "403"), s.lastErrorArgs)
    }

    @Test
    fun aFailedCallKeepsItsReason() {
        val e = apiError(503, """{"code":"unavailable","message":"core is not running","suggestion":"run it","reason_code":"core.not_running"}""")
        assertEquals("core is not running", e.message)
        assertEquals("core.not_running", e.reasonCode)
        assertEquals("run it", e.suggestion)
        // Not Linker's JSON: at least the status.
        assertEquals("HTTP 502", apiError(502, "<html>").message)
    }
}
