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

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import hev.htproxy.TProxyService
import java.io.File

// Sends every app's traffic into hev-socks5-tunnel, which hands it to the engine's SOCKS port.
// DNS to the VPN's own address goes through it too, and the engine's Xray answers it with real
// addresses, so the network's resolver is never asked. Local networks stay out: a camera or a
// printer on the Wi-Fi has to be reached directly.
class OpenAirVpn : VpnService() {
    private var tun: ParcelFileDescriptor? = null
    private val main = Handler(Looper.getMainLooper())
    private val giveUp = Runnable { if (tun == null) shutdown() }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == STOP) {
            shutdown()
            return START_NOT_STICKY
        }
        // A tile was tapped: stay in the foreground so Android doesn't freeze the app while the
        // engine starts. The engine's real start replaces this; if it never comes, give up.
        val port = intent?.getIntExtra("port", 0) ?: 0
        // No port: Android started the service itself (always-on VPN after a reboot, or a restart
        // after it killed the app). Start the engine, which brings up whatever was left on.
        if (intent?.action == HOLD || port == 0) {
            if (tun == null) {
                foreground(starting = true)
                main.removeCallbacks(giveUp)
                main.postDelayed(giveUp, if (port == 0 && intent?.action != HOLD) 90_000 else 30_000)
                if (intent?.action != HOLD) Bridge.engine(this)
            }
            return START_NOT_STICKY
        }
        main.removeCallbacks(giveUp)
        foreground()
        shutdown(keepService = true)

        val iface = Builder()
            .setSession("OpenAir")
            .setMtu(MTU)
            .addAddress("198.18.0.1", 32)
            .apply { ROUTES.forEach { addRoute(it.substringBefore('/'), it.substringAfter('/').toInt()) } }
            .addAddress("fc00::1", 128)
            .addRoute("::", 0)
            .addDnsServer(DNS)
            .addDisallowedApplication(packageName)
            .apply {
                intent?.getStringArrayListExtra("exclude")?.forEach {
                    try {
                        addDisallowedApplication(it)
                    } catch (_: PackageManager.NameNotFoundException) {
                        // uninstalled since it was picked
                    }
                }
                if (Build.VERSION.SDK_INT >= 29) setMetered(false)
            }
            .establish() ?: return START_NOT_STICKY
        tun = iface

        val config = File(cacheDir, "tunnel.yml")
        config.writeText(
            """
            tunnel:
              mtu: $MTU
              ipv4: 198.18.0.1
              ipv6: 'fc00::1'
            socks5:
              port: $port
              address: 127.0.0.1
              udp: 'udp'
            misc:
              task-stack-size: 81920
            """.trimIndent(),
        )
        if (!TProxyService.TProxyStartService(config.path, iface.fd)) {
            shutdown()
            return START_NOT_STICKY
        }
        return START_STICKY
    }

    // another VPN app took over, or the user disconnected OpenAir in Settings
    override fun onRevoke() {
        shutdown()
        Bridge.revoked()
    }

    override fun onDestroy() {
        shutdown(keepService = true)
        super.onDestroy()
    }

    private fun shutdown(keepService: Boolean = false) {
        tun?.let {
            TProxyService.TProxyStopService()
            it.close()
        }
        tun = null
        if (!keepService) {
            inForeground = false
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    private fun foreground(starting: Boolean = false) {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "Connection", NotificationManager.IMPORTANCE_LOW),
        )
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE,
        )
        val note = Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_openair)
            .setContentTitle(if (starting) "OpenAir is starting" else "OpenAir is on")
            .setContentText(if (starting) "Connecting…" else "Traffic goes through OpenAir")
            .setContentIntent(open)
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(1, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED)
        } else {
            startForeground(1, note)
        }
        inForeground = true
    }

    companion object {
        private const val STOP = "app.openair.STOP"
        private const val HOLD = "app.openair.HOLD"
        private const val CHANNEL = "connection"
        private const val DNS = "198.18.0.2"
        private const val MTU = 8500

        // everything but 10/8, 172.16/12, 192.168/16, 169.254/16 and multicast and up
        private val ROUTES = listOf(
            "0.0.0.0/5", "8.0.0.0/7", "11.0.0.0/8", "12.0.0.0/6", "16.0.0.0/4", "32.0.0.0/3", "64.0.0.0/2",
            "128.0.0.0/3", "160.0.0.0/5", "168.0.0.0/8", "169.0.0.0/9", "169.128.0.0/10", "169.192.0.0/11",
            "169.224.0.0/12", "169.240.0.0/13", "169.248.0.0/14", "169.252.0.0/15", "169.255.0.0/16",
            "170.0.0.0/7", "172.0.0.0/12", "172.32.0.0/11", "172.64.0.0/10", "172.128.0.0/9", "173.0.0.0/8",
            "174.0.0.0/7", "176.0.0.0/4", "192.0.0.0/9", "192.128.0.0/11", "192.160.0.0/13", "192.169.0.0/16",
            "192.170.0.0/15", "192.172.0.0/14", "192.176.0.0/12", "192.192.0.0/10", "193.0.0.0/8",
            "194.0.0.0/7", "196.0.0.0/6", "200.0.0.0/5", "208.0.0.0/4",
        )

        @Volatile
        private var inForeground = false

        fun start(context: Context, port: Int, exclude: List<String>) {
            val intent = Intent(context, OpenAirVpn::class.java)
                .putExtra("port", port)
                .putStringArrayListExtra("exclude", ArrayList(exclude))
            // already in the foreground (a tile's hold, or an earlier start): a plain start is allowed
            if (inForeground) context.startService(intent) else context.startForegroundService(intent)
        }

        fun hold(context: Context) {
            context.startForegroundService(Intent(context, OpenAirVpn::class.java).setAction(HOLD))
        }

        fun stop(context: Context) {
            try {
                context.startService(Intent(context, OpenAirVpn::class.java).setAction(STOP))
            } catch (_: IllegalStateException) {
                // Not running, and Android refuses to start a service from the background just to stop it.
            }
        }
    }
}
