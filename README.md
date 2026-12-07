<p align="center"><img src="docs/images/icon.png" width="128" alt="Strait icon"></p>

<h1 align="center">Strait</h1>

<p align="center">English · <a href="README.zh-CN.md">简体中文</a></p>

<p align="center"><a href="https://github.com/seiry/strait/actions/workflows/build.yml"><img src="https://github.com/seiry/strait/actions/workflows/build.yml/badge.svg" alt="Build"></a></p>

A native macOS menu bar app that moves the pointer between displays by their physical size and
position, not by the pixel grid macOS lays them out on. Pure Swift and SwiftUI, no dependencies.
Runs on macOS 14 or later; on macOS 26 and later the editor and icon use Liquid Glass.

An independent, from-scratch reimplementation of the ideas in
[LittleBigMouse](https://github.com/mgth/LittleBigMouse); see [Acknowledgements](#acknowledgements).

![Layout editor, display page](docs/images/editor-display-en.png)

![Layout editor, crossing page](docs/images/editor-crossing-en.png)

## Features

- **Physical crossing**: displays are placed in millimetres; the pointer leaves one panel and enters
  the next at the same physical height, whatever their resolution or scaling.
- **Bezels**: each display has bezel widths; a diagonal move carries on across the gap at its slope.
- **Blocking**: an edge with no display physically beside it is a wall, even where the macOS
  arrangement would let the pointer through.
- **Corner crossing**: a near miss of a neighbour's corner (configurable, in mm) still crosses.
- **Looping**: leaving the outer edge of the layout re-enters on the far side (horizontal, vertical).
- **Border resistance**: a border lets the pointer through only when it moves toward it at least as
  fast as the speed you set, in mm/s on the panel (averaged over the last 50 ms); a slow approach
  stops at the edge, so things at the edge stay easy to hit. Hold Control to cross at once.
- **Crossing back**: right after a crossing the pointer cannot cross straight back for a moment (0.25 s
  by default), so small moves at a border do not flip it between displays. A held pointer is pulled
  back by under a pixel, so it does not wobble.
- **Viewing distance**: a display further away is scaled to look the same size.
- **Layout editor**: drag displays on a canvas with edge snapping, crossable edges highlighted; size,
  bezels, distance and every crossing option in a glass inspector with sliders and explanations.
  Opening the app again while it runs brings up the editor, for when the menu bar icon is hidden.
- **Match System Arrangement**: sets the macOS arrangement to follow the physical layout, so windows
  dragged across displays land where you expect.
- **Windows feel** (optional, its own tab): the Windows pointer acceleration curve for the mice you
  pick, and Windows-sized wheel steps. See below.
- English and Simplified Chinese; launch at login; enable and disable from the menu bar.

## Windows feel

The Windows Feel tab, with a menu bar toggle for each half, makes a wheel mouse feel the way it does on
Windows. Both halves are off until you turn them on.

- **Pointer**: the "Enhance pointer precision" curve of Windows 11 as audited in `win32kbase.sys` by
  [windows-pointer-linux](https://github.com/junaga/windows-pointer-linux): the default
  `SmoothMouseXCurve` / `SmoothMouseYCurve` knots in Q16 fixed point, scaled by pointer speed / 10 and
  display DPI / 120 (DPI kept within 96 to 480). The speed slider takes the `MouseSensitivity`
  registry value (1 to 20; slider notch n of 11 is 2(n−1), default 10).
- **Applied by macOS itself**: Strait writes the knots into the chosen mice's HID services as a
  pointer acceleration table (`HIDPointerAccelerationTable`, table algorithm, linear scaling off,
  `HIDMouseAcceleration` 1.0). macOS's own HID filter then curves every report on the path the native
  pointer takes: no event tap and no cursor warps. Its table is piecewise linear from the origin and
  extends the last segment, as Windows does, so per report straight moves match Windows exactly
  (measured to within 0.004 points per report). Three small differences remain: macOS measures a
  diagonal report with `hypot`, not `max + min / 2` (about 6 % at 45°); it does not average two
  segments on the report that steps up a segment; and it keeps fractional points instead of whole
  pixels with a remainder.
- **Karabiner**: when Karabiner-Elements modifies a chosen mouse, it grabs the mouse and replays its
  motion through its own virtual pointer, so the table also goes on "Karabiner DriverKit
  VirtualHIDPointing" and applies to every mouse Karabiner modifies.
- **Upkeep**: every half second Strait checks the tables and puts them back when macOS resets a
  device (System Settings, wake, a replugged mouse, a restarted Karabiner). Turning the feature off
  or quitting restores linear scaling and the tracking speed from System Settings. A table cannot be
  removed from a device, only replaced, so with "Pointer acceleration" on in System Settings the
  Windows curve stays until the mouse reconnects. Trackpads are never curved.
- **Display scaling**: "Same size as macOS" models Windows at the same UI size as macOS, so the pointer
  covers the same points on every display; a fixed Windows scaling (100 to 200 %) moves physical pixels
  instead, using the pixels per point of the display under the pointer.
- **Scroll wheel**: Windows has no wheel acceleration; each notch scrolls a fixed number of lines (3 by
  default). Chrome on Windows scrolls 100/3 px per line, Chrome and Safari on macOS 40 points per line
  of `FixedPtDeltaAxis1`, so 3 Windows lines become 2.5 Mac lines: 100 points. Notched wheel events
  are rewritten; continuous ones (trackpad, Magic Mouse) are left alone. An optional, non-Windows
  "speed up quick strokes" adds lines within a fast stroke.

## Install

Every push to `main` publishes a release whose version is its build time, `YYYYMMDDHHmm` in UTC+8
(for example `202612062315`). Download `Strait-<version>.zip` from the
[latest release](https://github.com/seiry/strait/releases/latest), unzip it and move `Strait.app` to
`/Applications`.

Release builds are signed ad hoc and not notarized, so macOS blocks the first launch: open it once,
then choose **Open Anyway** in System Settings > Privacy & Security (or run
`xattr -dr com.apple.quarantine /Applications/Strait.app`). Grant Accessibility access when asked;
an ad hoc build needs the grant again after each update.

## Build

Building needs Xcode 26 or later (the Liquid Glass SDK and `actool`/`ictool` for the Icon Composer
icon in `Resources/AppIcon.icon`).

```sh
scripts/build-app.sh            # build/Strait.app, build/strait-e2e, build/strait-feel-e2e
cp -R build/Strait.app /Applications/
open /Applications/Strait.app
```

Strait needs Accessibility access (System Settings > Privacy & Security > Accessibility) for its
event tap. The menu has a shortcut to the pane.

### Signing

macOS ties the Accessibility grant to the code signature. An ad hoc signature changes on every build,
so the grant is lost each time. `build-app.sh` signs with a certificate named
**Strait Local Signing** when the login keychain has one, which keeps the grant across rebuilds.
Create it once in Keychain Access (Certificate Assistant > Create a Certificate, type Code Signing).

## Configuration

`~/Library/Application Support/Strait/config.json` holds the layout and options; the editor writes it
and the app reloads it when it changes. `status.json` beside it reports what the running app sees.
Displays are matched by UUID; a new display is placed next to its system neighbour with a size
estimated from its resolution until you edit it.

## Languages

Strait speaks English and Simplified Chinese and follows the order of your preferred languages,
falling back to English. To pick one for Strait alone, use System Settings > General > Language &
Region > Applications.

The keys in code are English; each language has `Resources/<lang>.lproj/Localizable.strings`. To add
a language, copy `en.lproj` and translate the values. `scripts/check-strings.sh` fails when a key in
the code is missing from any table or a table keeps a stale key; CI runs it on every push.

## End-to-end tests

`build/strait-e2e` drives the real pointer through the running app (needs Accessibility for the
terminal) and checks each failure mode in [docs/failure-modes.md](docs/failure-modes.md). It backs
up the config and pointer position and restores them on exit or Ctrl+C. Do not touch the mouse while
it runs.

```sh
./build/strait-e2e build/e2e-report.json
STRAIT_E2E_ONLY=corner-within,corner-beyond ./build/strait-e2e build/e2e-one.json
```

The scenarios assume two displays side by side; with a single display both suites add a virtual
1920×1080 display beside it (private `CGVirtualDisplay`) and remove it on exit.

`build/strait-feel-e2e` checks the Windows feel where macOS applies it. It reads every HID service's
accelerator with `hidutil dump services` and compares the table segments against an independent copy
of the Windows knots: on the chosen mouse, on Karabiner's virtual pointer when Karabiner grabs it,
after a settings change, and after the device is reset behind Strait's back. It also checks that
Strait has no HID-level tap on pointer motion, that other devices keep their accelerator, that
turning the feature off restores the System Settings speed, and the wheel line counts apps receive.
It moves no pointer, waits for 2 s without real mouse motion and restores the config on exit.

For a quick look without the test, `scripts/pointer-accelerators.py` lists the accelerator macOS runs
for each pointer service; `IOHIDTableAcceleration` on a mouse means the Windows curve is in place.

Creating a file named `trace` in the config folder makes the app write its last 300 routing decisions
to `trace.json`.

## Acknowledgements

Strait would not exist without [LittleBigMouse](https://github.com/mgth/LittleBigMouse) by
[Mathieu Grenet](https://github.com/mgth). The idea and the feature set come from it: a physical
layout in millimetres, bezel compensation, blocked edges, corner crossing, looping and border
resistance. Thanks also to [alextirgard00n](https://github.com/alextirgard00n/LittleBigMouse-Mac),
whose macOS port showed the idea working on a Mac. Thank you both.

Strait is not a port or a fork. It is an independent implementation written from scratch in Swift
and contains no code from LittleBigMouse or its macOS port; only their public descriptions of the
features were used. The reason for writing it is simple: on macOS, LittleBigMouse brings the .NET
runtime along, and a pointer utility that runs all day should be a small native app with no
dependencies. Strait is not affiliated with or endorsed by the LittleBigMouse project.

Before Strait, its author used [macos-mouse-crossing](https://github.com/svintit/macos-mouse-crossing)
by [Traian Svinti](https://github.com/svintit) (MIT), a Hammerspoon kit with a small C module that
maps the pointer by physical millimetres. Living with it proved the idea on this desk, and working
on it taught the lesson Strait is built on: an event tap at the HID level cannot hold the pointer at
an edge, a session tap can. Strait shares no code with it either. Thank you.

The Windows pointer curve follows the Windows 11 audit published by
[windows-pointer-linux](https://github.com/junaga/windows-pointer-linux) (BSD-3-Clause). Strait's
Swift version was written from that description and checked report by report against its engine.

## License

Strait is released under the [MIT License](LICENSE).

LittleBigMouse is licensed under GPL-3.0. Strait shares no code with it, so its license does not
apply here; the acknowledgement above is a matter of credit, not of licensing.
