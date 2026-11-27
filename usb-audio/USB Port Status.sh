#!/bin/bash
# USB Port Status: read-only snapshot of what the Brick reports about its USB-C port, to find a reliable
# "a host (phone/computer) is connected" signal. The UDC state alone stayed "configured" after unplugging.
# Log: roms/tools/usb-audio-log.txt (appended).

LOG=/userdata/roms/tools/usb-audio-log.txt
exec >> "$LOG" 2>&1 </dev/null
printf '\n########## USB PORT STATUS %s ##########\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"

echo "--- udc ---"
for d in /sys/class/udc/*; do echo "$d: state=$(cat "$d/state" 2>/dev/null) speed=$(cat "$d/current_speed" 2>/dev/null)"; done

echo "--- usbc0 (otg role) ---"
for f in /sys/devices/platform/soc/usbc0/*; do
    [ -f "$f" ] && [ -r "$f" ] && echo "$(basename "$f")=$(timeout 2 head -c 100 "$f" 2>/dev/null | tr '\n' ' ')"
done

echo "--- power supplies ---"
for d in /sys/class/power_supply/*; do
    printf '%s:' "$(basename "$d")"
    for k in type online present status voltage_now current_now usb_type; do
        [ -r "$d/$k" ] && printf ' %s=%s' "$k" "$(cat "$d/$k" 2>/dev/null)"
    done
    echo
done

echo "--- usb devices (host side) ---"
for d in /sys/bus/usb/devices/*; do
    n=$(basename "$d"); case "$n" in *:*) continue ;; esac
    echo "$n: $(cat "$d/manufacturer" 2>/dev/null) $(cat "$d/product" 2>/dev/null) speed=$(cat "$d/speed" 2>/dev/null)"
done

echo "--- gadget ---"
G=/sys/kernel/config/usb_gadget/brickaudio
[ -d "$G" ] && echo "brickaudio UDC=$(cat "$G/UDC" 2>/dev/null)" || echo "no brickaudio gadget"
echo "--- dmesg (last usb/udc lines) ---"
dmesg 2>/dev/null | grep -iE 'udc|usb|vbus|otg|gadget' | tail -n 15
printf '########## USB PORT STATUS END ##########\n'
exit 0
