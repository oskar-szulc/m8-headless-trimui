#!/bin/bash
# BT Audio Status: read-only report of the Brick's Bluetooth audio setup, for getting phone audio into the M8 over
# Bluetooth (phone -> Brick as A2DP sink -> M8). Changes nothing. Every command has a timeout.
# Log: roms/tools/bt-audio-log.txt (appended).

LOG=/userdata/roms/tools/bt-audio-log.txt
PULSE="unix:/var/run/pulse/native"
T="timeout 5"
exec >> "$LOG" 2>&1 </dev/null

sec() { printf '\n--- %s ---\n' "$*"; }
printf '\n########## BT STATUS %s ##########\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"

sec "versions"
$T bluetoothd -v; $T pipewire --version | head -n 3; $T wireplumber --version | head -n 3; uname -r

sec "bluetooth main.conf (mode, name, class, discoverable)"
grep -iE '^[# ]*(ControllerMode|Name|Class|Discoverable|DiscoverableTimeout|AutoEnable|JustWorksRepairing)' /etc/bluetooth/main.conf

sec "rfkill / controller"
$T rfkill list 2>&1 | head -n 20
$T bluetoothctl show

sec "paired devices"
$T bluetoothctl devices Paired 2>/dev/null || $T bluetoothctl paired-devices
for mac in $($T bluetoothctl devices | awk '/^Device/ {print $2}'); do
    sec "device $mac"
    $T bluetoothctl info "$mac" | grep -iE 'Name|Alias|Class|Icon|Paired|Trusted|Connected|UUID'
done

sec "pipewire: bluetooth cards, sources, sinks"
$T pactl -s "$PULSE" list short cards
$T pactl -s "$PULSE" list short sources
$T pactl -s "$PULSE" list short sinks
$T pactl -s "$PULSE" list cards | grep -iE '^Card|Name: bluez|Active Profile|a2dp|hfp|hsp|headset|sink|source' | head -n 60

sec "bluetooth card in full (profiles, ports)"
$T pactl -s "$PULSE" list cards | awk '/^Card #/{p=0} /Name: bluez_card/{p=1} p' | head -n 80

sec "bluetooth transports and endpoints (an A2DP transport = audio is flowing)"
$T bluetoothctl transport.list 2>&1 | head -n 20
$T bluetoothctl endpoint.list 2>&1 | head -n 20

sec "wpctl status"
$T wpctl status 2>&1 | head -n 80

sec "wireplumber bluetooth roles (a2dp_sink = the Brick can RECEIVE audio)"
grep -rhiE 'roles|a2dp|hfp_ag|hsp_ag|bap' /usr/share/wireplumber/bluetooth.lua.d /usr/share/wireplumber/wireplumber.conf.d \
    /usr/share/wireplumber/wireplumber.conf /etc/wireplumber 2>/dev/null | grep -v '^\s*--\s*$' | head -n 40
ls /usr/share/wireplumber /etc/wireplumber 2>&1

sec "processes"
ps 2>/dev/null | grep -iE 'bluetoothd|pipewire|wireplumber|pulse' | grep -v grep

printf '########## BT STATUS END ##########\n'
exit 0
