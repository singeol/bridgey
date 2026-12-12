package dev.bridgey.core.discovery

import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface
import java.net.SocketException

/** Read a fresh snapshot on demand, including the hotspot even when mobile
 * data is the default network. Some OEMs hide the tethering interface. */
fun phonePairingAddresses(): List<String> {
    val interfaces = try {
        NetworkInterface.getNetworkInterfaces()?.toList().orEmpty()
    } catch (_: SocketException) {
        return emptyList()
    } catch (_: SecurityException) {
        return emptyList()
    }
    return interfaces.flatMap { network ->
        runCatching {
            if (network.isUp && !network.isLoopback && !network.isPointToPoint) {
                pairingAddresses(network.name, network.inetAddresses.toList())
            } else {
                emptyList()
            }
        }.getOrDefault(emptyList())
    }.distinct()
}

internal fun pairingAddresses(interfaceName: String, addresses: List<InetAddress>): List<String> {
    // Cellular and VPN interfaces can also have private IPv4 addresses.
    val localPrefixes = listOf("wlan", "swlan", "wifi", "ap", "softap", "br_", "eth")
    if (localPrefixes.none { interfaceName.startsWith(it) }) return emptyList()
    return addresses.filterIsInstance<Inet4Address>()
        .filter { it.isSiteLocalAddress }
        .mapNotNull { it.hostAddress }
}
