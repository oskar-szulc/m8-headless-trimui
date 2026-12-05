# m8-headless-trimui

Run **Dirtywave M8 Headless** (`m8c`) on a **TrimUI Brick** running **Knulli**, with a dedicated launcher UI and **phone / computer audio sampling and recording** over **USB-C** and **Bluetooth**.

<p align="center">
  <img src="docs/launcher-screenshot.png" alt="M8 Launcher running on TrimUI Brick showing M8 connected, USB connected, and USB → M8 mode active" width="512">
</p>

## Features

- **M8 Launcher UI (`Ports → M8 Launcher`)**: Shows live connection status for the M8 (Teensy) and the Brick's USB-C port, switches USB audio modes in the background without freezing the screen, remembers your last USB audio mode across reboots, and returns to the launcher when you exit `m8c`.
- **Bundled `m8c`**: Ships with the `aarch64` build of [`m8c`](https://github.com/laamaa/m8c) and a ready-to-use TrimUI Brick controller config — no need to install the separate PortMaster `m8c` port.
- **USB-C Audio Sampling (`USB → M8`)**: Turns the Brick's bottom USB-C port into a class-compliant USB audio interface (UAC2 gadget) so you can sample straight from a phone, tablet, or laptop into the M8. Audio is piped safely (`arecord | pacat`) only while a host is attached, so silent or unplugged hosts never stall M8 audio.
- **USB-C Audio Output (`M8 → USB`)**: Sends M8 audio out the Brick's bottom USB-C port to record on a phone or computer while keeping the Brick speaker playing.
- **Bluetooth Phone Sampling**: Pair a phone once (`Tools → BT Pair Phone`) and stream wireless audio straight into the M8 whenever `m8c` is running; audio automatically returns to the Brick speaker when you exit.
- **Automatic MIDI Routing**: Connects any attached ALSA MIDI devices bidirectionally to the M8 when `m8c` starts.

## Requirements

- **TrimUI Brick** running **Knulli** (Linux kernel `4.9.191`).
  > **Kernel note:** The bundled kernel modules (`cdc-acm.ko` for the M8 serial display and `usb_f_uac2*.ko` for USB-C audio) are compiled for kernel `4.9.191`. If your Knulli build uses a different kernel, check `roms/tools/usb-audio-log.txt` or `dmesg`.
- **PortMaster** installed on Knulli (provides `pysdl2`, controller mappings, and `DejaVuSans.ttf`).
- **Teensy 4.1** flashed with [Dirtywave M8 Headless Firmware](https://github.com/Dirtywave/M8HeadlessFirmware).
- **Knulli USB Mode set to Off** before using USB Audio: on the Brick, set **Device Settings → USB Mode → Off** so Knulli's built-in USB gadget does not conflict with USB Audio.

### Port Wiring

| TrimUI Brick Port | Connect |
|---|---|
| **Top USB-C** (Host) | Teensy 4.1 (M8 Headless) via USB-C to micro-USB data cable/adapter (or USB hub) |
| **Bottom USB-C** (OTG) | Phone, iPad, or computer (for `USB → M8` sampling or `M8 → USB` recording) |

## Installation

### Option 1: Release ZIP (Easiest — Windows, macOS, Linux)

1. Download **`m8-headless-trimui.zip`** from the [Releases](../../releases) page.
2. Access your Brick's `SHARE` partition:
   - **SD card:** Insert the Knulli SD card into your computer and open the `SHARE` partition.
   - **Over Wi-Fi (SMB):** Connect to `\\KNULLI\share` (Windows) or `smb://<brick-ip>/share` as Guest (macOS Finder → Go → Connect to Server).
3. Extract the `roms/` folder from the ZIP into the root of `SHARE`, merging with the existing `roms/ports/` and `roms/tools/` folders.
   - *Upgrading?* Skip overwriting `roms/ports/m8launcher/m8c/conf/m8c/config.ini` if you customized your button mapping.
4. Eject/unmount the SD card or SMB share.
5. On the Brick, press **Start → Game Settings → Update Gamelists**.
6. Launch **Ports → M8 Launcher**.

### Option 2: Install Script (macOS / Linux)

Clone the repository, mount the Brick's SMB share (or SD card), and run `./install.sh`:

```sh
git clone https://github.com/oskar-szulc/m8-headless-trimui.git
cd m8-headless-trimui
./install.sh
```

`install.sh` auto-detects common mount points (`/Volumes/share`, `/Volumes/SHARE`, `/run/media/$USER/SHARE`, `/media/$USER/SHARE`) or accepts an explicit path:

```sh
./install.sh /path/to/SHARE
```

It skips unchanged files, preserves any existing `m8c` `config.ini`, and writes files in a way that avoids macOS SMB metadata issues. If a binary (`.ko` or `m8c.aarch64`) was updated over macOS SMB, unmount the share before launching on the Brick so Knulli doesn't report `Text file busy`.

Finally, on the Brick, press **Start → Game Settings → Update Gamelists** and launch **Ports → M8 Launcher**.

## Usage

### M8 Launcher

| Button | Action |
|---|---|
| **D-Pad Up / Down** | Switch between `USB audio` and `Start M8` |
| **D-Pad Left / Right** | Cycle USB audio mode (`Off`, `USB → M8`, `M8 → USB`) |
| **A** | Apply selected USB audio mode, or start M8 |
| **Start** | Start M8 immediately |
| **B** | Quit launcher |

The status card at the top updates live for both the **M8** (`connected`, `connected, no audio`, `connected, no screen`, `not connected`) and the **USB** port (`off`, `connected`, `not connected`, `power only (charger?)`).

### Default `m8c` Controls

| TrimUI Brick | M8 |
|---|---|
| **D-Pad** | Up / Down / Left / Right |
| **B** | Shift |
| **A** | Play |
| **Y** | Option |
| **X** | Edit |
| **Menu** | Quit (returns to M8 Launcher) |

You can customize the button layout in `/userdata/roms/ports/m8launcher/m8c/conf/m8c/config.ini`.

### Sampling USB Audio on the M8 (`USB → M8`)

1. In **M8 Launcher**, set USB audio to **USB → M8** and press **A**.
2. Plug your phone, iPad, or computer into the Brick's **bottom USB-C port** and turn up the source device's volume (it controls the level sent to the M8).
3. Select **Start M8**.
4. In the M8 sampler, pick the recording source:
   - **`SRC: LINE IN`** — **Use this.** On headless M8, USB audio arrives as Line In: the level meter moves and it records only the external device.
   - **`SRC: USB`** — Monitors the signal so you can hear it, but shows no levels and records nothing.
   - **`SRC: ALL`** — Records the external device together with any M8 playback.

### Recording M8 Audio over USB (`M8 → USB`)

1. In **M8 Launcher**, set USB audio to **M8 → USB** and press **A**.
2. Plug your phone or computer into the Brick's **bottom USB-C port** and select the Brick's USB audio device as your input in your recording app.
3. Select **Start M8**. The Brick speaker continues playing while audio is sent over USB.

### Sampling Bluetooth Audio from a Phone

1. **Pair once:** On the Brick, run **Tools → BT Pair Phone**. This opens a 90-second pairing window (the Brick appears as `M8-Brick` / `sun50iw10`). Select it on your phone — it is automatically trusted and reconnects on its own next time.
2. On your phone, select the Brick as the audio output (e.g., iOS Control Center → audio output).
3. Start the M8 from **M8 Launcher** and play audio on your phone. While `m8c` runs, the wrapper moves every Bluetooth phone stream (`bluez_input.*`) onto the M8's USB input (checking every 2 seconds so pausing/resuming is picked up automatically).
4. Sample on the M8 with **`SRC: LINE IN`**, just like USB.
5. When `m8c` exits, Bluetooth audio automatically moves back to the Brick speaker.

## Configuration & Troubleshooting

### USB Audio Settings

Edit `/userdata/roms/tools/usb-audio/settings.txt` on the Brick to tune USB audio behavior:

- `rate=48000` — Sample rate (`48000`, `96000`, or `44100`).
- `gain=100` — Output gain percent (`100`–`150`) for `M8 → USB` if recordings are quiet.
- `in_sync=adaptive` — `adaptive` (default) or `async` UAC2 capture endpoint.
- `debug=0` — Set to `1` for verbose 40-second diagnostic capture during USB Audio ON.

### Diagnostic Tools & Logs

Built-in read-only tools under Knulli's **Tools** menu:

- **USB Audio Status** → writes a full status report and verdict to `roms/tools/usb-audio-log.txt`
- **USB Port Status** → snapshots UDC, OTG role, and USB power supply to `roms/tools/usb-audio-log.txt`
- **BT Audio Status** → writes Bluetooth / PipeWire status to `roms/tools/bt-audio-log.txt`

Log files on the Brick (`/userdata/roms/...`):

| Log | Contents |
|---|---|
| `roms/ports/m8launcher/log.txt` | M8 Launcher UI errors |
| `roms/ports/m8launcher/m8c/log.txt` | `m8c` output |
| `roms/tools/usb-audio-log.txt` | USB audio tools, `M8 + Phone Audio.sh` wrapper, and Bluetooth stream routing |
| `roms/tools/bt-audio-log.txt` | Bluetooth pairing and `BT Audio Status` reports |

### Common Issues

- **"Knulli USB Mode is ... Set USB Mode to Off"**: Disable Knulli's USB Mode under **Device Settings → USB Mode** before switching USB Audio on.
- **"Text file busy" after installing over macOS SMB**: Unmount the SMB share on your Mac (`diskutil unmount /Volumes/share`) before launching on the Brick.
- **No sound / silent recording when sampling**: Turn up your phone's volume and make sure the M8 sampler is set to **`SRC: LINE IN`**.
- **"connected, no screen" in M8 Launcher**: The Brick sees the M8's USB audio device, but `/dev/ttyACM0` (USB serial) is missing. Make sure `roms/ports/m8launcher/m8c/4.9.191/cdc-acm.ko` is installed and that your Knulli kernel is `4.9.191` (`M8 Launcher.sh` loads it automatically on launch).
- **USB Audio refuses to load**: Check `roms/tools/usb-audio-log.txt` to verify your Knulli kernel is `4.9.191`.

## Repository Layout

| Repository | On the Brick (`/userdata/roms/...`) |
|---|---|
| `launcher/M8 Launcher.sh` | `ports/M8 Launcher.sh` |
| `launcher/M8 + Phone Audio.sh` | `ports/M8 + Phone Audio.sh` |
| `launcher/m8launcher.py` | `ports/m8launcher/m8launcher.py` |
| `launcher/m8c/m8c.aarch64` | `ports/m8launcher/m8c/m8c.aarch64` |
| `launcher/m8c/4.9.191/cdc-acm.ko` | `ports/m8launcher/m8c/4.9.191/cdc-acm.ko` |
| `launcher/m8c/conf/m8c/config.ini` | `ports/m8launcher/m8c/conf/m8c/config.ini` (installed only when missing) |
| `usb-audio/*.sh` | `tools/*.sh` |
| `usb-audio/modules/*` | `tools/usb-audio/*` |
| `bluetooth/*.sh` | `tools/*.sh` |
| `install.sh` / `deploy.sh` | Host installer (macOS / Linux) |
| `scripts/package.sh` | Builds the drag-and-drop `dist/m8-headless-trimui.zip` archive |
| `launcher/shot_test.py` | Offscreen macOS render check (not deployed) |

## Development

### Render check on macOS

Renders `m8launcher.py` offscreen against an empty fake root and saves frames 40, 44, and 80 to `shots/`:

```sh
mkdir -p shots fakeroot
SDL_VIDEODRIVER=dummy BRICK_ROOT=$PWD/fakeroot M8L_FONT=/path/to/DejaVuSans.ttf \
  uv run --no-project --with pysdl2 --with pysdl2-dll python launcher/shot_test.py launcher shots
```

### Building a release ZIP

```sh
./scripts/package.sh
```

Outputs `dist/m8-headless-trimui.zip`.

## Credits & License

- Launcher, wrapper, Bluetooth tools, and install scripts are licensed under the [MIT License](LICENSE).
- Bundles [`m8c`](https://github.com/laamaa/m8c) by laamaa (MIT License; `aarch64` build from the PortMaster `m8c` port).
- Bundles Linux kernel modules compiled for the TrimUI Brick `4.9.191` kernel (GPL-2.0): `cdc-acm.ko` (USB CDC-ACM serial driver for the M8 display, from the PortMaster `m8c` port) and `usb_f_uac2*.ko` (UAC2 USB audio gadget drivers).
- Built for [Knulli](https://knulli.org/) and [PortMaster](https://portmaster.games/).
