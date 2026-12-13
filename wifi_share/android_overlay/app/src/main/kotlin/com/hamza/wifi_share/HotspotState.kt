package com.hamza.wifi_share

/** Process-wide snapshot of the sharing session, read by the Flutter UI. */
object HotspotState {
    const val STOPPED = "stopped"
    const val STARTING = "starting"
    const val RUNNING = "running"
    const val ERROR = "error"

    @Volatile var status: String = STOPPED
    @Volatile var errorCode: String? = null
    @Volatile var errorDetail: String? = null
    @Volatile var ssid: String? = null
    @Volatile var passphrase: String? = null
    @Volatile var ip: String? = null
    @Volatile var port: Int = 0
    @Volatile var devices: List<String> = emptyList()
    @Volatile var startedAt: Long = 0
    @Volatile var proxy: ProxyServer? = null

    @Synchronized
    fun markStarting(port: Int) {
        status = STARTING
        errorCode = null
        errorDetail = null
        ssid = null
        passphrase = null
        ip = null
        this.port = port
        devices = emptyList()
        startedAt = 0
        proxy = null
    }

    @Synchronized
    fun markRunning(ip: String, server: ProxyServer) {
        this.ip = ip
        proxy = server
        startedAt = System.currentTimeMillis()
        status = RUNNING
    }

    @Synchronized
    fun markError(code: String, detail: String?) {
        status = ERROR
        errorCode = code
        errorDetail = detail
        proxy = null
        devices = emptyList()
    }

    @Synchronized
    fun markStopped() {
        status = STOPPED
        proxy = null
        devices = emptyList()
        startedAt = 0
    }

    @Synchronized
    fun toMap(): Map<String, Any?> {
        val p = proxy
        return mapOf(
            "status" to status,
            "errorCode" to errorCode,
            "errorDetail" to errorDetail,
            "ssid" to ssid,
            "passphrase" to passphrase,
            "ip" to ip,
            "port" to port,
            "devices" to devices,
            "startedAt" to startedAt,
            "bytesUp" to (p?.bytesUp?.get() ?: 0L),
            "bytesDown" to (p?.bytesDown?.get() ?: 0L),
            "activeConnections" to (p?.activeConnections?.get() ?: 0),
            "proxyClients" to (p?.recentClientCount(120_000L) ?: 0),
        )
    }
}
