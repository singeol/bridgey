#!/bin/sh
# Use sudo from a terminal, or --gui for a single macOS authorization dialog.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin

if [ "${1:-}" = --interfaces ]; then
    [ "$#" = 5 ] && [ "$(id -u)" = 0 ] || exit 2
    mac=$2; client=$3; peer=$4; work=$5
    echo "$mac" | grep -Eq '^([0-9a-f]{2}:){5}[0-9a-f]{2}$' || exit 2
    for interface in "$client" "$peer"; do
        echo "$interface" | grep -Eq '^feth[0-9]{1,5}$' || exit 2
    done
    have_client=0; have_peer=0
    cleanup_interfaces() {
        if [ "$have_client" = 1 ]; then ifconfig "$client" destroy || true; fi
        if [ "$have_peer" = 1 ]; then ifconfig "$peer" destroy || true; fi
    }
    trap cleanup_interfaces EXIT
    trap 'exit 1' HUP INT TERM
    ifconfig "$client" create
    have_client=1
    ifconfig "$peer" create
    have_peer=1
    ifconfig "$client" ether "$mac"
    ifconfig "$client" peer "$peer"
    ifconfig "$peer" up
    ifconfig "$client" up
    # Start DHCP once the unprivileged packet pump is ready. Remove the pair
    # on timeout even if the caller is killed before signalling completion.
    for _ in $(jot 90); do
        [ ! -e "$work/done" ] || exit 0
        if [ -e "$work/pump" ]; then break; fi
        sleep 1
    done
    [ -e "$work/pump" ] || exit 1
    ipconfig set "$client" DHCP
    for _ in $(jot 90); do
        [ ! -e "$work/done" ] || exit 0
        sleep 1
    done
    exit 1
fi

gui=0
if [ "${1:-}" = --gui ]; then gui=1; shift; fi
if [ "$#" != 1 ] || [ "$(id -u)" = 0 ]; then
    echo "Usage (as your normal user): $0 [--gui] /path/to/rndis-ethernet" >&2
    exit 2
fi
binary=$1
mac=$("$binary" --mac)
work=$(mktemp -d "${TMPDIR:-/tmp}/bridgey-usb.XXXXXX")
admin=''; pump=''
cleanup() {
    touch "$work/done"
    if [ -n "$pump" ]; then kill -TERM "$pump" 2>/dev/null || true; wait "$pump" || true; fi
    if [ -n "$admin" ]; then wait "$admin" || cat "$work/setup.log" >&2; fi
    rm -f "$work/done" "$work/pump" "$work/setup.sh" "$work/setup.log"
    rmdir "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
cp "$0" "$work/setup.sh"
unit=0
while ifconfig "feth$unit" >/dev/null 2>&1 || ifconfig "feth$((unit + 1))" >/dev/null 2>&1; do
    unit=$((unit + 2))
done
client=feth$unit; peer=feth$((unit + 1))
if [ "$gui" = 1 ]; then
    osascript - "$work/setup.sh" "$mac" "$client" "$peer" "$work" >"$work/setup.log" 2>&1 <<'APPLESCRIPT' &
on run args
    set cmd to "/bin/sh " & quoted form of item 1 of args & " --interfaces"
    repeat with v in rest of args
        set cmd to cmd & " " & quoted form of (v as text)
    end repeat
    do shell script cmd with administrator privileges with prompt "Bridgey: temporary Ethernet interfaces for the Samsung USB internet test"
end run
APPLESCRIPT
else
    sudo -v
    sudo -n /bin/sh "$work/setup.sh" --interfaces "$mac" "$client" "$peer" "$work" >"$work/setup.log" 2>&1 &
fi
admin=$!
for _ in $(jot 90); do
    kill -0 "$admin" || exit 1
    if ifconfig "$client" 2>/dev/null | grep -q "peer: $peer$"; then break; fi
    sleep 1
done
ifconfig "$client" | grep -q "peer: $peer$" || exit 1
echo "Testing $client through $peer and the Samsung USB modem."
"$binary" "$peer" &
pump=$!
touch "$work/pump"
lease=''
for _ in $(jot 35); do
    kill -0 "$pump" || { echo "USB bridge stopped." >&2; exit 1; }
    if ipconfig getpacket "$client" 2>/dev/null | grep -q 'ACK'; then
        lease=$(ipconfig getifaddr "$client") && break
    fi
    sleep 1
done
[ -n "$lease" ] || { echo "Timed out waiting for a DHCP ACK." >&2; exit 1; }
router=$(ipconfig getoption "$client" router | tr ' ,' '\n' | head -1)
dns=$(ipconfig getoption "$client" domain_name_server | tr ' ,' '\n' | head -1)
echo "DHCP ACK on $client: address $lease, gateway $router, DNS $dns."
"$binary" --check "$client" "$lease" "$dns"
