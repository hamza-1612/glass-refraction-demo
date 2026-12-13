package com.hamza.wifi_share

import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/**
 * A small HTTP proxy (plain HTTP forwarding + CONNECT tunnels for HTTPS).
 *
 * Android does not let a normal app route (NAT) packets between networks, so
 * devices on the Wi-Fi Direct group reach the internet through this proxy:
 * the phone opens the real connection over its own Wi-Fi and relays bytes.
 * It listens only on the group's address and accepts only that subnet.
 */
class ProxyServer(private val bindAddress: Inet4Address, private val port: Int) {

    val bytesUp = AtomicLong()
    val bytesDown = AtomicLong()
    val activeConnections = AtomicInteger()

    private val clientsSeen = ConcurrentHashMap<String, Long>()
    private val sockets: MutableSet<Socket> = ConcurrentHashMap.newKeySet()
    private val pool: ExecutorService = Executors.newCachedThreadPool { r ->
        Thread(r, "wifi-share-proxy").apply { isDaemon = true }
    }
    private val subnet = bindAddress.address.copyOf(3)
    private val selfHost = bindAddress.hostAddress ?: ""

    @Volatile private var server: ServerSocket? = null
    @Volatile private var running = false

    @Throws(IOException::class)
    fun start() {
        val ss = ServerSocket()
        try {
            ss.reuseAddress = true
            ss.bind(InetSocketAddress(bindAddress, port), 256)
        } catch (e: IOException) {
            closeQuietly(ss)
            throw e
        }
        server = ss
        running = true
        Thread({ acceptLoop(ss) }, "wifi-share-accept").apply { isDaemon = true }.start()
    }

    fun stop() {
        running = false
        server?.let { closeQuietly(it) }
        server = null
        for (s in sockets) closeQuietly(s)
        sockets.clear()
        pool.shutdownNow()
    }

    fun recentClientCount(windowMs: Long): Int {
        val now = System.currentTimeMillis()
        return clientsSeen.values.count { now - it < windowMs }
    }

    private fun acceptLoop(ss: ServerSocket) {
        while (running) {
            val s = try {
                ss.accept()
            } catch (e: IOException) {
                if (!running) return
                Thread.sleep(50)
                continue
            }
            if (!isGroupClient(s.inetAddress)) {
                closeQuietly(s)
                continue
            }
            clientsSeen[s.inetAddress.hostAddress ?: "?"] = System.currentTimeMillis()
            try {
                pool.execute { handle(s) }
            } catch (e: RejectedExecutionException) {
                closeQuietly(s)
            }
        }
    }

    private fun isGroupClient(addr: InetAddress?): Boolean {
        if (addr == null) return false
        if (addr.isLoopbackAddress) return true
        if (addr !is Inet4Address) return false
        return addr.address.copyOf(3).contentEquals(subnet)
    }

