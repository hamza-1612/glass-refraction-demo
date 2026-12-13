package com.hamza.wifi_share

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL = "wifi_share/control"
        private const val PERMISSION_REQUEST = 7301
        private const val PREFS = "wifi_share"
    }

    private var pendingPermissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "requirements" -> result.success(requirements())
                "requestPermissions" -> requestNeededPermissions(result)
                "openWifiSettings" -> result.success(openSettings(Settings.ACTION_WIFI_SETTINGS))
                "openLocationSettings" -> result.success(openSettings(Settings.ACTION_LOCATION_SOURCE_SETTINGS))
                "status" -> result.success(HotspotState.toMap())
                "loadSettings" -> result.success(loadSettings())
                "start" -> {
                    val name = call.argument<String>("name") ?: ""
                    val password = call.argument<String>("password") ?: ""
                    val band = call.argument<String>("band") ?: "auto"
                    val port = call.argument<Int>("port") ?: 8282
                    saveSettings(call.argument<String>("label") ?: "", call.argument<String>("code") ?: "",
                        password, band, port)
                    startHotspot(name, password, band, port)
                    result.success(null)
                }
                "stop" -> {
                    stopHotspot()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    // ------------------------------------------------------------ service

    private fun startHotspot(name: String, password: String, band: String, port: Int) {
        HotspotState.markStarting(port)
        val intent = Intent(this, HotspotService::class.java)
            .setAction(HotspotService.ACTION_START)
            .putExtra(HotspotService.EXTRA_NAME, name)
            .putExtra(HotspotService.EXTRA_PASSWORD, password)
            .putExtra(HotspotService.EXTRA_BAND, band)
            .putExtra(HotspotService.EXTRA_PORT, port)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(intent) else startService(intent)
        } catch (e: Exception) {
            HotspotState.markError("foreground", e.message)
        }
    }

    private fun stopHotspot() {
        try {
            startService(Intent(this, HotspotService::class.java).setAction(HotspotService.ACTION_STOP))
        } catch (e: Exception) {
            stopService(Intent(this, HotspotService::class.java))
            HotspotState.markStopped()
        }
    }

    // ------------------------------------------------------- requirements

    private fun essentialPermissions(): List<String> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            listOf(Manifest.permission.NEARBY_WIFI_DEVICES)
        } else {
            listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        }

    private fun optionalPermissions(): List<String> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            listOf(Manifest.permission.POST_NOTIFICATIONS)
        } else {
            emptyList()
        }

    private fun granted(p: String) = checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    private fun requirements(): Map<String, Any?> {
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        return mapOf(
            "wifiDirect" to packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_DIRECT),
            "wifiEnabled" to wifi.isWifiEnabled,
            "permissionsGranted" to essentialPermissions().all { granted(it) },
            "locationRequired" to (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU),
            "locationEnabled" to isLocationEnabled(),
            "upstream" to upstreamType(),
            "customNetwork" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q),
            "sdk" to Build.VERSION.SDK_INT,
        )
    }

    private fun isLocationEnabled(): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                (getSystemService(Context.LOCATION_SERVICE) as LocationManager).isLocationEnabled
            } else {
                @Suppress("DEPRECATION")
                Settings.Secure.getInt(contentResolver, Settings.Secure.LOCATION_MODE) !=
                    Settings.Secure.LOCATION_MODE_OFF
            }
        } catch (e: Exception) {
            true
        }
    }

    private fun upstreamType(): String {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return "none"
            if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) return "none"
            when {
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
                else -> "other"
            }
        } catch (e: Exception) {
            "none"
        }
    }

    private fun requestNeededPermissions(result: MethodChannel.Result) {
        val missing = (essentialPermissions() + optionalPermissions()).filterNot { granted(it) }
        if (missing.isEmpty()) {
            result.success(true)
            return
        }
        pendingPermissionResult?.success(false)
        pendingPermissionResult = result
        requestPermissions(missing.toTypedArray(), PERMISSION_REQUEST)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == PERMISSION_REQUEST) {
            pendingPermissionResult?.success(essentialPermissions().all { granted(it) })
            pendingPermissionResult = null
        }
    }

    private fun openSettings(action: String): Boolean {
        return try {
            startActivity(Intent(action))
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }

    // ----------------------------------------------------------- settings

    private fun saveSettings(label: String, code: String, password: String, band: String, port: Int) {
        getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("label", label)
            .putString("code", code)
            .putString("password", password)
            .putString("band", band)
            .putInt("port", port)
            .apply()
    }

    private fun loadSettings(): Map<String, Any?>? {
        val p = getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (!p.contains("password")) return null
        return mapOf(
            "label" to p.getString("label", ""),
            "code" to p.getString("code", ""),
            "password" to p.getString("password", ""),
            "band" to p.getString("band", "auto"),
            "port" to p.getInt("port", 8282),
        )
    }
}
