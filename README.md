# m8-headless-trimui

M8 headless on a TrimUI Brick running Knulli: a launcher app (live M8/USB status, USB audio mode, start m8c)
and the USB audio gadget tools it drives.

## Layout

| Repo | On the Brick (`/userdata/roms/...`) |
|---|---|
| `launcher/M8 Launcher.sh` | `ports/M8 Launcher.sh` |
| `launcher/m8launcher.py` | `ports/m8launcher/m8launcher.py` |
| `launcher/M8 + Phone Audio.sh` | `ports/M8 + Phone Audio.sh` |
| `launcher/m8c/m8c.aarch64` | `ports/m8launcher/m8c/m8c.aarch64` |
| `launcher/m8c/conf/m8c/config.ini` | `ports/m8launcher/m8c/conf/m8c/config.ini` (installed only when missing) |
| `usb-audio/USB Audio *.sh` | `tools/USB Audio *.sh` |
| `usb-audio/modules/*` | `tools/usb-audio/*` |
| `launcher/shot_test.py` | not deployed (Mac render check) |

- `M8 Launcher.sh` runs `m8launcher.py` (Python and SDL2, using PortMaster's pysdl2). Exit code 10 starts m8c
  through `M8 + Phone Audio.sh`, then the launcher comes back.
- m8c is bundled (the build from the PortMaster m8c port, Nov 2024), so the separate m8c port is not needed.
  PortMaster itself is still needed (pysdl2, controller setup).
- `USB Audio *.sh` set up the Brick's USB-C port as a USB audio device (UAC2 gadget), using the kernel modules
  in `usb-audio/modules/`. Every run logs to `roms/tools/usb-audio-log.txt` on the Brick.
  Local change: the board check also accepts `sun50iw10`, because this Knulli build reports the chip name.

## Sampling USB audio on the headless M8

With **USB → M8** on, the phone's audio reaches the M8 (`M8 + Phone Audio.sh` loops the gadget input into the M8's
USB audio input at 100%). On the headless M8, the sampler handles it like this:

- **SRC: LINE IN** — use this. The USB audio arrives as line in (the headless M8 has no physical line input):
  the meter moves and it records only the phone.
- **SRC: USB** monitors it (you hear it), but shows no levels and records nothing.
- **SRC: ALL** also records it, but together with any M8 playback.

Also turn the phone's volume up: the phone sets the level it sends.

## Deploy

Mount the Brick's SMB share at `/Volumes/share` (Finder: `smb://<brick-ip>/share`, as guest), then:

```sh
./deploy.sh
```

The launcher shows up in Ports after Start → Game Settings → Update Gamelists.

## Render check on a Mac

Renders the launcher off-screen against an empty fake root and saves screenshots (frames 40, 44 and 80) to `shots/`:

```sh
mkdir -p shots fakeroot
SDL_VIDEODRIVER=dummy BRICK_ROOT=$PWD/fakeroot M8L_FONT=/path/to/DejaVuSans.ttf \
  uv run --no-project --with pysdl2 --with pysdl2-dll python launcher/shot_test.py launcher shots
```
