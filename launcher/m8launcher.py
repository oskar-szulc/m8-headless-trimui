#!/usr/bin/env python3
"""M8 Launcher for the TrimUI Brick (Knulli).

Live status of the M8 and the USB ports, pick the USB audio mode (runs the USB Audio tools in the
background so the screen never freezes), then start m8c.
Exit code 10 = start the M8 (the shell runs m8c and then starts this app again); anything else = quit.
BRICK_ROOT prefixes every system path (testing on a computer).
"""
import ctypes
import glob
import math
import os
import subprocess
import sys
import threading
import time

import sdl2
import sdl2.sdlttf as ttf

R = os.environ.get("BRICK_ROOT", "")
TOOLS = R + "/userdata/roms/tools"
LOG = TOOLS + "/usb-audio-log.txt"
STATE = TOOLS + "/usb-audio-state.txt"
GADGET = R + "/sys/kernel/config/usb_gadget/brickaudio"
PULSE_SOCK = R + "/var/run/pulse/native"
def find_font():
    env = os.environ.get("M8L_FONT")
    if env:
        return env
    candidates = [
        R + "/userdata/system/.local/share/PortMaster/pylibs/resources/DejaVuSans.ttf",
        R + "/userdata/roms/ports/PortMaster/pylibs/resources/DejaVuSans.ttf",
        R + "/roms/ports/PortMaster/pylibs/resources/DejaVuSans.ttf",
        R + "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        R + "/usr/share/fonts/dejavu/DejaVuSans.ttf",
        R + "/usr/share/fonts/TTF/DejaVuSans.ttf",
    ]
    for path in candidates:
        if os.path.isfile(path):
            return path
    return candidates[0]


FONT = find_font()
START_M8 = 10
LAST_MODE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "last-mode.txt")

MODES = ["off", "in", "out"]
MODE_NAME = {"off": "Off", "in": "USB → M8", "out": "M8 → USB"}
MODE_HELP = {
    "off": "",
    "in": "Sample USB device into M8 (SRC: LINE IN)",
    "out": "Send M8 audio out over USB",
}
TOOL_ON = {"in": "USB Audio IN ON", "out": "USB Audio OUT ON"}
TOOL_OFF = "USB Audio IN OFF"

TEXT = (236, 236, 240)
DIM = (128, 128, 142)
GREEN = (102, 214, 140)
AMBER = (242, 186, 84)
RED = (240, 104, 96)
BG_TOP = (24, 24, 32)
BG_BOT = (12, 12, 16)
CARD = (30, 30, 40)
PILL = (52, 52, 70)
ARROW_BG = (82, 82, 110)


def read(path, limit=8000):
    try:
        with open(path, errors="replace") as f:
            return f.read(limit).strip()
    except OSError:
        return ""


# ---------------- status (cheap sysfs/proc reads, no subprocesses) ----------------

def active_mode():
    if not os.path.isdir(GADGET):
        return "off"
    for line in read(STATE).splitlines():
        if line.startswith("DIRECTION="):
            return line.split("=", 1)[1] or "off"
    return "off"


def usb_plugged():
    """True when something powers the Brick's USB-C port (a phone or a charger: VBUS present).
    The gadget's own state can't tell before USB audio is on, so this is the best check at start.
    No readable power supply = False, so the launcher never restores a mode blindly."""
    return any(read(p) == "1" for p in glob.glob(R + "/sys/class/power_supply/*usb*/online"))


def m8_status():
    audio = any("M8" in line for line in read(R + "/proc/asound/cards").splitlines())
    serial = bool(glob.glob(R + "/dev/ttyACM*"))
    if audio and serial:
        return GREEN, "Connected"
    if serial:
        return AMBER, "No audio"
    if audio:
        return AMBER, "No serial"
    return RED, "Not connected"


def battery_info():
    """Returns (capacity_int_or_None, status_str) from the battery power_supply."""
    for d in glob.glob(R + "/sys/class/power_supply/*"):
        if read(d + "/type").lower() == "battery" or "battery" in os.path.basename(d).lower():
            cap_s = read(d + "/capacity")
            cap = int(cap_s) if cap_s.isdigit() else None
            return cap, read(d + "/status")
    return None, ""


