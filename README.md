# m8-headless-trimui

Dirtywave M8 Headless (`m8c`) launcher for the **TrimUI Brick** (Knulli), with USB-C and Bluetooth audio sampling/recording.

<p align="center">
  <img src="docs/launcher-screenshot.png" alt="M8 Launcher on TrimUI Brick" width="512">
</p>

## Requirements

- **TrimUI Brick** running **Knulli** (kernel `4.9.191` — the bundled `cdc-acm.ko` and `usb_f_uac2*.ko` modules are built for this kernel)
- **PortMaster** installed (provides `pysdl2`, controller mappings, and font)
- **Teensy 4.1** flashed with [M8 Headless Firmware](https://github.com/Dirtywave/M8HeadlessFirmware) plugged into the **top USB-C** port
- **Bottom USB-C** port for your phone, iPad, or computer (set **Device Settings → USB Mode → Off** in Knulli first)

## Install

**Release ZIP (Windows / macOS / Linux):**
1. Download `m8-headless-trimui.zip` from [Releases](../../releases).
2. Extract `roms/` into the root of your Brick's `SHARE` partition (via SD card, `\\KNULLI\share` on Windows, or `smb://<brick-ip>/share` as Guest on macOS).
3. On the Brick: **Start → Game Settings → Update Gamelists**, then open **Ports → M8 Launcher**.

**CLI (macOS / Linux):**
```sh
git clone https://github.com/oskar-szulc/m8-headless-trimui.git
cd m8-headless-trimui
./install.sh            # auto-detects mounted SHARE, or pass /path/to/SHARE
```
`install.sh` skips unchanged files and preserves an existing `m8c` `config.ini`. If a binary (`.ko` / `m8c.aarch64`) was updated over macOS SMB, unmount the share before launching (`diskutil unmount /Volumes/share`) to avoid `Text file busy`.

## Controls

- **Launcher:** `Up/Down` row · `Left/Right` USB mode (`Off`, `USB → M8`, `M8 → USB`) · `A` apply / start · `Start` start M8 · `B` quit
- **`m8c` defaults:** `D-Pad` arrows · `B` Shift · `A` Play · `Y` Option · `X` Edit · `Menu` quit back to launcher (edit in `roms/ports/m8launcher/m8c/conf/m8c/config.ini`)

## Sampling & Recording

- **USB → M8 (sample from phone/computer):** Select `USB → M8` in the launcher (`A`), plug the source into the **bottom USB-C** port with volume turned up, and start M8. In the M8 sampler use **`SRC: LINE IN`** (`SRC: USB` only monitors; `SRC: ALL` mixes with M8 playback).
- **M8 → USB (record M8 to phone/computer):** Select `M8 → USB` (`A`), plug into the **bottom USB-C** port, and pick the Brick USB audio input in your recording app.
- **Bluetooth phone → M8:** Run **Tools → BT Pair Phone** once (90 s window, shows as `M8-Brick` / `sun50iw10`, auto-trusted), select it as your phone's audio output, and start M8. Phone audio routes into the M8 (`SRC: LINE IN`) while `m8c` runs and returns to the Brick speaker on exit.
- **MIDI:** Any attached ALSA MIDI devices (via a USB hub on the top port) connect bidirectionally to the M8 when `m8c` starts.

### Routing & Limitations

- **USB-C audio is one direction at a time:** `USB → M8` and `M8 → USB` are mutually exclusive (separate single-direction UAC2 gadget modules on the bottom USB-C port). Switching modes in the launcher automatically disables the previous one.
- **Bluetooth works alongside either USB mode:**
  - `Bluetooth → M8` + `USB → M8`: both mix into the M8's `SRC: LINE IN`.
  - `Bluetooth → M8` + `M8 → USB`: sample from a phone over Bluetooth while recording the M8 over USB-C.
- **Monitoring output:** M8 playback always routes to Knulli's default sink (Brick speaker or 3.5 mm headphones). `M8 → USB` taps that output's monitor, so local playback continues while recording over USB.
- **Brick mic:** Never routed to the M8.
- **Bottom USB-C & charging:** Knulli's **USB Mode** must be **Off** while USB audio is used. A plain wall charger on the bottom port shows `Charging (no data)` / `Power only` and won't trigger the USB audio feed.

## Troubleshooting

- **Settings:** `roms/tools/usb-audio/settings.txt` (`rate=48000`, `gain=100` for `M8 → USB`, `in_sync=adaptive`, `debug=0`).
- **Diagnostics (`Tools` menu):** `USB Audio Status`, `USB Port Status`, and `BT Audio Status`.
- **Logs:** `roms/tools/usb-audio-log.txt`, `roms/tools/bt-audio-log.txt`, `roms/ports/m8launcher/log.txt`, `roms/ports/m8launcher/m8c/log.txt`.
- **Silent USB sampling:** Turn up the phone's volume and use **`SRC: LINE IN`**.
- **USB Audio won't enable:** Set Knulli **Device Settings → USB Mode → Off** and verify kernel `4.9.191` in `usb-audio-log.txt`.

## License

- Launcher, wrapper, and tooling scripts: [MIT](LICENSE)
- Bundled [`m8c`](https://github.com/laamaa/m8c) (`aarch64` build from PortMaster): MIT
- Bundled `4.9.191` kernel modules (`cdc-acm.ko`, `usb_f_uac2*.ko`): GPL-2.0
