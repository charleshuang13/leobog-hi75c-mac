#!/usr/bin/env python3
"""leobog - control LEOBOG Hi75C Pro keyboard lighting on macOS.

Supports wired (258a:010c) and 2.4G dongle (3554:fa09) connections.
Uses libusb control transfers directly (macOS IOHID stalls / drops these
vendor reports - see PROTOCOL.md).

Requires: libusb (brew install libusb).
"""

import argparse
import ctypes
import ctypes.util
import sys
import time

# ---------------------------------------------------------------- constants

VID_WIRED, PID_WIRED = 0x258A, 0x010C
VID_DONGLE, PID_DONGLE = 0x3554, 0xFA09

REPORT_ID_FEATURE = 0x06   # wired, 520-byte feature report
REPORT_ID_WIRELESS = 0x13  # dongle, 20-byte output report
MODEL_ID_HI75C_PRO = 0xA3

EFFECTS = {
    1: "fixed_on", 2: "breathe", 3: "rainbow", 4: "flash_away",
    5: "raindrops", 6: "rainbow_wheel", 7: "ripples_shining",
    8: "stars_twinkle", 9: "shadow_disappear", 10: "retro_snake",
    11: "neon_stream", 12: "reaction", 13: "sine_wave",
    14: "retinue_scanning", 15: "rotating_windmill", 16: "colorful_waterfall",
    17: "blossoming", 18: "rotating_storm", 19: "self_define", 20: "off",
}
EFFECT_BY_NAME = {v: k for k, v in EFFECTS.items()}

CFG_LEN = 128
CFG_EFFECT_OFFSET = 10        # lighting effect id
CFG_EFFECT_PARAMS = 64        # per-effect params: 2 bytes each, effect e at 64 + 2*(e-1)
#                                byte 0 = brightness 0..9, byte 1 = (speed<<4)|colour-mode
PALETTE_LEN = 512
PALETTE_MAIN_COLOR = 21       # colour #1 of group 1 (the "fixed on" colour), RGB at 21..23
PERKEY_LEN = 378              # 126 LEDs * RGB, interleaved
PERKEY_LEDS = 90              # LEDs actually present on Hi75C Pro (index 0..89)

# ---------------------------------------------------------------- libusb

def _load_libusb():
    for path in ("/opt/homebrew/lib/libusb-1.0.dylib",
                 "/usr/local/lib/libusb-1.0.dylib",
                 ctypes.util.find_library("usb-1.0")):
        if not path:
            continue
        try:
            return ctypes.CDLL(path)
        except OSError:
            continue
    raise RuntimeError("libusb not found (brew install libusb)")


_libusb = _load_libusb()
_libusb.libusb_init.argtypes = [ctypes.POINTER(ctypes.c_void_p)]
_libusb.libusb_init.restype = ctypes.c_int
_libusb.libusb_free_device_list.argtypes = [ctypes.POINTER(ctypes.c_void_p), ctypes.c_int]
_libusb.libusb_open.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p)]
_libusb.libusb_open.restype = ctypes.c_int
_libusb.libusb_close.argtypes = [ctypes.c_void_p]
_libusb.libusb_control_transfer.argtypes = [
    ctypes.c_void_p, ctypes.c_uint8, ctypes.c_uint8, ctypes.c_uint16,
    ctypes.c_uint16, ctypes.c_void_p, ctypes.c_uint16, ctypes.c_uint,
]
_libusb.libusb_control_transfer.restype = ctypes.c_int


