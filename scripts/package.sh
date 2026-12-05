#!/bin/bash
# Build a drag-and-drop release ZIP (containing roms/ports and roms/tools) for TrimUI Brick / Knulli.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/dist/m8-headless-trimui.zip}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/roms/ports/m8launcher/m8c/conf/m8c" "$TMP/roms/ports/m8launcher/m8c/4.9.191" "$TMP/roms/tools/usb-audio" "$(dirname "$OUT")"

cp "$ROOT/launcher/M8 Launcher.sh"               "$TMP/roms/ports/M8 Launcher.sh"
cp "$ROOT/launcher/M8 + Phone Audio.sh"          "$TMP/roms/ports/M8 + Phone Audio.sh"
cp "$ROOT/launcher/m8launcher.py"                "$TMP/roms/ports/m8launcher/m8launcher.py"
cp "$ROOT/launcher/m8c/m8c.aarch64"              "$TMP/roms/ports/m8launcher/m8c/m8c.aarch64"
cp "$ROOT/launcher/m8c/4.9.191/cdc-acm.ko"       "$TMP/roms/ports/m8launcher/m8c/4.9.191/cdc-acm.ko"
cp "$ROOT/launcher/m8c/conf/m8c/config.ini"      "$TMP/roms/ports/m8launcher/m8c/conf/m8c/config.ini"
cp "$ROOT"/usb-audio/*.sh "$ROOT"/bluetooth/*.sh "$TMP/roms/tools/"
cp "$ROOT"/usb-audio/modules/*                   "$TMP/roms/tools/usb-audio/"

chmod +x "$TMP/roms/ports/"*.sh "$TMP/roms/ports/m8launcher/m8c/m8c.aarch64" "$TMP/roms/tools/"*.sh

rm -f "$OUT"
(cd "$TMP" && zip -qr "$OUT" roms)
echo "Created $OUT"
