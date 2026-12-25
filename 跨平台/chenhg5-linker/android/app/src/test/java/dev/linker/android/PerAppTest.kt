package dev.linker.android

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test

class PerAppTest {
    @Test
    fun readsTheAndroidSettings() {
        assertEquals(PerApp.Off, PerApp.fromSettings(JSONObject("""{"listen": "127.0.0.1:7890"}""")))
        assertEquals(
            PerApp("exclude", listOf("com.android.chrome")),
            PerApp.fromSettings(JSONObject("""{"android": {"per_app": "exclude", "apps": ["com.android.chrome"]}}""")),
        )
        assertEquals(PerApp("off", emptyList()), PerApp.fromSettings(JSONObject("""{"android": {}}""")))
    }
}
