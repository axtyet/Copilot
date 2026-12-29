package dev.linker.android

import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.res.Resources
import android.os.SystemClock
import android.telephony.TelephonyManager
import android.util.Log
import dev.linker.linkerkit.Linkerkit
import java.io.File
import dev.linker.linkerkit.Manager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async

/**
 * Linker's app process. The daemon (mobile/linkerkit Manager) starts on
 * first use, off the main thread: opening the profile and starting its
 * background work can take a while, and the screen must not wait for it.
 * The VPN process (:vpn), which runs the same Application class, never
 * starts one.
 */
class LinkerApplication : Application() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    val manager: Deferred<Manager> by lazy {
        scope.async {
            val t = SystemClock.elapsedRealtime()
            // A new profile starts with this country's rules: the SIM's, else
            // the one set on the phone, else the app language's.
            val sim = getSystemService(TelephonyManager::class.java)?.simCountryIso.orEmpty()
            val country = sim.ifEmpty { Resources.getSystem().configuration.locales[0].country }
            Linkerkit.setSystemRegion(country, resources.configuration.locales.toLanguageTags())
            setUpdateSource()
            Linkerkit.newManager(filesDir.absolutePath, LinkerHost(this@LinkerApplication)).also { m ->
                Log.i(TAG, "daemon ready in ${SystemClock.elapsedRealtime() - t} ms")
                // Linker reads the network again when it changes (it no longer
                // polls the interfaces, which Android does not let apps list).
                NetworkInfo.watch(this@LinkerApplication) { m.networkChanged() }
            }
        }
    }

    /**
     * The GitHub APKs look for newer Android releases there; a store's build
     * never does. A debug build does only with the file update-feed: the
     * version to be and the address to ask (scripts/android-e2e).
     */
    private fun setUpdateSource() {
        if (BuildConfig.PLAY) return
        if (!BuildConfig.DEBUG) return Linkerkit.setAppVersion(BuildConfig.VERSION_NAME, "")
        val feed = runCatching { File(filesDir, "update-feed").readText().trim().split(' ') }.getOrNull()
        if (feed?.size == 2) Linkerkit.setAppVersion(feed[0], feed[1])
    }

    override fun onCreate() {
        super.onCreate()
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL_VPN, getString(R.string.channel_vpn), NotificationManager.IMPORTANCE_LOW),
        )
        // The VPN went off without the person seeing it (startup, Always-on,
        // lockdown): worth a sound.
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL_ALERTS, getString(R.string.channel_alerts), NotificationManager.IMPORTANCE_DEFAULT),
        )
        runCatching { SubscriptionJob.schedule(this) }.onFailure { Log.w(TAG, "background updates: ${it.message}") }
    }

    companion object {
        const val CHANNEL_VPN = "vpn"
        const val CHANNEL_ALERTS = "alerts"
        private const val TAG = "Linker"
    }
}
