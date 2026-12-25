package dev.linker.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.util.Log
import androidx.core.content.ContextCompat

/**
 * "Connect at startup": after the phone starts (once it is unlocked: the
 * config lives in credential-encrypted storage) or Linker is updated,
 * connect again if Linker was connected. Always-on VPN does the same from
 * the system's side and is the recommended way; with it on, the VPN is
 * already running here and this changes nothing.
 *
 * The VPN starts from the saved config, without the daemon or the UI. It
 * cannot ask for VPN permission, so it does nothing without it.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED && intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        val why = when {
            !VpnState.startOnBoot(context) -> "off"
            !VpnState.wanted(context) -> "was not connected"
            !VpnState.hasConfig(context) -> "no config"
            VpnService.prepare(context) != null -> "no VPN permission"
            else -> null
        }
        if (why != null) {
            Log.i(TAG, "${intent.action}: not connecting ($why)")
            return
        }
        Log.i(TAG, "${intent.action}: connecting")
        ContextCompat.startForegroundService(
            context,
            Intent(context, LinkerVpnService::class.java)
                .setAction(LinkerVpnService.ACTION_START)
                .putExtra(LinkerVpnService.EXTRA_BACKGROUND, true),
        )
    }

    companion object {
        private const val TAG = "LinkerBoot"
    }
}
