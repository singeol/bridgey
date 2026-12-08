# USB internet sharing from Android to macOS

The user enables **USB tethering** on Android and connects the phone by cable.
Bridgey's planned macOS driver presents the phone to the system as an Ethernet
adapter. Applications can then use the phone's internet connection through
macOS networking.

## What works on hardware

On 2026-12-06 a Samsung phone on macOS 27.0.1 exposed USB profile
`04e8:6864` with RNDIS control and data interfaces. The Mac had no Ethernet
interface associated with that phone. The standalone probe opened both USB
interfaces, initialized RNDIS, sent DHCPDISCOVER over USB bulk OUT and
received a matching DHCPOFFER over USB bulk IN. It released both interfaces
after the exchange. This verified the USB link through DHCP discovery.
On 2026-12-08 the developer harness connected this same RNDIS profile to a
temporary macOS Ethernet pair. The system DHCP client received an ACK from
the phone. A socket bound to that interface resolved `example.com` using
the DNS server supplied by the phone. A TLS-verified HTTPS request bound to
the same interface returned HTTP 200 from the leased address. The bridge
counted 35 outbound frames and 17 inbound frames in that run. Both temporary
interfaces were removed afterward. System-wide default-route selection,
unplug/reconnect and other phone profiles remain unverified.

## Test the Ethernet framing

The probe uses [a shared RNDIS packet codec](../macos/USB/rndis-packet.h) to
wrap outbound Ethernet frames and read inbound frames, including multiple
padded messages in one USB transfer. The codec can be tested without a phone:

```sh
cc -std=c17 -Wall -Wextra -Werror macos/Tests/USB/rndis-packet-test.c -o /tmp/bridgey-rndis-packet-test
/tmp/bridgey-rndis-packet-test
```

## Reproduce the exchange

With the phone connected and USB tethering enabled, run the following from the
repository root. The developer tool requires a C compiler, pkg-config and
libusb 1.0. It targets the observed Samsung USB profile. Disconnect any other
phone with the same profile to select a single device.

```sh
cc -std=c17 -Wall -Wextra -Werror macos/Tools/rndis-dhcp-probe.c macos/Tools/rndis-usb.c \
  $(pkg-config --cflags --libs libusb-1.0) -o /tmp/bridgey-rndis-probe
/tmp/bridgey-rndis-probe
```

Success ends with `Received matching DHCPOFFER over USB. No lease requested.`
The probe uses only the modem interfaces. Wi-Fi can stay connected throughout.

## Test internet access through the cable

This developer test uses macOS `feth`, libpcap and libusb. The invoking user
needs read/write access to a BPF device (for example via the `access_bpf`
group). With a single supported Samsung connected and USB tethering on:

```sh
cc -std=c17 -Wall -Wextra -Werror macos/Tools/rndis-ethernet.c macos/Tools/rndis-usb.c \
  $(pkg-config --cflags --libs libusb-1.0) -lpcap -lresolv -o /tmp/bridgey-rndis-ethernet
macos/Tools/test-usb-internet.sh --gui /tmp/bridgey-rndis-ethernet
```

The `--gui` option requests approval in a macOS dialog. Omit it to authorize
with `sudo` in a terminal. The privileged helper creates the temporary Ethernet
pair, enables DHCP and destroys the pair at exit or timeout. The packet bridge,
DNS query and HTTPS request run under your normal account. Wi-Fi can stay
connected. The test contacts `https://example.com/` and prints the HTTP status
and the actual local and remote addresses.

## Native driver

The [native Ethernet service](../macos/USB/DriverKit/BridgeyEthernet.cpp) uses
NetworkingDriverKit packet queues and the [USBDriverKit transport](../macos/USB/DriverKit/RNDISLink.cpp).
It matches the control interface of Samsung `04e8:6864` and finds the data
interface on the same device. The native driver and the libusb harness share
their session negotiation and Ethernet framing.

Build the experimental, unsigned Apple Silicon extension with full Xcode:

```sh
macos/USB/DriverKit/build.sh /tmp/bridgey-driver
```

The result is `/tmp/bridgey-driver/BridgeyEthernet.dext`. The app and release
packages do not currently embed it. Loading a test build on macOS requires
a signed containing app and matching DriverKit, USB transport and networking
entitlements. The hardware result above used the libusb backend. Repeat the
DHCP, scoped DNS and HTTPS checks on the native interface, then test physical
unplug, tethering off/on and route selection with Wi-Fi and VPNs.

[Apple networking drivers](https://developer.apple.com/documentation/networkingdriverkit) ·
[DriverKit entitlements](https://developer.apple.com/documentation/driverkit/requesting-entitlements-for-driverkit-development) ·
[RNDIS packet format](https://learn.microsoft.com/en-us/windows-hardware/drivers/network/remote-ndis-packet-msg) ·
[RNDIS USB mapping](https://learn.microsoft.com/en-us/windows-hardware/drivers/network/remote-ndis-to-usb-mapping)