    private fun handle(client: Socket) {
        sockets.add(client)
        activeConnections.incrementAndGet()
        var upstream: Socket? = null
        try {
            client.soTimeout = HEAD_TIMEOUT_MS
            client.tcpNoDelay = true
            val input = BufferedInputStream(client.getInputStream(), BUFFER_SIZE)
            val out = client.getOutputStream()
            val head = readHead(input) ?: return
            val lines = head.split('\n').map { it.trimEnd('\r') }
            val requestLine = lines.first().split(' ').filter { it.isNotEmpty() }
            if (requestLine.size != 3) {
                respond(out, 400, "Bad Request", "Malformed request line")
                return
            }
            val method = requestLine[0]
            val target = requestLine[1]
            val version = requestLine[2]
            val headers = lines.drop(1).filter { it.isNotEmpty() }

            when {
                method.equals("CONNECT", ignoreCase = true) -> {
                    val hp = splitHostPort(target, 443)
                    if (hp == null) {
                        respond(out, 400, "Bad Request", "Bad CONNECT target")
                        return
                    }
                    val up = openUpstream(hp.first, hp.second)
                    if (up == null) {
                        respond(out, 502, "Bad Gateway", "Cannot reach ${hp.first}:${hp.second}")
                        return
                    }
                    upstream = up
                    out.write("HTTP/1.1 200 Connection Established\r\n\r\n".toByteArray(Charsets.ISO_8859_1))
                    out.flush()
                    relay(client, input, up)
                }

                target.startsWith("http://", ignoreCase = true) -> {
                    val rest = target.substring(7)
                    val cut = rest.indexOfFirst { it == '/' || it == '?' || it == '#' }
                    val authority = (if (cut < 0) rest else rest.substring(0, cut)).substringAfterLast('@')
                    var path = if (cut < 0) "/" else rest.substring(cut).substringBefore('#')
                    if (path.isEmpty()) path = "/"
                    if (path.startsWith("?")) path = "/$path"
                    val hp = splitHostPort(authority, 80)
                    if (hp == null) {
                        respond(out, 400, "Bad Request", "Bad URL")
                        return
                    }
                    if (hp.first == selfHost && hp.second == port) {
                        serveLocal(out, path)
                        return
                    }
                    val up = openUpstream(hp.first, hp.second)
                    if (up == null) {
                        respond(out, 502, "Bad Gateway", "Cannot reach ${hp.first}:${hp.second}")
                        return
                    }
                    upstream = up
                    val upgrade = headers.any { it.startsWith("upgrade:", ignoreCase = true) }
                    val sb = StringBuilder()
                    sb.append(method).append(' ').append(path).append(' ').append(version).append("\r\n")
                    var hasHost = false
                    for (h in headers) {
                        val name = h.substringBefore(':').trim().lowercase()
                        if (name == "proxy-connection" || name == "proxy-authorization" || name == "keep-alive") continue
                        if (name == "connection" && !upgrade) continue
                        if (name == "host") hasHost = true
                        sb.append(h).append("\r\n")
                    }
                    if (!hasHost) sb.append("Host: ").append(authority).append("\r\n")
                    if (!upgrade) sb.append("Connection: close\r\n")
                    sb.append("\r\n")
                    val bytes = sb.toString().toByteArray(Charsets.ISO_8859_1)
                    up.getOutputStream().write(bytes)
                    up.getOutputStream().flush()
                    bytesUp.addAndGet(bytes.size.toLong())
                    relay(client, input, up)
                }

                target.startsWith("/") -> serveLocal(out, target)

                else -> respond(out, 400, "Bad Request", "Unsupported request")
            }
        } catch (e: IOException) {
            // Client or server went away; nothing to report.
        } catch (e: RuntimeException) {
            // Malformed input or pool shut down during stop().
        } finally {
            upstream?.let {
                closeQuietly(it)
                sockets.remove(it)
            }
            closeQuietly(client)
            sockets.remove(client)
            activeConnections.decrementAndGet()
        }
    }

    private fun openUpstream(host: String, port: Int): Socket? {
        val s = Socket()
        sockets.add(s)
        return try {
            s.connect(InetSocketAddress(host, port), CONNECT_TIMEOUT_MS)
            s.tcpNoDelay = true
            s
        } catch (e: IOException) {
            closeQuietly(s)
            sockets.remove(s)
            null
        } catch (e: IllegalArgumentException) {
            closeQuietly(s)
            sockets.remove(s)
            null
        }
    }

