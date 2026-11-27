#!/bin/bash
# Copy the repo to the Brick's SMB share (default /Volumes/share = the Brick's /userdata).
# Uses cat, not cp: cp over SMB tries to copy macOS metadata and can leave empty files.
set -e
SHARE="${1:-/Volumes/share}"
ROMS="$SHARE/roms"
cd "$(dirname "$0")"
[ -d "$ROMS" ] || { echo "Brick share not mounted at $SHARE"; exit 1; }

# Unchanged files are skipped. This matters for binaries (.ko modules, m8c): writing one over SMB leaves it open on
# the Brick (the Mac's SMB client keeps the handle), and insmod / running it then fails with "Text file busy"
# until the share is remounted.
put() {
    if cmp -s "$1" "$2"; then return; fi
    mkdir -p "$(dirname "$2")"; cat "$1" > "$2"; echo "  $1 -> $2"
    case "$1" in *.ko|*.aarch64) BIN_CHANGED=1 ;; esac
}
BIN_CHANGED=0

put "launcher/M8 Launcher.sh"      "$ROMS/ports/M8 Launcher.sh"
put "launcher/M8 + Phone Audio.sh" "$ROMS/ports/M8 + Phone Audio.sh"
put "launcher/m8launcher.py"       "$ROMS/ports/m8launcher/m8launcher.py"
put "launcher/m8c/m8c.aarch64"     "$ROMS/ports/m8launcher/m8c/m8c.aarch64"
# m8c's config is only installed when missing, so button changes made on the Brick are kept.
CFG="$ROMS/ports/m8launcher/m8c/conf/m8c/config.ini"
[ -e "$CFG" ] || put "launcher/m8c/conf/m8c/config.ini" "$CFG"
for f in usb-audio/*.sh bluetooth/*.sh; do put "$f" "$ROMS/tools/$(basename "$f")"; done
for f in usb-audio/modules/*; do put "$f" "$ROMS/tools/usb-audio/$(basename "$f")"; done
if [ "$BIN_CHANGED" = 1 ]; then
    echo "A binary changed: remount the share before you use it on the Brick, or it fails with 'Text file busy':"
    echo "  diskutil unmount $SHARE && open smb://guest@<brick-ip>/share"
fi
