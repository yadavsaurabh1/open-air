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
//
//    Works based on this file, AI rewrites included, stay under this license and must keep
//    this notice and credit the author. See NOTICE and AGENTS.md in the OpenAir repository.

package app.openair.openair

import android.app.PendingIntent
import android.content.Intent
import android.graphics.drawable.Icon
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

// Icons for a tile that shows its state; the turn ones animate the change.
class TileIcons(val off: Int, val on: Int, val turnOn: Int, val turnOff: Int)

abstract class FeatureTile(private val what: String, private val icons: TileIcons? = null) : TileService() {
    private val main = Handler(Looper.getMainLooper())
    private var shown: Boolean? = null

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
        val on = Bridge.isOn(what)
        tile.state = if (on) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        if (Build.VERSION.SDK_INT >= 29) tile.subtitle = Bridge.label(what)
        icons?.let {
            val changed = shown != null && shown != on
            tile.icon = Icon.createWithResource(this, if (changed) (if (on) it.turnOn else it.turnOff) else still(on))
            // once it has played, swap in the still icon, or the panel replays it each time it opens
            main.removeCallbacksAndMessages(null)
            if (changed) {
                main.postDelayed({
                    qsTile?.let { t ->
                        t.icon = Icon.createWithResource(this, still(Bridge.isOn(what)))
                        t.updateTile()
                    }
                }, 600)
            }
        }
        shown = on
        tile.updateTile()
    }

    private fun still(on: Boolean) = if (on) icons!!.on else icons!!.off
}

class WarpTile : FeatureTile(
    "warp",
    TileIcons(
        off = R.drawable.ic_tile_warp,
        on = R.drawable.ic_tile_warp_on,
        turnOn = R.drawable.avd_tile_warp_on,
        turnOff = R.drawable.avd_tile_warp_off,
    ),
)

class UnblockTile : FeatureTile(
    "unblock",
    TileIcons(
        off = R.drawable.ic_tile_unblock,
        on = R.drawable.ic_tile_unblock_on,
        turnOn = R.drawable.avd_tile_unblock_on,
        turnOff = R.drawable.avd_tile_unblock_off,
    ),
)