class UsbDeviceDescriptor(ctypes.Structure):
    _fields_ = [
        ("bLength", ctypes.c_uint8), ("bDescriptorType", ctypes.c_uint8),
        ("bcdUSB", ctypes.c_uint16), ("bDeviceClass", ctypes.c_uint8),
        ("bDeviceSubClass", ctypes.c_uint8), ("bDeviceProtocol", ctypes.c_uint8),
        ("bMaxPacketSize0", ctypes.c_uint8), ("idVendor", ctypes.c_uint16),
        ("idProduct", ctypes.c_uint16), ("bcdDevice", ctypes.c_uint16),
        ("iManufacturer", ctypes.c_uint8), ("iProduct", ctypes.c_uint8),
        ("iSerialNumber", ctypes.c_uint8), ("bNumConfigurations", ctypes.c_uint8),
    ]


_libusb.libusb_open_device_with_vid_pid.argtypes = [
    ctypes.c_void_p, ctypes.c_uint16, ctypes.c_uint16]
_libusb.libusb_open_device_with_vid_pid.restype = ctypes.c_void_p

_ctx = ctypes.c_void_p()
if _libusb.libusb_init(ctypes.byref(_ctx)) != 0:
    raise RuntimeError("libusb_init failed")


def _open_vid_pid(vid, pid):
    """Return an opened libusb device handle, or None."""
    h = _libusb.libusb_open_device_with_vid_pid(_ctx, vid, pid)
    if not h:
        return None
    return ctypes.c_void_p(h)


def _ctrl(handle, bm_request_type, b_request, w_value, w_index, data, timeout_ms=1500):
    """Raw USB control transfer; returns (rc, data_out_bytes)."""
    buf = ctypes.create_string_buffer(bytes(data), max(len(data), 1))
    n = _libusb.libusb_control_transfer(handle, bm_request_type, b_request, w_value,
                                        w_index, buf, len(data), timeout_ms)
    return n, buf.raw[:max(n, 0)]


# ---------------------------------------------------------------- wired

class Wired:
    def __init__(self, handle):
        self.h = handle

    def _set_feature(self, payload_519):
        assert len(payload_519) == 519
        return _ctrl(self.h, 0x21, 0x09, 0x0306, 1, bytes([REPORT_ID_FEATURE]) + bytes(payload_519))[0]

    def _get_feature(self, length=520):
        rc, raw = _ctrl(self.h, 0xA1, 0x01, 0x0306, 1, b"\0" * length)
        if rc < 0:
            raise IOError("GET_REPORT failed (%d)" % rc)
        return raw

    @staticmethod
    def _pack(cmd, data):
        payload = bytearray(519)
        payload[0] = cmd
        payload[3] = 0x01
        payload[5] = len(data) & 0xFF
        payload[6] = (len(data) >> 8) & 0xFF
        payload[7:7 + len(data)] = data
        return payload

    def request(self, cmd, data=b"", read_len=0):
        rc = self._set_feature(self._pack(cmd, data))
        if rc < 0:
            raise IOError("SET_REPORT failed (%d)" % rc)
        time.sleep(0.03)
        if read_len:
            return self._get_feature(read_len)
        return b""

    def read(self, cmd, length, sub=0):
        """Read command: header declares the requested length, then GET_REPORT."""
        payload = self._pack(cmd, b"")
        payload[1] = sub
        payload[5] = length & 0xFF
        payload[6] = (length >> 8) & 0xFF
        rc = self._set_feature(payload)
        if rc < 0:
            raise IOError("SET_REPORT failed (%d)" % rc)
        time.sleep(0.03)
        return self._get_feature(520)

    def write(self, cmd, data):
        self.request(cmd, data, read_len=0)

    def model(self):
        r = self.read(0x82, 6, sub=1)
        return r[13] if len(r) > 13 else None

    def get_config(self):
        r = self.read(0x84, 520)
        return bytearray(r[8:8 + CFG_LEN])

    def set_config(self, cfg):
        assert len(cfg) == CFG_LEN
        self.write(0x04, bytes(cfg))

    def get_palette(self):
        r = self.read(0x8A, 520)
        return bytearray(r[8:8 + PALETTE_LEN])

    def set_palette(self, pal):
        assert len(pal) == PALETTE_LEN
        self.write(0x0A, bytes(pal))

    def set_perkey(self, colors):
        """colors: list of 90 (r,g,b) tuples (rest padded)."""
        data = bytearray(PERKEY_LEN)
        for i, (r, g, b) in enumerate(colors[:PERKEY_LEDS]):
            data[i * 3:i * 3 + 3] = bytes((r, g, b))
        data[PERKEY_LEN - 2:PERKEY_LEN] = b"\x5A\xA5"
        # the keyboard drops single frames - send a few
        for _ in range(3):
            self.write(0x08, bytes(data))
            time.sleep(0.15)

    def enter_self_define(self):
        cfg = self.get_config()
        if cfg[CFG_EFFECT_OFFSET] != EFFECT_BY_NAME["self_define"]:
            cfg[CFG_EFFECT_OFFSET] = EFFECT_BY_NAME["self_define"]
            self.set_config(cfg)
            time.sleep(0.1)
        return cfg


