package app.ferry.ferry

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Build
import android.os.PowerManager
import android.util.Log
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Android glue for Ferry's networking (see lib/platform/android_network.dart):
 *  - requests ACCESS_LOCAL_NETWORK on Android 17+ (API 37),
 *  - holds a Wi-Fi multicast lock while the app runs, so UDP broadcast and
 *    mDNS packets reach the app,
 *  - tells Dart when the network changes, so discovery restarts at once,
 *  - holds Wi-Fi locks and a CPU wake lock while files move, so power saving
 *    does not throttle or pause transfers, on screen or off,
 *  - runs [KeepAliveService] when Dart asks, so Ferry keeps its connections
 *    and transfers when it leaves the screen.
 */
class MainActivity : FlutterActivity() {
    private val tag = "ferry"
    private val channelName = "app.ferry/network"
    private val localNetworkPermission = "android.permission.ACCESS_LOCAL_NETWORK"
    private val notificationPermission = "android.permission.POST_NOTIFICATIONS"
    private val requestCode = 4711
    private val notificationRequestCode = 4712

    private var channel: MethodChannel? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private val wifiLocks = mutableListOf<WifiManager.WifiLock>()
    private var cpuLock: PowerManager.WakeLock? = null
    private var pendingResult: MethodChannel.Result? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "requestLocalNetwork" -> requestLocalNetwork(result)
                "acquireMulticastLock" -> {
                    acquireMulticastLock()
                    watchNetwork()
                    result.success(null)
                }
                "setHighPerformance" -> {
                    setHighPerformance(call.arguments as? Boolean ?: false)
                    result.success(null)
                }
                "setKeepAlive" -> result.success(
                    setKeepAlive(
                        call.argument<Boolean>("on") ?: false,
                        call.argument<String>("title") ?: "Ferry",
                        call.argument<String>("text") ?: "",
                    )
                )
                else -> result.notImplemented()
            }
        }
    }

    /*
     * Back on Ferry's first screen must leave Ferry running, as Home does.
     * Finishing the activity destroys the Flutter engine, and with it every
     * connection, transfer and Web share.
     *
     * Two paths lead there:
     *  - Legacy back (Android 12 and older, and 13-15 without predictive
     *    back): Flutter pops its routes, then calls popSystemNavigator(),
     *    whose default finishes the activity.
     *  - Predictive back (Android 16+ for apps targeting 36): while Flutter
     *    has nothing to pop it unregisters its callback, and Android's default
     *    takes over. Tested on Android 17, that finished the activity even
     *    when Ferry was opened from the launcher. So whenever Flutter steps
     *    aside, Ferry registers its own callback, and removes it as soon as
     *    Flutter wants Back again: exactly one of the two is registered.
     */
    private val stayCallback: OnBackInvokedCallback? =
        if (Build.VERSION.SDK_INT >= 33) OnBackInvokedCallback { moveTaskToBack(true) } else null
    private var stayRegistered = false

    override fun popSystemNavigator(): Boolean {
        moveTaskToBack(true)
        return true
    }

    override fun registerOnBackInvokedCallback() {
        setStayCallback(false)
        super.registerOnBackInvokedCallback()
    }

    override fun unregisterOnBackInvokedCallback() {
        super.unregisterOnBackInvokedCallback()
        setStayCallback(true)
    }

    private fun setStayCallback(on: Boolean) {
        if (Build.VERSION.SDK_INT < 33 || on == stayRegistered) return
        val cb = stayCallback ?: return
        if (on) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, cb)
        } else {
            onBackInvokedDispatcher.unregisterOnBackInvokedCallback(cb)
        }
        stayRegistered = on
    }

    private fun requestLocalNetwork(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 37 ||
            checkSelfPermission(localNetworkPermission) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        pendingResult = result
        requestPermissions(arrayOf(localNetworkPermission), requestCode)
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(code, permissions, grantResults)
        if (code == requestCode) {
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingResult?.success(granted)
            pendingResult = null
        } else if (code == notificationRequestCode && grantResults.isNotEmpty()) {
            // Answered (an empty result means the request was interrupted;
            // ask again next time).
            getPreferences(Context.MODE_PRIVATE).edit().putBoolean("asked_notifications", true).apply()
        }
    }

    /**
     * Starts, updates or stops [KeepAliveService]. True while it runs.
     * Android 12+ refuses to start it while Ferry is in the background; Dart
     * then tries again when Ferry returns to the screen.
     */
    private fun setKeepAlive(on: Boolean, title: String, text: String): Boolean {
        val intent = Intent(this, KeepAliveService::class.java)
        if (!on) {
            stopService(intent)
            return false
        }
        if (KeepAliveService.running) {
            KeepAliveService.update(this, title, text)
            return true
        }
        askForNotifications()
        intent.putExtra(KeepAliveService.EXTRA_TITLE, title).putExtra(KeepAliveService.EXTRA_TEXT, text)
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(intent) else startService(intent)
            true
        } catch (e: Exception) {
            Log.w(tag, "Could not start the background service: $e")
            false
        }
    }

    /**
     * Android 13+ hides the background notification until the user allows
     * notifications. The service runs either way; ask once, so people can see
     * why Ferry is still running and tap back into it.
     */
    private fun askForNotifications() {
        if (Build.VERSION.SDK_INT < 33) return
        if (checkSelfPermission(notificationPermission) == PackageManager.PERMISSION_GRANTED) return
        if (getPreferences(Context.MODE_PRIVATE).getBoolean("asked_notifications", false)) return
        requestPermissions(arrayOf(notificationPermission), notificationRequestCode)
    }

    private fun acquireMulticastLock() {
        if (multicastLock?.isHeld == true) return
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        multicastLock = wifi.createMulticastLock("ferry-discovery").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    /**
     * While files move:
     *  - HIGH_PERF keeps Wi-Fi out of power save, also when Ferry is in the
     *    background or the screen is off,
     *  - LOW_LATENCY (Android 10+) also lowers latency while Ferry is on
     *    screen,
     *  - a partial wake lock keeps the CPU running with the screen off.
     * The wake lock times out after an hour as a safety net; Dart renews it
     * while the transfer goes on.
     */
    private fun setHighPerformance(on: Boolean) {
        if (!on) {
            releaseLocks()
            return
        }
        if (wifiLocks.isEmpty()) {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            @Suppress("DEPRECATION")
            wifiLocks += wifi.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "ferry-transfer")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                wifiLocks += wifi.createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "ferry-transfer-low-latency")
            }
            for (lock in wifiLocks) {
                lock.setReferenceCounted(false)
                lock.acquire()
            }
        }
        val power = getSystemService(Context.POWER_SERVICE) as PowerManager
        val cpu = cpuLock ?: power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "ferry:transfer").also {
            it.setReferenceCounted(false)
            cpuLock = it
        }
        cpu.acquire(60 * 60 * 1000L)
    }

    private fun releaseLocks() {
        for (lock in wifiLocks) {
            if (lock.isHeld) lock.release()
        }
        wifiLocks.clear()
        cpuLock?.let { if (it.isHeld) it.release() }
        cpuLock = null
    }

    private fun watchNetwork() {
        if (networkCallback != null) return
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = notifyChanged()
            override fun onLost(network: Network) = notifyChanged()
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) = Unit
        }
        cm.registerDefaultNetworkCallback(cb)
        networkCallback = cb
    }

    private fun notifyChanged() {
        runOnUiThread { channel?.invokeMethod("networkChanged", null) }
    }

    override fun onDestroy() {
        // The Flutter engine goes with this activity, so nothing is left for
        // the service to keep alive.
        stopService(Intent(this, KeepAliveService::class.java))
        networkCallback?.let {
            (getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager).unregisterNetworkCallback(it)
        }
        networkCallback = null
        multicastLock?.let { if (it.isHeld) it.release() }
        releaseLocks()
        super.onDestroy()
    }
}