def battery_status():
    cap, st = battery_info()
    if cap is None:
        return None, ""
    if st.lower() == "charging":
        return GREEN, "%d%% · charging" % cap
    if cap <= 15:
        return RED, "%d%%" % cap
    if cap <= 30:
        return AMBER, "%d%%" % cap
    return DIM, "%d%%" % cap


def phone_status(mode):
    plugged = usb_plugged()
    _, bst = battery_info()
    charging = bst.lower() == "charging"
    if mode == "off":
        if not plugged:
            return DIM, "Off"
        return DIM, "Off · charging" if charging else "Off · power"
    # The UDC state stays "configured" after unplugging on this kernel; port power (VBUS from the host) does not.
    if not plugged:
        return AMBER, "Not connected"
    states = [read(p) for p in glob.glob(R + "/sys/class/udc/*/state")]
    st = next((s for s in states if s), "unknown")
    if st == "configured":
        return GREEN, "Connected · charging" if charging else "Connected"
    if st == "not attached":
        return AMBER, "Charging (no data)" if charging else "Power only"
    return AMBER, st.capitalize()


def _pactl(*args):
    if R:
        fake = {"cards": "bt-cards.txt", "sink-inputs": "bt-inputs.txt"}.get(args[-1])
        return read(R + "/var/run/pulse/" + fake, 32000) if fake else ""
    if not os.path.exists(PULSE_SOCK):
        return ""
    try:
        r = subprocess.run(["pactl", "-s", "unix:" + PULSE_SOCK, *args],
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                           timeout=1.5, text=True, errors="replace")
        return r.stdout[:32000] if r.returncode == 0 else ""
    except (OSError, subprocess.SubprocessError):
        return ""


def _trim(text, limit=24):
    return text if len(text) <= limit else text[:limit - 1].rstrip() + "…"


def bt_status():
    """Status of incoming Bluetooth phone audio (A2DP source -> Brick sink) for M8 sampling."""
    bt_states = []
    for p in glob.glob(R + "/sys/class/rfkill/rfkill*"):
        if read(p + "/type") == "bluetooth":
            bt_states.append(read(p + "/state"))
    if bt_states and all(s == "0" for s in bt_states):
        return DIM, "Off"

    cards_out = _pactl("list", "cards")
    if not cards_out:
        return DIM, "Not connected"

    ready, idle = None, None
    name, desc, profile = "", "", ""

    def finish():
        nonlocal ready, idle
        if not name.startswith("bluez_card."):
            return
        label = _trim(desc or "Connected")
        if "audio-gateway" in profile:
            ready = ready or label
        elif profile == "off":
            idle = idle or label

    for line in cards_out.splitlines():
        s = line.strip()
        if s.startswith("Card #"):
            finish()
            name, desc, profile = "", "", ""
        elif s.startswith("Name:"):
            name = s.split(":", 1)[1].strip()
        elif s.startswith("Active Profile:"):
            profile = s.split(":", 1)[1].strip()
        elif s.startswith("device.description = ") or (not desc and s.startswith("device.alias = ")):
            v = s.split("=", 1)[1].strip()
            if len(v) >= 2 and v[0] == '"' and v[-1] == '"':
                desc = v[1:-1]
    finish()

    if ready:
        inputs_out = _pactl("list", "sink-inputs")
        playing = False
        corked, is_bt = True, False
        for line in inputs_out.splitlines():
            s = line.strip()
            if s.startswith("Sink Input #"):
                if is_bt and not corked:
                    playing = True
                corked, is_bt = True, False
            elif s.startswith("Corked:"):
                corked = s.split(":", 1)[1].strip().lower() != "no"
            elif 'node.name = "bluez_input.' in s:
                is_bt = True
        if is_bt and not corked:
            playing = True
        return GREEN, ("%s · playing" % ready) if playing else ready
    if idle:
        return AMBER, "%s (no audio)" % idle
    return DIM, "Not connected"


# ---------------- background USB Audio tool runner ----------------

