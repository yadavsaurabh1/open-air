package app.openair.openair

import android.app.PendingIntent
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

abstract class FeatureTile(private val what: String) : TileService() {
    override fun onStartListening() = show()

    override fun onClick() {
        if (isLocked) unlockAndRun { flip() } else flip()
    }

    private fun flip() {
        val on = !Bridge.isOn(what)
        if (on && VpnService.prepare(this) != null) return openApp()
        if (on) {
            try {
                OpenAirVpn.hold(this)
            } catch (_: IllegalStateException) {
                return openApp() // Android won't let a background start happen; the app can
            }
        }
        Bridge.set(this, what, on)
        show()
    }

    private fun openApp() {
        val intent = Intent(this, MainActivity::class.java)
            .putExtra(MainActivity.TURN_ON, what)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        if (Build.VERSION.SDK_INT >= 34) {
            val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            startActivityAndCollapse(PendingIntent.getActivity(this, what.hashCode(), intent, flags))
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }

    private fun show() {
        val tile = qsTile ?: return
        tile.state = if (Bridge.isOn(what)) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        if (Build.VERSION.SDK_INT >= 29) tile.subtitle = Bridge.label(what)
        tile.updateTile()
    }
}

class WarpTile : FeatureTile("warp")

class UnblockTile : FeatureTile("unblock")
