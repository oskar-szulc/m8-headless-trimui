# Render the launcher offscreen, save frames as BMP, then press Escape. argv: app_dir out_dir
import ctypes, os, sys
sys.path.insert(0, sys.argv[1])
import sdl2
import m8launcher as m

n = [0]
real_present = sdl2.SDL_RenderPresent


def key(sym):
    e = sdl2.SDL_Event()
    e.type = sdl2.SDL_KEYDOWN
    e.key.keysym.sym = sym
    sdl2.SDL_PushEvent(ctypes.byref(e))


def present(r):
    n[0] += 1
    if n[0] in (40, 44, 80):
        W, H = ctypes.c_int(), ctypes.c_int()
        sdl2.SDL_GetRendererOutputSize(r, ctypes.byref(W), ctypes.byref(H))
        s = sdl2.SDL_CreateRGBSurfaceWithFormat(0, W.value, H.value, 24, sdl2.SDL_PIXELFORMAT_RGB24)
        sdl2.SDL_RenderReadPixels(r, None, sdl2.SDL_PIXELFORMAT_RGB24, s.contents.pixels, s.contents.pitch)
        sdl2.SDL_SaveBMP(s, os.path.join(sys.argv[2], "shot%d.bmp" % n[0]).encode())
    real_present(r)
    if n[0] == 41:
        key(sdl2.SDLK_UP)
    if n[0] == 42:
        key(sdl2.SDLK_RIGHT)
    if n[0] == 81:
        key(sdl2.SDLK_ESCAPE)


m.sdl2.SDL_RenderPresent = present
print("exit code", m.main())
