package dev.bridgey.core.discovery

import java.net.InetAddress
import org.junit.Assert.assertEquals
import org.junit.Test

class PhoneAddressesTest {
    @Test fun includesHotspotAndLanAddresses() {
        val privateIps = listOf("10.2.3.4", "172.20.10.1", "192.168.43.1")
        val addresses = privateIps.map { InetAddress.getByName(it) }
        for (name in listOf("wlan0", "swlan0", "ap0", "softap0", "ap_br_wlan2", "eth0")) {
            assertEquals(name, privateIps, pairingAddresses(name, addresses))
        }
    }

    @Test fun excludesCellularTunnelsAndNonPrivateAddresses() {
        val local = listOf(InetAddress.getByName("10.0.0.1"))
        for (name in listOf("rmnet_data0", "ccmni0", "tun0", "lo", "p2p0")) {
            assertEquals(name, emptyList<String>(), pairingAddresses(name, local))
        }
        val invalid = listOf("127.0.0.1", "169.254.1.1", "192.0.2.1", "172.32.0.1", "fe80::1")
        assertEquals(emptyList<String>(), pairingAddresses("wlan0", invalid.map { InetAddress.getByName(it) }))
    }
}
