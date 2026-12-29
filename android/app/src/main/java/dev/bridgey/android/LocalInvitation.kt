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
        private const val LINK_PREFIX = "https://bridgey.ai/pair/#1:"
        private const val LEGACY_PREFIX = "bridgey:pair:1:"
        private val token = Regex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
        // Validate the entire raw string, including the fragment. No URL
        // decoding, alternate authorities, user info, queries or redirects.
        fun fromCameraLink(source: String?): LocalInvitation? {
            if (source == null || !source.startsWith(LINK_PREFIX)) return null
            return parse(source)
        }

        fun parse(source: String): LocalInvitation? {
            if (source.length > 128) return null
            val payload = when {
                source.startsWith(LINK_PREFIX) -> source.removePrefix(LINK_PREFIX)
                source.startsWith(LEGACY_PREFIX) -> source.removePrefix(LEGACY_PREFIX)
                else -> return null
            }
            val parts = payload.split(':')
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
