package dev.linker.android

import dev.linker.android.ui.lineRows
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale

// The same cases as the desktop's guesses (web/src/region.ts).
class RegionTest {
    @Test
    fun guessesFromNames() {
        assertEquals("JP", placeOf("vless-jp-03", "en").code)
        assertEquals("HK", placeOf("🇭🇰 香港 01", "zh").code)
        assertEquals("香港 01", placeOf("🇭🇰 香港 01", "zh").label)
        assertEquals("US", placeOf("LA_US_premium", "en").code)
        assertEquals("美國", placeOf("美国 西雅图", "zh-TW").place)
        val other = placeOf("node-42", "en")
        assertEquals("", other.code)
        assertEquals("Elsewhere", other.place)
        assertFalse(other.measured)
    }

    @Test
    fun measuredExitWins() {
        val p = placeOf("vless-jp-03", "zh", "us", "Los Angeles")
        assertEquals("US", p.code)
        assertEquals("美国 · Los Angeles", p.place)
        assertTrue(p.measured)
        assertEquals("🇺🇸", flagOf("us"))
        assertEquals("Brazil", countryName("BR", "en"))
    }

    @Test
    fun appLanguage() {
        assertEquals("en", linkerLang(Locale.US))
        assertEquals("zh", linkerLang(Locale.SIMPLIFIED_CHINESE))
        assertEquals("zh-TW", linkerLang(Locale.TRADITIONAL_CHINESE))
        assertEquals("zh-TW", linkerLang(Locale.forLanguageTag("zh-Hant-HK")))
        assertEquals("ru", linkerLang(Locale.forLanguageTag("ru-RU")))
    }

    @Test
    fun linesLeaveOutAutoDirectAndGroups() {
        val s = Status.parse(
            JSONObject(
                """{"running": true, "mode": "rule", "nodes": 3, "nicknames": {"jp-1": "Tokyo fast"},
                "groups": [
                  {"name": "Proxy", "type": "select", "members": ["Auto", "Streaming", "jp-1", "hk-2", "DIRECT"], "selected": "jp-1"},
                  {"name": "Auto", "type": "url-test", "members": ["jp-1", "hk-2"], "selected": "hk-2"},
                  {"name": "Streaming", "type": "select", "members": ["jp-1"], "selected": "jp-1"}
                ]}""",
            ),
        )
        val rows = lineRows(s, emptyMap(), mapOf("hk-2" to "subscription:airport"), "en", "Added by hand")
        assertEquals(listOf("jp-1", "hk-2"), rows.map { it.name })
        assertEquals("Tokyo fast", rows[0].title)
        assertEquals("manual", rows[0].source)
        assertEquals("sub:airport", rows[1].source)
        assertEquals("airport", rows[1].sourceLabel)
        assertEquals("HK", rows[1].region)
        // A chained line (made on a computer) is a source of its own.
        val chained = lineRows(s, emptyMap(), mapOf("jp-1" to "chain"), "en", "Added by hand", "Chain")
        assertEquals("chain", chained[0].source)
        assertEquals("Chain", chained[0].sourceLabel)
    }

    @Test
    fun russianPlaces() {
        assertEquals("Япония", placeOf("vless-jp-03", "ru").place)
        assertEquals("Другие страны", placeOf("my server", "ru").place)
        assertEquals("США · Seattle", placeOf("vless-jp-03", "ru", "us", "Seattle").place)
        assertEquals("Финляндия", countryName("FI", "ru"))
    }
}
