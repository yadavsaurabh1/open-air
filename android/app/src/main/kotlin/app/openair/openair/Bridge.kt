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

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.VpnService
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.service.quicksettings.TileService
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.net.Inet4Address

// One Flutter engine per process, shared by the activity and the Quick Settings tiles. The OpenAir
// engine isolate lives inside it, so it has to outlive the activity.
object Bridge {
    private const val ENGINE = "main"
    private val main = Handler(Looper.getMainLooper())
    private var tiles: MethodChannel? = null
    private var wifi: WifiManager.WifiLock? = null
    private var ready = false
    private val waiting = mutableListOf<Pair<String, Boolean>>()
    private var state = mapOf<String, Any?>()

    var activity: MainActivity? = null

    fun engine(context: Context): FlutterEngine {
        FlutterEngineCache.getInstance().get(ENGINE)?.let { return it }
        val app = context.applicationContext
        val engine = FlutterEngine(app)
        val messenger = engine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "openair/android").setMethodCallHandler { call, result -> android(app, call, result) }
        tiles = MethodChannel(messenger, "openair/tiles").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "ready" -> {
                        ready = true
                        waiting.forEach { (what, on) -> send(what, on) }
                        waiting.clear()
                    }
                    "state" -> {
                        @Suppress("UNCHECKED_CAST")
                        state = call.arguments as Map<String, Any?>
                        refreshTiles(app)
                    }
                }
                result.success(null)
            }
        }
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE, engine)
        return engine
    }

    fun isOn(what: String) = state[what] == true

    fun label(what: String) = state["${what}Label"] as? String ?: "Off"

    fun set(context: Context, what: String, on: Boolean) {
        engine(context)
        state = state + mapOf(what to on, "${what}Label" to if (on) "Starting…" else "Off")
        if (ready) send(what, on) else waiting += what to on
    }

    fun revoked() {
        if (ready) tiles?.invokeMethod("revoked", null)
    }

    private fun send(what: String, on: Boolean) {
        tiles?.invokeMethod("set", mapOf("what" to what, "on" to on))
    }

    private fun refreshTiles(context: Context) {
        for (tile in listOf(WarpTile::class.java, UnblockTile::class.java)) {
            TileService.requestListeningState(context, ComponentName(context, tile))
        }
    }

    private fun android(app: Context, call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "paths" -> result.success(mapOf("files" to app.filesDir.path, "lib" to app.applicationInfo.nativeLibraryDir))
            "accent" -> result.success(
                if (Build.VERSION.SDK_INT >= 31) app.getColor(android.R.color.system_accent1_500) else null,
            )
            "vpnStart" -> {
                val port = call.argument<Int>("socksPort") ?: return result.success(false)
                val exclude = call.argument<List<String>>("exclude") ?: emptyList()
                askVpn(app) { ok ->
                    val started = ok && try {
                        OpenAirVpn.start(app, port, exclude)
                        true
                    } catch (_: IllegalStateException) {
                        false // Android refused a start from the background
                    }
                    result.success(started)
                }
            }
            "vpnStop" -> {
                OpenAirVpn.stop(app)
                result.success(null)
            }
            "wifiAwake" -> {
                wifiAwake(app, call.arguments == true)
                result.success(null)
            }
            "network" -> result.success(network(app))
            "saveText" -> {
                val screen = activity ?: return result.success(false)
                screen.saveText(
                    call.argument<String>("name") ?: "openair.txt",
                    call.argument<String>("type") ?: "text/plain",
                    call.argument<String>("text") ?: "",
                ) { error, saved -> if (error == null) result.success(saved) else result.error("save", error, null) }
            }
            "apps" -> Thread {
                val apps = launchableApps(app)
                main.post { result.success(apps) }
            }.start()
            "appIcon" -> Thread {
                val png = appIcon(app, call.arguments as? String ?: "")
                main.post { result.success(png) }
            }.start()
            else -> result.notImplemented()
        }
    }

    // The network under the VPN. Its name would need the location permission, so the router and the
    // network's own domain have to do.
    private fun network(app: Context): Map<String, String>? = try {
        val cm = app.getSystemService(ConnectivityManager::class.java)
        @Suppress("DEPRECATION")
        val real = cm.allNetworks.mapNotNull { n -> cm.getNetworkCapabilities(n)?.let { n to it } }.filter { (_, c) ->
            c.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN) && c.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        }
        fun kind(c: NetworkCapabilities) = when {
            c.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "cable"
            c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            else -> "mobile"
        }
        real.minByOrNull { (_, c) -> listOf("cable", "wifi", "mobile").indexOf(kind(c)) }?.let { (n, c) ->
            val link = cm.getLinkProperties(n)
            val router = link?.routes?.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }?.gateway?.hostAddress
            mapOf("kind" to kind(c), "gateway" to (router ?: ""), "domain" to (link?.domains ?: ""))
        }
    } catch (_: SecurityException) {
        null
    }

    // Android honours the low-latency lock while the screen is on and OpenAir's VPN is running, and
    // drops it by itself otherwise.
    private fun wifiAwake(app: Context, on: Boolean) {
        val lock = wifi ?: app.getSystemService(WifiManager::class.java).createWifiLock(
            if (Build.VERSION.SDK_INT >= 29) WifiManager.WIFI_MODE_FULL_LOW_LATENCY else @Suppress("DEPRECATION") WifiManager.WIFI_MODE_FULL_HIGH_PERF,
            "OpenAir:gaming",
        ).apply { setReferenceCounted(false) }.also { wifi = it }
        if (on) lock.acquire() else if (lock.isHeld) lock.release()
    }

    private fun appIcon(app: Context, id: String): ByteArray? = try {
        val side = 96
        val icon = app.packageManager.getApplicationIcon(id)
        val bitmap = Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888)
        icon.setBounds(0, 0, side, side)
        icon.draw(Canvas(bitmap))
        ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
    } catch (_: Exception) {
        null
    }

    private fun askVpn(app: Context, done: (Boolean) -> Unit) {
        if (VpnService.prepare(app) == null) return done(true)
        activity?.askVpn(done) ?: done(false)
    }

    private fun launchableApps(app: Context): List<Map<String, String>> {
        val pm = app.packageManager
        val launcher = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        return pm.queryIntentActivities(launcher, 0)
            .map { it.activityInfo.applicationInfo }
            .distinctBy { it.packageName }
            .filter { it.packageName != app.packageName }
            .map { mapOf("id" to it.packageName, "name" to pm.getApplicationLabel(it).toString()) }
            .sortedBy { it["name"]!!.lowercase() }
    }
}