class Worker:
    def __init__(self):
        self.busy = False
        self.started = 0.0
        self.label = ""
        self.result = None  # (colour, text) of the last action

    def apply(self, mode):
        if self.busy:
            return
        self.busy, self.started, self.result = True, time.time(), None  # a new try clears the old error
        self.label = "Setting %s" % MODE_NAME[mode]
        try:
            with open(LAST_MODE, "w") as f:
                f.write(mode)
        except OSError:
            pass  # not remembering is fine; switching still works
        threading.Thread(target=self._run, args=(mode,), daemon=True).start()

    def _tool(self, name):
        try:
            off = os.path.getsize(LOG)
        except OSError:
            off = 0
        subprocess.run(["bash", "%s/%s.sh" % (TOOLS, name)], stdin=subprocess.DEVNULL,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            with open(LOG, "rb") as f:
                f.seek(off)
                return f.read().decode("utf-8", "replace")
        except OSError:
            return ""

    def _run(self, mode):
        try:
            if read(STATE):
                self._tool(TOOL_OFF)  # IN OFF undoes whichever direction is on
            if mode == "off":
                return
            # success needs no message (the status row and the green option show it); only failures speak
            out = self._tool(TOOL_ON[mode])
            res = [l for l in out.splitlines() if l.startswith("RESULT:")]
            if res and res[-1].startswith("RESULT: USB audio is ON"):
                return
            why = [l[3:] for l in out.splitlines() if l.startswith("!! ")][:2]
            if res and "other direction is active" in res[-1]:
                why = ["other mode active"]
            self.result = (RED, "USB audio error: %s" % (
                " / ".join(why) if why else "check usb-audio-log.txt"))
        finally:
            self.busy = False


class Poller:
    """Status checks in a background thread, so file reads never stall a frame. kick() refreshes now."""

    def __init__(self):
        self._bt = bt_status()
        self._bt_at = time.monotonic()
        self.status = self._read()
        self._wake = threading.Event()
        threading.Thread(target=self._loop, daemon=True).start()

    def _read(self, force_bt=False):
        mode = active_mode()
        now = time.monotonic()
        if force_bt or now - self._bt_at >= 1.5:
            self._bt = bt_status()
            self._bt_at = now
        return mode, m8_status(), phone_status(mode), self._bt, battery_status()

    def _loop(self):
        while True:
            kicked = self._wake.wait(0.5)
            self._wake.clear()
            self.status = self._read(force_bt=kicked)

    def kick(self):
        self._wake.set()


# ---------------- drawing ----------------

def ease(cur, target, dt, speed=14.0):
    """Exponential approach: frame-rate independent, settles smoothly."""
    return target + (cur - target) * math.exp(-speed * dt)


def ease_col(cur, target, dt, speed=10.0):
    return tuple(ease(c, t, dt, speed) for c, t in zip(cur, target))


def settled(a, b, eps=0.5):
    if isinstance(a, tuple):
        return all(abs(x - y) < eps for x, y in zip(a, b))
    return abs(a - b) < eps


def clamp8(v):
    return max(0, min(255, int(v)))


def blit(ren, tex, x, y, w, h, colour=(255, 255, 255), alpha=255):
    """Draw a texture at a sub-pixel position (no 1px snapping while things slide)."""
    sdl2.SDL_SetTextureColorMod(tex, *(clamp8(c) for c in colour))
    sdl2.SDL_SetTextureAlphaMod(tex, clamp8(alpha))
    sdl2.SDL_RenderCopyF(ren, tex, None, sdl2.SDL_FRect(x, y, w, h))


class Text:
    """Text rendered once in white and cached; colour and alpha are applied per draw."""

    def __init__(self, ren, path, size, bold=False):
        self.ren = ren
        self.font = ttf.TTF_OpenFont(path.encode(), size)
        if not self.font:
            raise SystemExit("cannot open font %s: %s" % (path, ttf.TTF_GetError()))
        if bold:
            ttf.TTF_SetFontStyle(self.font, ttf.TTF_STYLE_BOLD)
        self.h = ttf.TTF_FontLineSkip(self.font)
        self.cache = {}

    def tex(self, text, wrap=0):
        key = (text, wrap)
        hit = self.cache.get(key)
        if hit:
            return hit
        if len(self.cache) > 300:  # ponytail: drop-all eviction; texts here are few and repeat
            for t, _, _ in self.cache.values():
                sdl2.SDL_DestroyTexture(t)
            self.cache.clear()
        white = sdl2.SDL_Color(255, 255, 255)
        if wrap:
            surf = ttf.TTF_RenderUTF8_Blended_Wrapped(self.font, text.encode(), white, int(wrap))
        else:
            surf = ttf.TTF_RenderUTF8_Blended(self.font, text.encode(), white)
        if not surf:
            return None
        t = sdl2.SDL_CreateTextureFromSurface(self.ren, surf)
        sdl2.SDL_SetTextureBlendMode(t, sdl2.SDL_BLENDMODE_BLEND)
        hit = self.cache[key] = (t, surf.contents.w, surf.contents.h)
        sdl2.SDL_FreeSurface(surf)
        return hit

    def width(self, text):
        hit = self.tex(text) if text else None
        return hit[1] if hit else 0

    def draw(self, text, x, y, colour=TEXT, alpha=255, wrap=0, align="left"):
        hit = self.tex(text, wrap) if text else None
        if not hit:
            return 0
        t, w, h = hit
        if align == "right":
            x -= w
        elif align == "center":
            x -= w / 2
        blit(self.ren, t, x, y, w, h, colour, alpha)
        return h


def poly(ren, pts, colours):
    """Convex polygon as a triangle fan from its centre. colours: one (r,g,b,a) or one per point."""
    n = len(pts)
    cx = sum(p[0] for p in pts) / n
    cy = sum(p[1] for p in pts) / n
    if not isinstance(colours[0], tuple):
        colours = [colours] * n
    cc = tuple(sum(c[i] for c in colours) / n for i in range(4))
    verts = (sdl2.SDL_Vertex * (n * 3))()
    for i in range(n):
        for j, (p, c) in enumerate((((cx, cy), cc), (pts[i], colours[i]), (pts[(i + 1) % n], colours[(i + 1) % n]))):
            v = verts[i * 3 + j]
            v.position.x, v.position.y = p
            v.color = sdl2.SDL_Color(*(clamp8(k) for k in c))
    sdl2.SDL_RenderGeometry(ren, None, verts, n * 3, None, 0)


def rrect(ren, x, y, w, h, r, colour, alpha=255):
    r = max(1.0, min(r, w / 2, h / 2))
    pts = []
    for cx, cy, a0 in ((x + w - r, y + r, -90), (x + w - r, y + h - r, 0), (x + r, y + h - r, 90), (x + r, y + r, 180)):
        for k in range(7):
            a = math.radians(a0 + 15 * k)
            pts.append((cx + r * math.cos(a), cy + r * math.sin(a)))
    poly(ren, pts, (*colour, alpha))


class Shapes:
    """Rounded rectangles drawn once into textures, then just copied each frame (white, tinted per draw)."""

    def __init__(self, ren):
        self.ren = ren
        self.cache = {}

    def get(self, w, h, r):
        key = (int(w), int(h), int(r))
        t = self.cache.get(key)
        if t is None:
            t = sdl2.SDL_CreateTexture(self.ren, sdl2.SDL_PIXELFORMAT_ARGB8888, sdl2.SDL_TEXTUREACCESS_TARGET, key[0], key[1])
            sdl2.SDL_SetTextureBlendMode(t, sdl2.SDL_BLENDMODE_BLEND)
            sdl2.SDL_SetRenderTarget(self.ren, t)
            sdl2.SDL_SetRenderDrawColor(self.ren, 255, 255, 255, 0)
            sdl2.SDL_RenderClear(self.ren)
            rrect(self.ren, 0, 0, key[0], key[1], r, (255, 255, 255))
            sdl2.SDL_SetRenderTarget(self.ren, None)
            self.cache[key] = t
        return t

    def draw(self, x, y, w, h, r, colour, alpha=255):
        blit(self.ren, self.get(w, h, r), x, y, int(w), int(h), colour, alpha)


# ---------------- main loop ----------------

def main():
    sdl2.SDL_SetHint(b"SDL_RENDER_SCALE_QUALITY", b"1")
    if sdl2.SDL_Init(sdl2.SDL_INIT_VIDEO | sdl2.SDL_INIT_GAMECONTROLLER) != 0:
        raise SystemExit("SDL_Init: %s" % sdl2.SDL_GetError())
    ttf.TTF_Init()
    win = sdl2.SDL_CreateWindow(b"M8 Launcher", sdl2.SDL_WINDOWPOS_UNDEFINED, sdl2.SDL_WINDOWPOS_UNDEFINED,
                                1024, 768, sdl2.SDL_WINDOW_FULLSCREEN_DESKTOP)
    ren = sdl2.SDL_CreateRenderer(win, -1, sdl2.SDL_RENDERER_ACCELERATED | sdl2.SDL_RENDERER_PRESENTVSYNC
                                  | sdl2.SDL_RENDERER_TARGETTEXTURE)
    if not ren:
        ren = sdl2.SDL_CreateRenderer(win, -1, sdl2.SDL_RENDERER_TARGETTEXTURE)
    sdl2.SDL_SetRenderDrawBlendMode(ren, sdl2.SDL_BLENDMODE_BLEND)
    W, H = ctypes.c_int(), ctypes.c_int()
    sdl2.SDL_GetRendererOutputSize(ren, ctypes.byref(W), ctypes.byref(H))
    W, H = W.value, H.value

    title = Text(ren, FONT, H // 15, bold=True)
    txt = Text(ren, FONT, H // 25)
    small = Text(ren, FONT, H // 34)
    glyph = Text(ren, FONT, H // 46, bold=True)
    shapes = Shapes(ren)
    pad = W // 22
    gap = H // 40
    radius = H // 40
    label_w = W // 6
    card_h = int(txt.h * 3 + gap * 3.0)  # status card: M8 + USB + BT rows
    row_h = txt.h + gap
    menu_h = row_h * 2 + small.h * 2 + gap * 2
    dot_r = int(txt.h * 0.2)

    pads = []
    for i in range(sdl2.SDL_NumJoysticks()):
        if sdl2.SDL_IsGameController(i):
            pads.append(sdl2.SDL_GameControllerOpen(i))

    poller = Poller()
    worker = Worker()
    mode = poller.status[0]
    sel = MODES.index(mode) if mode in MODES else 0
    # bring back the last chosen USB audio mode (e.g. after a reboot); if it is already on, it just shows green.
    # A remembered "off" never turns off audio that was switched on elsewhere (e.g. from the Tools menu).
    last = read(LAST_MODE)
    if last in ("in", "out"):
        sel = MODES.index(last)
        if last != mode and usb_plugged():  # only when something is in the USB-C port; else it waits for A
            worker.apply(last)
    row = 1  # start on "Start M8"

    # Static layer (gradient, cards, labels, title, footer) drawn once into a texture.
    def build_bg():
        t = sdl2.SDL_CreateTexture(ren, sdl2.SDL_PIXELFORMAT_ARGB8888, sdl2.SDL_TEXTUREACCESS_TARGET, W, H)
        sdl2.SDL_SetRenderTarget(ren, t)
        poly(ren, [(0, 0), (W, 0), (W, H), (0, H)], [(*BG_TOP, 255), (*BG_TOP, 255), (*BG_BOT, 255), (*BG_BOT, 255)])
        y = pad * 0.8
        title.draw("M8 Launcher", pad, y)
        y += title.h + gap
        rrect(ren, pad / 2, y, W - pad, card_h, radius, CARD)
        ry = y + gap
        for label in ("M8", "USB", "BT"):
            txt.draw(label, pad + txt.h * 0.75, ry, DIM)
            ry += txt.h + gap / 2
        y += card_h + gap
        rrect(ren, pad / 2, y, W - pad, menu_h, radius, CARD)
        fy, fx = H - pad * 0.6 - small.h, pad
        for key, label in (("A", "Select"), ("B", "Quit"), ("← →", "Mode")):
            gw = max(small.h, glyph.width(key) + small.h * 0.6)
            rrect(ren, fx, fy, gw, small.h, small.h / 2, PILL)
            glyph.draw(key, fx + gw / 2, fy + (small.h - glyph.h) / 2, TEXT, align="center")
            fx += gw + small.h * 0.35
            small.draw(label, fx, fy, DIM)
            fx += small.width(label) + small.h * 1.1
        sdl2.SDL_SetRenderTarget(ren, None)
        return t

    bg = build_bg()

    # animated state
    st = poller.status
    dot = {"m8": st[1][0], "phone": st[2][0], "bt": st[3][0]}
    pill_y = None
    opt_x, opt_a = 0.0, 255.0
    nudge = {-1: 0.0, 1: 0.0}  # arrow bump, per side
    msg_a, last_result = 0.0, None
    veil = 255.0  # full-screen fade: 255 = covered, 0 = clear
    closing = None  # exit code once we start fading out
    was_busy = False

    ev = sdl2.SDL_Event()
    prev = time.perf_counter()
    animating = True

    while True:
        frame_start = time.perf_counter()
        dt = min(0.05, frame_start - prev)
        prev = frame_start

        # ---- input: never block while something moves (vsync paces those frames) ----
        acts = []
        got = sdl2.SDL_PollEvent(ctypes.byref(ev)) if (animating or worker.busy) else \
            sdl2.SDL_WaitEventTimeout(ctypes.byref(ev), 100)
        while got:
            t = ev.type
            a = None
            if t == sdl2.SDL_QUIT:
                a = "back"
            elif t == sdl2.SDL_CONTROLLERDEVICEADDED:
                pads.append(sdl2.SDL_GameControllerOpen(ev.cdevice.which))
            elif t == sdl2.SDL_CONTROLLERBUTTONDOWN:
                # Knulli's controller db is Xbox-style: the Brick's A (right) arrives as SDL B, its B as SDL A.
                a = {sdl2.SDL_CONTROLLER_BUTTON_B: "ok", sdl2.SDL_CONTROLLER_BUTTON_A: "back",
                     sdl2.SDL_CONTROLLER_BUTTON_DPAD_UP: "up", sdl2.SDL_CONTROLLER_BUTTON_DPAD_DOWN: "down",
                     sdl2.SDL_CONTROLLER_BUTTON_DPAD_LEFT: "left", sdl2.SDL_CONTROLLER_BUTTON_DPAD_RIGHT: "right",
                     sdl2.SDL_CONTROLLER_BUTTON_START: "start"}.get(ev.cbutton.button)
            elif t == sdl2.SDL_KEYDOWN:
                a = {sdl2.SDLK_RETURN: "ok", sdl2.SDLK_ESCAPE: "back", sdl2.SDLK_UP: "up",
                     sdl2.SDLK_DOWN: "down", sdl2.SDLK_LEFT: "left", sdl2.SDLK_RIGHT: "right",
                     sdl2.SDLK_s: "start"}.get(ev.key.keysym.sym)
            if a:
                acts.append(a)
            got = sdl2.SDL_PollEvent(ctypes.byref(ev))

        mode, (m8c, m8t), (phc, pht), (btc, btt), (batc, batt) = poller.status
        for act in acts:
            if closing is not None:
                break
            if act in ("up", "down"):
                row = (row + (1 if act == "down" else -1)) % 2
            elif act in ("left", "right") and row == 0 and not worker.busy:
                step = 1 if act == "right" else -1
                sel = (sel + step) % len(MODES)
                opt_x, opt_a = step * W / 40, 0.0  # new option slides in from the side it came from
                nudge[step] = W / 110
            elif act == "ok" and row == 0 and not worker.busy and MODES[sel] != mode:
                worker.apply(MODES[sel])
            elif (act == "ok" and row == 1) or act == "start":
                if not worker.busy:
                    closing = START_M8
            elif act == "back":
                if not worker.busy:
                    closing = 0
        if was_busy and not worker.busy:
            poller.kick()  # show the new mode right away
        was_busy = worker.busy

        # ---- animate ----
        targets = {"m8": m8c, "phone": phc, "bt": btc}
        for k in dot:
            dot[k] = ease_col(dot[k], targets[k], dt)
        opt_x = ease(opt_x, 0.0, dt, 16)
        opt_a = ease(opt_a, 255.0, dt, 16)
        for k in nudge:
            nudge[k] = ease(nudge[k], 0.0, dt, 12)
        if worker.result is not last_result:
            last_result, msg_a = worker.result, 0.0
        msg_target = 255.0 if worker.result and not worker.busy else 0.0
        msg_a = ease(msg_a, msg_target, dt, 10)
        veil_target = 255.0 if closing is not None else 0.0
        veil = ease(veil, veil_target, dt, 12 if closing is None else 18)
        if closing is not None and veil > 245:
            break

        # ---- draw ----
        sdl2.SDL_RenderCopy(ren, bg, None, None)

        if batt:
            small.draw(batt, W - pad, pad * 0.8 + (title.h - small.h) / 2, batc, align="right")

        y = pad * 0.8 + title.h + gap
        ry = y + gap
        for key, value in (("m8", m8t), ("phone", pht), ("bt", btt)):
            shapes.draw(pad + txt.h * 0.25 - dot_r, ry + txt.h / 2 - dot_r, dot_r * 2, dot_r * 2, dot_r, dot[key])
            txt.draw(value, pad + label_w, ry, DIM if targets[key] == DIM else TEXT)
            ry += txt.h + gap / 2
        y += card_h + gap

        top = y + gap / 2
        target_pill = top + row * row_h
        pill_y = target_pill if pill_y is None else ease(pill_y, target_pill, dt, 18)
        shapes.draw(pad / 2 + gap / 2, pill_y, W - pad - gap, row_h, radius * 0.7, PILL)

        disabled = 110 if worker.busy else 255
        ty = top + (row_h - txt.h) / 2
        current = MODES[sel] == mode
        txt.draw("USB Audio", pad, ty, TEXT)
        # option selector: round arrow buttons at fixed spots (they don't move with the name's width);
        # the pressed side bumps outward briefly
        ox = pad + W // 4
        btn = int(txt.h * 0.95)
        by = ty + (txt.h - btn) / 2
        slot = max(txt.width(MODE_NAME[m]) for m in MODES) + gap * 2
        arrow_a = 255 if row == 0 and not worker.busy else 120
        for side, bx, sym in ((-1, ox - nudge[-1], "◀"), (1, ox + btn + slot + nudge[1], "▶")):
            shapes.draw(bx, by, btn, btn, btn / 2, ARROW_BG, arrow_a)
            small.draw(sym, bx + btn / 2 + side * btn * 0.04, by + (btn - small.h) / 2, TEXT, arrow_a, align="center")
        # running mode: green when it works (Off, or a USB device is connected), amber when on but nothing is connected
        opt_col = (GREEN if mode == "off" or phc == GREEN else AMBER) if current else TEXT
        txt.draw(MODE_NAME[MODES[sel]], ox + btn + slot / 2 + opt_x, ty, opt_col, opt_a, align="center")
        if not current and not worker.busy:
            small.draw("A to apply", W - pad, ty + (txt.h - small.h) / 2, AMBER, opt_a, align="right")
        txt.draw("Start M8", pad, ty + row_h, TEXT, disabled)
        small.draw(MODE_HELP[MODES[sel]], pad, top + row_h * 2 + gap / 2, DIM, opt_a, wrap=W - pad * 2)

        now = time.time()
        if worker.busy:
            # indeterminate progress: a segment sliding along the card's bottom edge
            track_y, track_w = y + menu_h - gap * 0.6, W - pad * 2
            sdl2.SDL_SetRenderDrawColor(ren, *PILL, 255)
            sdl2.SDL_RenderFillRectF(ren, sdl2.SDL_FRect(pad, track_y, track_w, 3))
            seg = track_w * 0.25
            sx = pad + (track_w + seg) * ((now - worker.started) * 0.7 % 1.0) - seg
            x0, x1 = max(pad, sx), min(pad + track_w, sx + seg)
            if x1 > x0:
                sdl2.SDL_SetRenderDrawColor(ren, *AMBER, 255)
                sdl2.SDL_RenderFillRectF(ren, sdl2.SDL_FRect(x0, track_y, x1 - x0, 3))
        y += menu_h + gap

        if worker.busy:
            small.draw("%s…" % worker.label, pad, y, AMBER)
            small.draw("%ds" % (now - worker.started), W - pad, y, AMBER, align="right")
        elif worker.result:
            small.draw(worker.result[1], pad, y, worker.result[0], msg_a, wrap=W - pad * 2)

        if veil > 0.5:
            sdl2.SDL_SetRenderDrawColor(ren, *BG_BOT, clamp8(veil))
            sdl2.SDL_RenderFillRect(ren, None)
        sdl2.SDL_RenderPresent(ren)

        animating = not (settled(opt_x, 0) and settled(opt_a, 255) and settled(pill_y, target_pill)
                         and settled(nudge[-1], 0) and settled(nudge[1], 0)
                         and settled(veil, veil_target) and settled(msg_a, msg_target)
                         and all(settled(dot[k], targets[k]) for k in dot))
        if animating or worker.busy:
            # if vsync is not available, cap at ~60 fps instead of spinning
            spare = 1 / 60 - (time.perf_counter() - frame_start)
            if spare > 0:
                time.sleep(spare)

    for p in pads:
        if p:
            sdl2.SDL_GameControllerClose(p)
    sdl2.SDL_DestroyRenderer(ren)
    sdl2.SDL_DestroyWindow(win)
    ttf.TTF_Quit()
    sdl2.SDL_Quit()
    return closing


if __name__ == "__main__":
    sys.exit(main())