# ---------------------------------------------------------------- wireless

class Wireless:
    def __init__(self, handle):
        self.h = handle

    def send(self, frame20):
        assert len(frame20) == 20 and frame20[0] == REPORT_ID_WIRELESS
        rc, _ = _ctrl(self.h, 0x21, 0x09, 0x0213, 1, bytes(frame20))
        if rc < 0:
            raise IOError("wireless SET_REPORT failed (%d)" % rc)

    @staticmethod
    def _frame(cmd, total, index, mode_len, payload):
        f = bytearray(20)
        f[0] = REPORT_ID_WIRELESS
        f[1] = cmd
        f[2] = total
        f[3] = index
        f[4] = mode_len
        f[5:5 + len(payload)] = bytes(payload)
        f[19] = sum(f[0:19]) & 0xFF
        return f

    def solid(self, r, g, b):
        f = self._frame(0x88, 1, 0, 0x23, [r, g, b])
        for _ in range(30):
            self.send(f)
            time.sleep(0.06)


# ---------------------------------------------------------------- helpers

def parse_color(text):
    t = text.strip().lstrip("#")
    if len(t) == 6:
        return int(t[0:2], 16), int(t[2:4], 16), int(t[4:6], 16)
    parts = t.split(",")
    if len(parts) == 3:
        return tuple(int(p) for p in parts)
    raise argparse.ArgumentTypeError("color must be RRGGBB, #RRGGBB or R,G,B")


def open_device():
    h = _open_vid_pid(VID_WIRED, PID_WIRED)
    if h:
        return "wired", Wired(h)
    h = _open_vid_pid(VID_DONGLE, PID_DONGLE)
    if h:
        return "wireless", Wireless(h)
    raise SystemExit("no LEOBOG Hi75C Pro device found (wired 258a:010c or dongle 3554:fa09)")


def effect_name(effect_id):
    return EFFECTS.get(effect_id, "unknown(%d)" % effect_id)


# ---------------------------------------------------------------- commands

def cmd_info(args):
    kind, dev = open_device()
    print("connection : %s" % kind)
    if kind == "wired":
        model = dev.model()
        c = dev.get_config()
        eid = c[CFG_EFFECT_OFFSET]
        brightness = c[CFG_EFFECT_PARAMS + 2 * (eid - 1)]
        print("model       : %s (0x%02X)" % ("Hi75C Pro" if model == MODEL_ID_HI75C_PRO else "unknown", model or 0))
        print("effect      : %d %s" % (eid, effect_name(eid)))
        print("brightness  : %d" % brightness)
    else:
        print("model       : (wireless link; config readable only when wired)")
        print("note        : wireless RGB frames only work while the keyboard is in")
        print("              Self-define mode (effect 19). Switch it over USB first.")


def cmd_effects(args):
    for eid in sorted(EFFECTS):
        print("%2d %s" % (eid, EFFECTS[eid]))


