package com.hamza.wifi_share

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.net.wifi.p2p.WifiP2pConfig
import android.net.wifi.p2p.WifiP2pGroup
import android.net.wifi.p2p.WifiP2pManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface

/**
 * Foreground service that owns the Wi-Fi Direct group (the network other
 * devices join) and the proxy that relays their traffic over the phone's
 * existing Wi-Fi connection.
 */
class HotspotService : Service() {

    companion object {
        const val ACTION_START = "com.hamza.wifi_share.START"
        const val ACTION_STOP = "com.hamza.wifi_share.STOP"
        const val EXTRA_NAME = "name"
        const val EXTRA_PASSWORD = "password"
        const val EXTRA_BAND = "band"
        const val EXTRA_PORT = "port"

        private const val NOTIFICATION_ID = 4201
        private const val CHANNEL_ID = "wifi_share"
        private const val MONITOR_INTERVAL_MS = 3_000L
    }

    private val handler = Handler(Looper.getMainLooper())
    private var manager: WifiP2pManager? = null
    private var channel: WifiP2pManager.Channel? = null
    private var proxy: ProxyServer? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var session = 0
    private var missingGroupChecks = 0

    private var networkName = ""
    private var password = ""
    private var band = "auto"
    private var port = 8282

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                networkName = intent.getStringExtra(EXTRA_NAME) ?: ""
                password = intent.getStringExtra(EXTRA_PASSWORD) ?: ""
                band = intent.getStringExtra(EXTRA_BAND) ?: "auto"
                port = intent.getIntExtra(EXTRA_PORT, 8282)
                HotspotState.markStarting(port)
                if (!enterForeground()) return START_NOT_STICKY
                beginStart()
            }
            ACTION_STOP -> {
                shutdown()
                HotspotState.markStopped()
                leaveForeground()
                stopSelf()
            }
            else -> stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        shutdown()
        val s = HotspotState.status
        if (s == HotspotState.RUNNING || s == HotspotState.STARTING) HotspotState.markStopped()
        super.onDestroy()
    }

    // ---------------------------------------------------------------- start

    private fun beginStart() {
        shutdown()
        val s = session
        acquireLocks()
        val m = getSystemService(Context.WIFI_P2P_SERVICE) as? WifiP2pManager
        if (m == null) {
            fail("p2p_unsupported", null)
            return
        }
        val ch = m.initialize(this, mainLooper) {
            if (s == session) fail("channel_lost", null)
        }
        if (ch == null) {
            fail("p2p_unsupported", "initialize returned null")
            return
        }
        manager = m
        channel = ch
        // Clear any group left by this or another app before creating ours.
        m.removeGroup(ch, object : WifiP2pManager.ActionListener {
            override fun onSuccess() {
                handler.postDelayed({ createGroup(s, 0) }, 500)
            }

            override fun onFailure(reason: Int) {
                createGroup(s, 0)
            }
        })
    }

    @SuppressLint("MissingPermission")
    private fun createGroup(s: Int, attempt: Int) {
        if (s != session) return
        val m = manager ?: return
        val ch = channel ?: return
        val listener = object : WifiP2pManager.ActionListener {
            override fun onSuccess() {
                if (s == session) waitForGroup(s, 0)
            }

            override fun onFailure(reason: Int) {
                if (s != session) return
                if (reason == WifiP2pManager.BUSY && attempt < 2) {
                    m.removeGroup(ch, null)
                    handler.postDelayed({ createGroup(s, attempt + 1) }, 1_500)
                } else {
                    fail(reasonCode(reason), "reason=$reason")
                }
            }
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val builder = WifiP2pConfig.Builder()
                    .setNetworkName(networkName)
                    .setPassphrase(password)
                    .enablePersistentMode(false)
                when (band) {
                    "2g" -> builder.setGroupOperatingBand(WifiP2pConfig.GROUP_OWNER_BAND_2GHZ)
                    "5g" -> builder.setGroupOperatingBand(WifiP2pConfig.GROUP_OWNER_BAND_5GHZ)
                    else -> builder.setGroupOperatingBand(WifiP2pConfig.GROUP_OWNER_BAND_AUTO)
                }
                m.createGroup(ch, builder.build(), listener)
            } else {
                // Android 9 and older pick the name and password themselves.
                m.createGroup(ch, listener)
            }
        } catch (e: SecurityException) {
            fail("permission", e.message)
        } catch (e: IllegalArgumentException) {
            fail("invalid_config", e.message)
        }
    }

    @SuppressLint("MissingPermission")
    private fun waitForGroup(s: Int, attempt: Int) {
        if (s != session) return
        val m = manager ?: return
        val ch = channel ?: return
        try {
            m.requestGroupInfo(ch) { group ->
                if (s != session) return@requestGroupInfo
                if (group == null || !group.isGroupOwner) {
                    if (attempt < 30) {
                        handler.postDelayed({ waitForGroup(s, attempt + 1) }, 500)
                    } else {
                        fail("group_timeout", null)
                    }
                    return@requestGroupInfo
                }
                onGroupReady(s, group)
            }
        } catch (e: SecurityException) {
            fail("permission", e.message)
        }
    }

    private fun onGroupReady(s: Int, group: WifiP2pGroup) {
        HotspotState.ssid = group.networkName
        HotspotState.passphrase = group.passphrase
        updateDevices(group)
        val iface = group.`interface`
        val listenPort = port
        Thread({
            var address: Inet4Address? = null
            for (i in 0 until 20) {
                address = findGroupAddress(iface)
                if (address != null) break
                Thread.sleep(300)
            }
            val bindAddress = address ?: InetAddress.getByName("192.168.49.1") as Inet4Address
            val server = ProxyServer(bindAddress, listenPort)
            try {
                server.start()
            } catch (e: Exception) {
                handler.post { if (s == session) fail("proxy_bind", e.message) }
                return@Thread
            }
            handler.post {
                if (s != session) {
                    Thread { server.stop() }.start()
                    return@post
                }
                proxy = server
                HotspotState.markRunning(bindAddress.hostAddress ?: "192.168.49.1", server)
                refreshNotification()
                scheduleMonitor(s)
            }
        }, "wifi-share-setup").start()
    }

    private fun findGroupAddress(name: String?): Inet4Address? {
        return try {
            val all = NetworkInterface.getNetworkInterfaces()?.toList() ?: emptyList()
            val candidates = all.filter { it.name == name } +
                all.filter { it.name != name && it.name.startsWith("p2p") }
            candidates.firstNotNullOfOrNull { ni ->
                ni.inetAddresses.toList()
                    .filterIsInstance<Inet4Address>()
                    .firstOrNull { !it.isLoopbackAddress }
            }
        } catch (e: Exception) {
            null
        }
    }

    // -------------------------------------------------------------- monitor

    private fun scheduleMonitor(s: Int) {
        handler.postDelayed({
            if (s == session) {
                refreshGroup(s)
                refreshNotification()
                scheduleMonitor(s)
            }
        }, MONITOR_INTERVAL_MS)
    }

    @SuppressLint("MissingPermission")
    private fun refreshGroup(s: Int) {
        val m = manager ?: return
        val ch = channel ?: return
        try {
            m.requestGroupInfo(ch) { group ->
                if (s != session) return@requestGroupInfo
                if (group == null) {
                    missingGroupChecks++
                    if (missingGroupChecks >= 4) fail("group_lost", null)
                } else {
                    missingGroupChecks = 0
                    updateDevices(group)
                }
            }
        } catch (e: SecurityException) {
            // Permission revoked while running; the next check reports it.
        }
    }

    private fun updateDevices(group: WifiP2pGroup) {
        HotspotState.devices = group.clientList.map { d ->
            d.deviceName?.takeIf { it.isNotBlank() } ?: d.deviceAddress ?: "?"
        }
    }

    // ------------------------------------------------------------- shutdown

    private fun fail(code: String, detail: String?) {
        shutdown()
        HotspotState.markError(code, detail)
        leaveForeground()
        stopSelf()
    }

    private fun shutdown() {
        session++
        missingGroupChecks = 0
        handler.removeCallbacksAndMessages(null)
        proxy?.let { p -> Thread { p.stop() }.start() }
        proxy = null
        val m = manager
        val ch = channel
        manager = null
        channel = null
        if (m != null && ch != null) {
            try {
                m.removeGroup(ch, object : WifiP2pManager.ActionListener {
                    override fun onSuccess() = closeChannel(ch)
                    override fun onFailure(reason: Int) = closeChannel(ch)
                })
            } catch (e: Exception) {
                closeChannel(ch)
            }
        }
        releaseLocks()
    }

    private fun closeChannel(ch: WifiP2pManager.Channel) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            try {
                ch.close()
            } catch (e: Exception) {
                // ignore
            }
        }
    }

    // ---------------------------------------------------------------- locks

    @Suppress("DEPRECATION")
    @SuppressLint("WakelockTimeout")
    private fun acquireLocks() {
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            wifiLock = wm.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "wifi_share").apply {
                setReferenceCounted(false)
                acquire()
            }
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "wifi_share:proxy").apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (e: Exception) {
            // Locks only improve stability; sharing still works without them.
        }
    }

    private fun releaseLocks() {
        try {
            wifiLock?.takeIf { it.isHeld }?.release()
        } catch (e: Exception) {
            // ignore
        }
        try {
            wakeLock?.takeIf { it.isHeld }?.release()
        } catch (e: Exception) {
            // ignore
        }
        wifiLock = null
        wakeLock = null
    }

    // --------------------------------------------------------- notification

    private fun enterForeground(): Boolean {
        return try {
            val n = buildNotification("جاري تشغيل المشاركة…")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            } else {
                startForeground(NOTIFICATION_ID, n)
            }
            true
        } catch (e: Exception) {
            HotspotState.markError("foreground", e.message)
            stopSelf()
            false
        }
    }

    private fun leaveForeground() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    private fun refreshNotification() {
        if (HotspotState.status != HotspotState.RUNNING) return
        val p = proxy
        val devices = HotspotState.devices.size
        val text = "الأجهزة: $devices • ↑ ${formatBytes(p?.bytesUp?.get() ?: 0L)} • ↓ ${formatBytes(p?.bytesDown?.get() ?: 0L)}"
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIFICATION_ID, buildNotification(text))
        } catch (e: Exception) {
            // ignore
        }
    }

    private fun buildNotification(text: String): Notification {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "مشاركة الواي فاي", NotificationManager.IMPORTANCE_LOW)
            )
        }
        val openIntent = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val stopIntent = PendingIntent.getService(
            this, 1,
            Intent(this, HotspotService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val ssid = HotspotState.ssid
        return builder
            .setSmallIcon(R.drawable.ic_stat_share)
            .setContentTitle(if (ssid != null) "مشاركة: $ssid" else "مشاركة الواي فاي")
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(openIntent)
            .addAction(Notification.Action.Builder(null as android.graphics.drawable.Icon?, "إيقاف", stopIntent).build())
            .build()
    }

    private fun formatBytes(b: Long): String = when {
        b >= 1L shl 30 -> String.format(java.util.Locale.US, "%.2f GB", b / (1L shl 30).toDouble())
        b >= 1L shl 20 -> String.format(java.util.Locale.US, "%.1f MB", b / (1L shl 20).toDouble())
        b >= 1L shl 10 -> String.format(java.util.Locale.US, "%.0f KB", b / (1L shl 10).toDouble())
        else -> "$b B"
    }

    private fun reasonCode(reason: Int): String = when (reason) {
        WifiP2pManager.P2P_UNSUPPORTED -> "p2p_unsupported"
        WifiP2pManager.BUSY -> "p2p_busy"
        else -> "p2p_error"
    }
}
