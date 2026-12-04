#!/bin/bash
# M8 Launcher: live M8 / USB status, pick the phone audio mode, start the M8.
# The app is m8launcher/m8launcher.py (Python + SDL from PortMaster). Exit code 10 = start the M8: m8c runs via
# "M8 + Phone Audio.sh", then the app comes back. USB audio stays as chosen after quitting; the app remembers the
# choice (m8launcher/last-mode.txt) and turns it back on at the next launch if needed (e.g. after a reboot).
# App errors go to m8launcher/log.txt.

XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
controlfolder="$XDG_DATA_HOME/PortMaster"
[ -d "$controlfolder" ] || controlfolder="/userdata/roms/ports/PortMaster"
[ -d "$controlfolder" ] || controlfolder="/roms/ports/PortMaster"
source "$controlfolder/control.txt"
get_controls

PORTS=/userdata/roms/ports
APPDIR="$PORTS/m8launcher"

export PYTHONPATH="$controlfolder/exlibs" PYSDL2_DLL_PATH=/usr/lib
[ -z "$M8L_FONT" ] && [ -f "$controlfolder/pylibs/resources/DejaVuSans.ttf" ] \
    && export M8L_FONT="$controlfolder/pylibs/resources/DejaVuSans.ttf"
while true; do
    python3 "$APPDIR/m8launcher.py" > "$APPDIR/log.txt" 2>&1
    [ $? = 10 ] || break
    bash "$PORTS/M8 + Phone Audio.sh"
done
exit 0
