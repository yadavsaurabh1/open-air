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

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var pending: ((Boolean) -> Unit)? = null
    private var saving: Pair<String, (String?, Boolean) -> Unit>? = null

    override fun provideFlutterEngine(context: Context): FlutterEngine = Bridge.engine(context)

    override fun shouldDestroyEngineWithHost() = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Bridge.activity = this
        // reopened from Recents or recreated: that tap was already handled
        if (savedInstanceState == null && (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0) fromTile(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        fromTile(intent)
    }

    override fun onDestroy() {
        // the answer can't reach this activity any more; waiting on it would hold up the engine
        pending?.invoke(false)
        pending = null
        saving?.second?.invoke(null, false)
        saving = null
        if (Bridge.activity === this) Bridge.activity = null
        super.onDestroy()
    }

    // A tile opens the app when Android still has to ask for the VPN permission.
    private fun fromTile(intent: Intent?) {
        val what = intent?.getStringExtra(TURN_ON) ?: return
        intent.removeExtra(TURN_ON)
        Bridge.set(this, what, true)
    }

    fun askVpn(done: (Boolean) -> Unit) {
        val intent = VpnService.prepare(this) ?: return done(true)
        pending?.invoke(false)
        pending = done
        startActivityForResult(intent, ASK_VPN)
    }

    /** Android's own "save as" screen. [done] gets an error, or whether it was saved. */
    fun saveText(name: String, type: String, text: String, done: (String?, Boolean) -> Unit) {
        saving?.second?.invoke(null, false)
        saving = text to done
        val ask = Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType(type).putExtra(Intent.EXTRA_TITLE, name)
        try {
            startActivityForResult(ask, SAVE_TEXT)
        } catch (_: ActivityNotFoundException) {
            saving = null
            done("This device has no app to save files with", false)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == ASK_VPN) {
            pending?.invoke(resultCode == RESULT_OK)
            pending = null
        }
        if (requestCode == SAVE_TEXT) {
            val (text, done) = saving ?: return
            saving = null
            val to = data?.data
            if (resultCode != RESULT_OK || to == null) return done(null, false)
            try {
                contentResolver.openOutputStream(to, "wt")!!.use { it.write(text.toByteArray()) }
                done(null, true)
            } catch (e: Exception) {
                done(e.message ?: "Android would not write the file", false)
            }
        }
    }

    companion object {
        const val TURN_ON = "turnOn"
        private const val ASK_VPN = 47
        private const val SAVE_TEXT = 48
    }
}