    /** Copies bytes both ways until either side closes or the pair is idle too long. */
    private fun relay(client: Socket, clientIn: InputStream, upstream: Socket) {
        client.soTimeout = POLL_TIMEOUT_MS
        upstream.soTimeout = POLL_TIMEOUT_MS
        val activity = AtomicLong(System.currentTimeMillis())
        val upOut = upstream.getOutputStream()
        val uploader = pool.submit(Runnable {
            pump(clientIn, upOut, bytesUp, activity)
            shutdownOutputQuietly(upstream)
        })
        pump(upstream.getInputStream(), client.getOutputStream(), bytesDown, activity)
        shutdownOutputQuietly(client)
        try {
            uploader.get(IDLE_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        } catch (e: Exception) {
            uploader.cancel(true)
        }
    }

    private fun pump(input: InputStream, output: OutputStream, counter: AtomicLong, activity: AtomicLong) {
        val buf = ByteArray(BUFFER_SIZE)
        while (true) {
            val n = try {
                input.read(buf)
            } catch (e: SocketTimeoutException) {
                if (running && System.currentTimeMillis() - activity.get() < IDLE_TIMEOUT_MS) continue
                return
            } catch (e: IOException) {
                return
            }
            if (n < 0) return
            if (n == 0) continue
            try {
                output.write(buf, 0, n)
                output.flush()
            } catch (e: IOException) {
                return
            }
            counter.addAndGet(n.toLong())
            activity.set(System.currentTimeMillis())
        }
    }

    /** Reads the request head up to the blank line, leaving any body in [input]. */
    private fun readHead(input: InputStream): String? {
        val buf = ByteArrayOutputStream(1024)
        var lineLength = 0
        var started = false
        while (buf.size() < MAX_HEAD_BYTES) {
            val b = input.read()
            if (b < 0) return null
            when (b) {
                '\n'.code -> {
                    if (started && lineLength == 0) return buf.toString("ISO-8859-1").trimEnd()
                    if (started) buf.write(b)
                    lineLength = 0
                }
                '\r'.code -> if (started) buf.write(b)
                else -> {
                    started = true
                    lineLength++
                    buf.write(b)
                }
            }
        }
        return null
    }

    private fun serveLocal(out: OutputStream, path: String) {
        val clean = path.substringBefore('?')
        if (clean == "/proxy.pac" || clean == "/wpad.dat") {
            val pac = """
                function FindProxyForURL(url, host) {
                  if (isPlainHostName(host) || host == "localhost" || shExpMatch(host, "192.168.49.*")) return "DIRECT";
                  return "PROXY $selfHost:$port";
                }
            """.trimIndent() + "\n"
            write(out, 200, "OK", "application/x-ns-proxy-autoconfig", pac.toByteArray(Charsets.UTF_8))
            return
        }
        val html = """
            <!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <title>مشاركة الواي فاي</title>
            <style>body{font-family:sans-serif;max-width:560px;margin:24px auto;padding:0 16px;line-height:1.7}
            code{background:#eee;padding:2px 6px;border-radius:4px;direction:ltr;display:inline-block}</style>
            </head><body>
            <h2>مشاركة الواي فاي</h2>
            <p>للإنترنت ضع البروكسي في إعدادات شبكة الواي فاي على جهازك:</p>
            <p>الخادم (Host): <code>$selfHost</code><br>المنفذ (Port): <code>$port</code></p>
            <p>أو اختر إعداد تلقائي (PAC) بالرابط:<br><code>http://$selfHost:$port/proxy.pac</code></p>
            </body></html>
        """.trimIndent()
        write(out, 200, "OK", "text/html; charset=utf-8", html.toByteArray(Charsets.UTF_8))
    }

    private fun respond(out: OutputStream, code: Int, reason: String, message: String) {
        write(out, code, reason, "text/plain; charset=utf-8", (message + "\n").toByteArray(Charsets.UTF_8))
    }

    private fun write(out: OutputStream, code: Int, reason: String, type: String, body: ByteArray) {
        try {
            val head = "HTTP/1.1 $code $reason\r\n" +
                "Content-Type: $type\r\n" +
                "Content-Length: ${body.size}\r\n" +
                "Cache-Control: no-store\r\n" +
                "Connection: close\r\n\r\n"
            out.write(head.toByteArray(Charsets.ISO_8859_1))
            out.write(body)
            out.flush()
        } catch (e: IOException) {
            // Client left.
        }
    }

    companion object {
        private const val BUFFER_SIZE = 32 * 1024
        private const val MAX_HEAD_BYTES = 64 * 1024
        private const val HEAD_TIMEOUT_MS = 30_000
        private const val CONNECT_TIMEOUT_MS = 15_000
        private const val POLL_TIMEOUT_MS = 60_000
        private const val IDLE_TIMEOUT_MS = 10 * 60_000L

        /** Splits "host:port", "[v6]:port" or a bare host. Returns null when invalid. */
        fun splitHostPort(value: String, defaultPort: Int): Pair<String, Int>? {
            val s = value.trim()
            if (s.isEmpty()) return null
            val host: String
            val port: Int?
            if (s.startsWith("[")) {
                val end = s.indexOf(']')
                if (end < 0) return null
                host = s.substring(1, end)
                val rest = s.substring(end + 1)
                port = when {
                    rest.isEmpty() -> defaultPort
                    rest.startsWith(":") -> rest.substring(1).toIntOrNull()
                    else -> null
                }
            } else {
                val first = s.indexOf(':')
                val last = s.lastIndexOf(':')
                if (first < 0) {
                    host = s
                    port = defaultPort
                } else if (first == last) {
                    host = s.substring(0, first)
                    port = s.substring(first + 1).toIntOrNull()
                } else {
                    host = s // bare IPv6 literal
                    port = defaultPort
                }
            }
            if (host.isEmpty() || port == null || port !in 1..65535) return null
            return host to port
        }

        private fun closeQuietly(c: java.io.Closeable) {
            try {
                c.close()
            } catch (e: IOException) {
                // ignore
            }
        }

        private fun shutdownOutputQuietly(s: Socket) {
            try {
                if (!s.isClosed && !s.isOutputShutdown) s.shutdownOutput()
            } catch (e: IOException) {
                // ignore
            }
        }
    }
}
