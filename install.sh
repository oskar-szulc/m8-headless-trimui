#!/bin/bash
# Install m8-headless-trimui onto a TrimUI Brick (Knulli) via SMB share or mounted SD card.
# Usage: ./install.sh [/path/to/SHARE]
#
# Uses `cat` instead of `cp`: `cp` over macOS SMB tries to copy extended attributes and can leave empty files.
set -euo pipefail

cd "$(dirname "$0")"

find_target() {
    if [ "${1:-}" != "" ]; then
        printf '%s\n' "$1"
        return 0
    fi
    for candidate in \
        /Volumes/share \
        /Volumes/SHARE \
        "/run/media/${USER:-}/SHARE" \
        "/media/${USER:-}/SHARE" \
        /mnt/share \
        /mnt/SHARE; do
        if [ -d "$candidate/roms" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

TARGET="$(find_target "${1:-}" || true)"
if [ -z "$TARGET" ]; then
    echo "Could not find a mounted TrimUI Brick SHARE partition or SMB share." >&2
    echo "Mount the Brick's SMB share (smb://<brick-ip>/share) or insert the SD card, then run:" >&2
    echo "  ./install.sh /path/to/share" >&2
    exit 1
fi

if [ -d "$TARGET/roms" ]; then
    ROMS="$TARGET/roms"
elif [ "$(basename "$TARGET")" = "roms" ] && [ -d "$TARGET" ]; then
    ROMS="$TARGET"
else
    echo "Expected a 'roms' directory inside '$TARGET'." >&2
    exit 1
fi

echo "Installing to $ROMS ..."

# Unchanged files are skipped. Over macOS SMB, rewriting a binary (.ko, .aarch64) can leave an open handle
# on the Brick until the share is remounted ("Text file busy").
CHANGED=0
BIN_CHANGED=0
put() {
    local src="$1" dst="$2"
    if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
        return 0
    fi
    mkdir -p "$(dirname "$dst")"
    cat "$src" > "$dst"
    case "$src" in
        *.sh|*.aarch64) chmod +x "$dst" 2>/dev/null || true ;;
    esac
    case "$src" in
        *.ko|*.aarch64) BIN_CHANGED=1 ;;
    esac
    CHANGED=$((CHANGED + 1))
    echo "  $src -> $dst"
}

put "launcher/M8 Launcher.sh"      "$ROMS/ports/M8 Launcher.sh"
put "launcher/M8 + Phone Audio.sh" "$ROMS/ports/M8 + Phone Audio.sh"
put "launcher/m8launcher.py"       "$ROMS/ports/m8launcher/m8launcher.py"
put "launcher/m8c/m8c.aarch64"     "$ROMS/ports/m8launcher/m8c/m8c.aarch64"
put "launcher/m8c/4.9.191/cdc-acm.ko" "$ROMS/ports/m8launcher/m8c/4.9.191/cdc-acm.ko"

# Preserve existing m8c config so custom button mappings made on the Brick are kept.
CFG="$ROMS/ports/m8launcher/m8c/conf/m8c/config.ini"
if [ ! -e "$CFG" ]; then
    put "launcher/m8c/conf/m8c/config.ini" "$CFG"
fi

for f in usb-audio/*.sh bluetooth/*.sh; do
    put "$f" "$ROMS/tools/$(basename "$f")"
done
for f in usb-audio/modules/*; do
    put "$f" "$ROMS/tools/usb-audio/$(basename "$f")"
done

if [ "$CHANGED" -eq 0 ]; then
    echo "Already up to date."
else
    echo "Installed $CHANGED file(s)."
fi

if [ "$BIN_CHANGED" -eq 1 ] && [ "$(uname -s)" = "Darwin" ]; then
    echo ""
    echo "Note: a binary (.ko / m8c.aarch64) was updated. If you installed over macOS SMB, unmount the share"
    echo "before launching on the Brick so the Brick doesn't report 'Text file busy':"
    echo "  diskutil unmount \"$TARGET\""
fi

echo ""
echo "Next step on the Brick: press Start -> Game Settings -> Update Gamelists,"
echo "then open Ports -> M8 Launcher."
