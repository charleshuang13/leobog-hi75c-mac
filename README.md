# leobog-mac

Control the lighting of a **LEOBOG Hi75C Pro** keyboard from macOS — wired USB or 2.4 GHz dongle.

The official driver (LEOBOG ONE, `OemDrv.exe`) is a Windows-only MFC application.
This project replaces it with a small Python CLI that talks to the keyboard over
USB HID vendor commands, discovered by USB capture + protocol notes from other
open-source projects (see Credits) and verified on real hardware on macOS.

## Requirements

- macOS (Intel or Apple Silicon)
- Python 3.9+ (no third-party packages needed — `ctypes` only)
- `libusb`: `brew install libusb`

## Install / run

```sh
git clone <this repo> && cd leobog-mac
chmod +x leobog.py
./leobog.py info
```

No install step; `leobog.py` is a single self-contained file.

## Usage

```
leobog.py info                   # connection type, model, current effect / brightness (wired)
leobog.py effects                # list affect ids
leobog.py effect <id|name>       # set lighting effect            (wired only)
leobog.py color <RRGGBB|#RRGGBB|R,G,B>   # solid colour         (wired: fixed_on + palette; wireless: 0x88 frame)
leobog.py brightness <0-9>       # brightness of current effect   (wired only)
leobog.py perkey --all RRGGBB    # paint every LED one colour     (wired, switches to Self-define)
leobog.py off                    # lighting off
```

Effect names: `fixed_on, breathe, rainbow, flash_away, raindrops, rainbow_wheel,
ripples_shining, stars_twinkle, shadow_disappear, retro_snake, neon_stream,
reaction, sine_wave, retinue_scanning, rotating_windmill, colorful_waterfall,
blossoming, rotating_storm, self_define, off` (ids 1..20).

### Wired vs 2.4 GHz — what works where

| Feature | Wired `258A:010C` | 2.4G dongle `3554:FA09` |
|---|---|---|
| Read model / config | ✅ feature report `0x06` | ❌ no config channel |
| Set effect / brightness | ✅ config block write | ❌ (switch it with the keyboard's Fn keys, or once over USB) |
| Solid colour | ✅ palette write (effect `fixed_on`) | ✅ `0x88` frame — **only while the keyboard is in Self-define mode** |
| Per-key RGB | ✅ `0x08` frame (Self-define mode) | ⚠️ only solid fill is decoded so far |
| Bluetooth | ❌ no vendor channel at all | ❌ |

> **Wireless gotcha:** the dongle silently ignores `0x88` RGB frames unless the
> keyboard is in **Self-define** mode (effect 19). Set it once over USB
> (`./leobog.py effect self_define`), then wireless painting works.

### macOS gotchas (why libusb, not IOHID)

On macOS the IOHID layer answers "success" to `IOHIDDeviceSetReport` on the
vendor interface but the report never reaches the device, and
`IOHIDDeviceGetReport(feature 0x06)` is answered with a USB **STALL**
(`0xE0005000`). Every vendor command in this project therefore goes through raw
libusb control transfers (`SET_REPORT` / `GET_REPORT`). Details in
[`PROTOCOL.md`](PROTOCOL.md).

## Protocol in one page

See [`PROTOCOL.md`](PROTOCOL.md) for everything verified so far (packet
headers, commands, LED map caveats, wireless frame). Quick version:

- **Wired** — HID feature report `0x06`, 520 bytes: `[0]=06 [1]=cmd [2..3]=00 00
  [4..5]=01 00 [6..7]=len LE` + data (blocks end with `5A A5`).
  - `0x82` read 6 → model (`A3` = Hi75C Pro)
  - `0x84` / `0x04` read/write 128-byte config block — **effect id lives at
    payload offset 10**, brightness for effect `e` at `64 + 2*e`
  - `0x8A` / `0x0A` read/write 512-byte colour palette (fixed-on colour at data offset 29–31)
  - `0x08` write 378 bytes — per-LED RGB, **interleaved** R,G,B × 126 LEDs
    (90 LEDs present, indices 0..89); only rendered in Self-define mode
- **2.4 GHz dongle** — HID output report `0x13`, 20 bytes, checksum =
  `sum(bytes[0..18]) & 0xFF` at byte 19:
  `13 88 01 00 23 R G B 00…` paints every LED one colour. Frames must be
  repeated (the keyboard drops single frames — the CLI sends a burst of 30).

## Not implemented (yet)

- Per-key LED index map (which index is which key) and per-key JSON profiles
- Key remapping, macros, Fn layers, knob, firmware update
- Wireless per-key streaming (`0x88` with `0x10|len` chunked groups) — not decoded
- Battery query (`0x4A`) — the Hi75C Pro dongle does not answer it

## Credits

Protocol knowledge comes from these open-source projects and a fair bit of
poking at the hardware:

- [Zetsukae/leobog-hi75c-pro-patch](https://github.com/Zetsukae/leobog-hi75c-pro-patch) — wired feature-0x06 notes
- [khaivn1996/Hi75CProArtemisNativeRGB](https://github.com/khaivn1996/Hi75CProArtemisNativeRGB) — model query / per-LED frame layout
- [x0sman/better-hi75c-pro-driver](https://github.com/x0sman/better-hi75c-pro-driver) — 2.4 GHz `0x88` protocol
- [free-soldier28/Aula-Manager](https://github.com/free-soldier28/Aula-Manager) — related Sinowealth/AULA family notes

Not affiliated with or endorsed by LEOBOG. Use at your own risk.

## License

MIT — see [LICENSE](LICENSE).
