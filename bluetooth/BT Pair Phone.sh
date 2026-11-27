#!/bin/bash
# BT Pair Phone: make the Brick visible as "M8-Brick" for 90 s so a phone can pair with it and use it as a
# Bluetooth speaker (the phone's audio then shows up as a bluez_input source on the Brick, for the M8).
# Accepts pairing without a PIN ("just works") and trusts every newly paired device, so it reconnects later
# without questions. Afterwards: discoverable and pairable off again.
# Log: roms/tools/bt-audio-log.txt (appended).

LOG=/userdata/roms/tools/bt-audio-log.txt
PULSE="unix:/var/run/pulse/native"
SECS=90
NAME="M8-Brick"  # one word: bluetoothctl system-alias takes only the first word
exec >> "$LOG" 2>&1 </dev/null
printf '\n########## BT PAIR %s ##########\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"

before=$(timeout 5 bluetoothctl devices | awk '/^Device/ {print $2}')

# One bluetoothctl session holds the pairing agent for the whole window. The "yes" lines answer any
# authorization prompt the agent shows; when there is no prompt bluetoothctl ignores them.
{
    echo "agent NoInputNoOutput"
    echo "default-agent"
    echo "system-alias $NAME"
    echo "pairable on"
    echo "discoverable on"
    i=0
    while [ $i -lt $SECS ]; do sleep 1; echo "yes"; i=$((i + 1)); done
    echo "discoverable off"
    echo "pairable off"
    echo "quit"
} | timeout $((SECS + 15)) bluetoothctl &
AGENT=$!

# Trust newly paired devices while the window is open (trusted = later connections need no authorization).
i=0
while [ $i -lt $SECS ] && kill -0 $AGENT 2>/dev/null; do
    sleep 2; i=$((i + 2))
    for mac in $(timeout 5 bluetoothctl devices | awk '/^Device/ {print $2}'); do
        info=$(timeout 5 bluetoothctl info "$mac")
        if echo "$info" | grep -q 'Paired: yes' && echo "$info" | grep -q 'Trusted: no'; then
            timeout 5 bluetoothctl trust "$mac"
            echo "trusted $mac ($(echo "$info" | sed -n 's/^\s*Name: //p'))"
        fi
    done
done
wait $AGENT

printf '\n--- result ---\n'
for mac in $(timeout 5 bluetoothctl devices | awk '/^Device/ {print $2}'); do
    echo "$before" | grep -qx "$mac" && new="" || new=" (new)"
    timeout 5 bluetoothctl info "$mac" | grep -E 'Name|Paired|Trusted|Connected' | tr '\n' ' '
    echo " $mac$new"
done
echo "bluetooth sources (bluez_input = phone audio):"
timeout 5 pactl -s "$PULSE" list short sources | grep -i bluez || echo "  none (phone not connected as audio yet)"
printf '########## BT PAIR END ##########\n'
exit 0
