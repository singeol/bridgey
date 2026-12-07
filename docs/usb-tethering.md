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
Internet access, DNS and system routing still need end-to-end testing.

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
cc -std=c17 -Wall -Wextra -Werror macos/Tools/rndis-dhcp-probe.c \
  $(pkg-config --cflags --libs libusb-1.0) -o /tmp/bridgey-rndis-probe
/tmp/bridgey-rndis-probe
```

Success ends with `Received matching DHCPOFFER over USB. No lease requested.`
The probe uses only the modem interfaces. Wi-Fi can stay connected throughout.

## Next milestone

Prototype a macOS Ethernet driver with USBDriverKit and NetworkingDriverKit.
Acceptance requires a macOS interface associated with the phone, a DHCP
lease, working DNS and a successful external HTTPS request bound to that
interface. Unplugging or disabling tethering should remove the interface and
allow macOS to use the other available network paths. Distribution of this
driver requires the appropriate Apple DriverKit entitlements.
[Apple networking drivers](https://developer.apple.com/documentation/networkingdriverkit) ·
[DriverKit entitlements](https://developer.apple.com/documentation/driverkit/requesting-entitlements-for-driverkit-development) ·
[RNDIS packet format](https://learn.microsoft.com/en-us/windows-hardware/drivers/network/remote-ndis-packet-msg) ·
[RNDIS USB mapping](https://learn.microsoft.com/en-us/windows-hardware/drivers/network/remote-ndis-to-usb-mapping)
