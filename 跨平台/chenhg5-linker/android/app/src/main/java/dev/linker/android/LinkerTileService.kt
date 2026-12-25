package dev.linker.android

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * The Quick Settings tile: shows whether Linker is connected and through
 * which line, and connects or disconnects with a tap, the same way the
 * Connect switch does (through the daemon, in the app's process). Without
 * VPN permission it opens the app, which asks for it.
 */
class LinkerTileService : TileService() {
    private var scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    private suspend fun api() = LinkerApi((application as LinkerApplication).manager.await())

    override fun onStartListening() {
        super.onStartListening()
        scope.launch { show() }
    }

    override fun onClick() {
        super.onClick()
        Log.i(TAG, "tile: click")
        if (VpnService.prepare(this) != null) {
            openApp()
            return
        }
        scope.launch {
            val tile = qsTile
            tile?.state = Tile.STATE_UNAVAILABLE // busy until the answer
            tile?.updateTile()
            runCatching {
                val api = api()
                if (api.status().running) api.stop() else api.start()
            }.onFailure { Log.w(TAG, "tile: ${it.message}") }
            show()
        }
    }

    /** Shows the state the daemon reports. */
    private suspend fun show() {
        val tile = qsTile ?: return
        val status = runCatching { api().status() }.getOrNull()
        val running = status?.running == true
        tile.state = if (running) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = getString(R.string.app_name)
        if (Build.VERSION.SDK_INT >= 29) {
            tile.subtitle = when {
                !running -> getString(R.string.not_connected)
                status?.mode == "direct" -> getString(R.string.mode_direct)
                else -> status?.exitNode?.let { status.label(it) } ?: getString(R.string.connected)
            }
        }
        tile.updateTile()
    }

    private fun openApp() {
        val intent = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE))
        } else {
            openAppBefore34(intent)
        }
    }

    // Android 13 and older have only the Intent form.
    @SuppressLint("StartActivityAndCollapseDeprecated")
    @Suppress("DEPRECATION")
    private fun openAppBefore34(intent: Intent) = startActivityAndCollapse(intent)

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    companion object {
        private const val TAG = "LinkerTile"
    }
}
