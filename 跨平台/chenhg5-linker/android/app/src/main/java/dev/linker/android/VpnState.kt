package dev.linker.android

import android.content.Context
import dev.linker.linkerkit.Linkerkit
import org.json.JSONObject
import java.io.File

/**
 * What the VPN process (:vpn) tells the app process, in small files: both
 * processes can read and write them, which SharedPreferences cannot promise.
 *
 * - `vpn-on` exists while the person wants the VPN on: written when the VPN
 *   starts, removed when they disconnect (or another VPN takes over). The
 *   boot receiver reconnects only then.
 * - `vpn-system.json` is how the system runs the VPN (Always-on, lockdown),
 *   which only the VpnService can ask (Android 10+). Removed when it stops.
 *
 * Neither holds secrets.
 */
object VpnState {
    private const val ON = "vpn-on"
    private const val SYSTEM = "vpn-system.json"

    /** How Android runs Linker's VPN; known only while it runs. */
    data class System(val alwaysOn: Boolean, val lockdown: Boolean)

    fun wanted(context: Context): Boolean = File(context.filesDir, ON).exists()

    fun setWanted(context: Context, on: Boolean) {
        val f = File(context.filesDir, ON)
        if (on) runCatching { f.createNewFile() } else f.delete()
    }

    /** Whether there is a config to start from (the app has connected once). */
    fun hasConfig(context: Context): Boolean = File(context.filesDir, Linkerkit.ConfigFile).exists()

    fun system(context: Context): System? {
        val f = File(context.filesDir, SYSTEM)
        if (!f.exists()) return null
        return runCatching {
            val o = JSONObject(f.readText())
            System(o.optBoolean("always_on"), o.optBoolean("lockdown"))
        }.getOrNull()
    }

    fun setSystem(context: Context, s: System?) {
        val f = File(context.filesDir, SYSTEM)
        if (s == null) {
            f.delete()
            return
        }
        runCatching {
            f.writeText(JSONObject().put("always_on", s.alwaysOn).put("lockdown", s.lockdown).toString())
        }
    }

    // "Connect at startup" is the app's own setting: only the app process
    // (Settings and the boot receiver) reads it.
    private const val PREFS = "linker"
    private const val START_ON_BOOT = "start_on_boot"

    fun startOnBoot(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(START_ON_BOOT, false)

    fun setStartOnBoot(context: Context, on: Boolean) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(START_ON_BOOT, on).apply()
    }
}