def cmd_effect(args):
    kind, dev = open_device()
    if kind != "wired":
        raise SystemExit("setting an effect id requires the USB cable (wireless has no config channel)")
    if args.effect in EFFECT_BY_NAME:
        eid = EFFECT_BY_NAME[args.effect]
    else:
        eid = int(args.effect)
    cfg = dev.get_config()
    cfg[CFG_EFFECT_OFFSET] = eid
    dev.set_config(cfg)
    print("effect set to %d %s" % (eid, effect_name(eid)))


def cmd_color(args):
    r, g, b = args.color if isinstance(args.color, tuple) else parse_color(args.color)
    kind, dev = open_device()
    if kind == "wired":
        # Wired solid colour: Self-define mode + a per-LED frame.  (The fixed_on
        # effect + palette route does not give a single colour on this firmware.)
        dev.enter_self_define()
        dev.set_perkey([(r, g, b)] * PERKEY_LEDS)
        print("color %02X%02X%02X (wired, Self-define per-LED frame)" % (r, g, b))
    else:
        dev.solid(r, g, b)
        print("color %02X%02X%02X (wireless; keyboard must be in Self-define mode)" % (r, g, b))


def cmd_off(args):
    kind, dev = open_device()
    if kind == "wired":
        cfg = dev.get_config()
        cfg[CFG_EFFECT_OFFSET] = EFFECT_BY_NAME["off"]
        dev.set_config(cfg)
        print("lighting off")
    else:
        dev.solid(0, 0, 0)
        print("wireless: sent black frame (only effective in Self-define mode)")


def cmd_brightness(args):
    kind, dev = open_device()
    if kind != "wired":
        raise SystemExit("brightness needs the USB cable (wireless has no config channel)")
    level = max(0, min(9, args.level))
    cfg = dev.get_config()
    eid = cfg[CFG_EFFECT_OFFSET]
    cfg[CFG_EFFECT_PARAMS + 2 * (eid - 1)] = level
    dev.set_config(cfg)
    print("brightness of effect %d set to %d" % (eid, level))


def cmd_perkey(args):
    kind, dev = open_device()
    if kind != "wired":
        raise SystemExit("per-key painting needs the USB cable (wired 0x08 frame)")
    if args.all is not None:
        r, g, b = parse_color(args.all)
        colors = [(r, g, b)] * PERKEY_LEDS
    else:
        raise SystemExit("use --all RRGGBB for now (per-key maps: coming)")
    dev.enter_self_define()
    dev.set_perkey(colors)
    print("per-key frame sent (Self-define mode)")


# ---------------------------------------------------------------- main

def main(argv=None):
    p = argparse.ArgumentParser(prog="leobog", description="LEOBOG Hi75C Pro lighting control on macOS")
    sub = p.add_subparsers(dest="cmd", required=True)

    sub.add_parser("info", help="connection + device state").set_defaults(func=cmd_info)
    sub.add_parser("effects", help="list effect ids").set_defaults(func=cmd_effects)

    sp = sub.add_parser("effect", help="set lighting effect (wired)")
    sp.add_argument("effect")
    sp.set_defaults(func=cmd_effect)

    sp = sub.add_parser("color", help="solid colour, e.g. ff0000 / #ff0000 / 255,0,0")
    sp.add_argument("color", type=parse_color)
    sp.set_defaults(func=cmd_color)

    sub.add_parser("off", help="turn lighting off").set_defaults(func=cmd_off)

    sp = sub.add_parser("brightness", help="brightness for current effect 0-9 (wired)")
    sp.add_argument("level", type=int)
    sp.set_defaults(func=cmd_brightness)

    sp = sub.add_parser("perkey", help="paint per-LED colours (wired)")
    sp.add_argument("--all", metavar="RRGGBB", help="paint all LEDs one colour")
    sp.set_defaults(func=cmd_perkey)

    args = p.parse_args(argv)
    args.func(args)


if __name__ == "__main__":
    main()
