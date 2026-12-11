package app.openair.openair

import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var pending: ((Boolean) -> Unit)? = null

    override fun provideFlutterEngine(context: Context): FlutterEngine = Bridge.engine(context)

    override fun shouldDestroyEngineWithHost() = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Bridge.activity = this
        fromTile(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        fromTile(intent)
    }

    override fun onDestroy() {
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

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == ASK_VPN) {
            pending?.invoke(resultCode == RESULT_OK)
            pending = null
        }
    }

    companion object {
        const val TURN_ON = "turnOn"
        private const val ASK_VPN = 47
    }
}
