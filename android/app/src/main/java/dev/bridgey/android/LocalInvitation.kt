package dev.bridgey.android

import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket

internal class LocalInvitation private constructor(val id: String, val hosts: List<InetAddress>) {
    fun connect(): Socket {
        for (host in hosts) {
            val socket = Socket()
            try {
                socket.connect(InetSocketAddress(host, 42458), 2200)
                return socket
            } catch (_: java.io.IOException) {
                socket.close()
            }
        }
        throw java.io.IOException("No direct route")
    }

    companion object {
        private val token = Regex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
        fun parse(source: String): LocalInvitation? {
            if (source.length > 128 || !source.startsWith("bridgey:pair:1:")) return null
            val parts = source.removePrefix("bridgey:pair:1:").split(':')
            if (parts.size != 2 || !token.matches(parts[0])) return null
            val entries = parts[1].split(',')
            if (entries.size !in 1..4 || entries.toSet().size != entries.size) return null
            val hosts = entries.map { address ->
                val bytes = address.split('.').map { octet ->
                    val n = octet.toIntOrNull() ?: return null
                    if (n !in 0..255 || n.toString() != octet) return null
                    n.toByte()
                }
                if (bytes.size != 4) return null
                // Construct a literal only. Scans never trigger DNS, URLs or custom ports.
                InetAddress.getByAddress(bytes.toByteArray()).also { if (!it.isSiteLocalAddress) return null }
            }
            return LocalInvitation("qr:" + parts[0], hosts)
        }
    }
}
