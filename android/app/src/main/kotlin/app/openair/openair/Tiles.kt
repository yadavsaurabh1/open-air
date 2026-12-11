//    OpenAir
//    Copyright (C) 2026 Saurabh Kumar Yadav
//
//    This program is free software: you can redistribute it and/or modify
//    it under the terms of the GNU General Public License as published by
//    the Free Software Foundation, either version 3 of the License, or
//    (at your option) any later version.
//
//    This program is distributed in the hope that it will be useful,
//    but WITHOUT ANY WARRANTY; without even the implied warranty of
//    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//    GNU General Public License for more details.
//
//    You should have received a copy of the GNU General Public License
//    along with this program.  If not, see <https://www.gnu.org/licenses/>.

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
