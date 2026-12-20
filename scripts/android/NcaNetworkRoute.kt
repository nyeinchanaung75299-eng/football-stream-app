package __NCA_PACKAGE__

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel

// Observe the app's default network only. A VPN on another profile may
// not carry this app's traffic.
object NcaNetworkRoute {
    fun attach(context: Context, engine: FlutterEngine) {
        val manager = context.applicationContext
            .getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val main = Handler(Looper.getMainLooper())
        val handler = object : EventChannel.StreamHandler {
            private var callback: ConnectivityManager.NetworkCallback? = null

            private fun publish(events: EventChannel.EventSink) {
                val vpn = runCatching {
                    if (Build.VERSION.SDK_INT < 23) null else
                        manager.getNetworkCapabilities(manager.activeNetwork)
                            ?.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
                }.getOrNull()
                events.success(vpn)
            }

            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                if (Build.VERSION.SDK_INT >= 24) {
                    val observer = object : ConnectivityManager.NetworkCallback() {
                        private fun changed() {
                            main.post { if (callback === this) publish(events) }
                        }
                        override fun onAvailable(network: Network) = changed()
                        override fun onLost(network: Network) = changed()
                        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) = changed()
                    }
                    callback = observer
                    runCatching { manager.registerDefaultNetworkCallback(observer) }
                }
                publish(events)
            }

            override fun onCancel(arguments: Any?) {
                callback?.let { runCatching { manager.unregisterNetworkCallback(it) } }
                callback = null
            }
        }
        EventChannel(engine.dartExecutor.binaryMessenger, "nca/default_vpn")
            .setStreamHandler(handler)
        engine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
            override fun onPreEngineRestart() = handler.onCancel(null)
            override fun onEngineWillDestroy() = handler.onCancel(null)
        })
    }
}
