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
- **Border resistance**: crossing needs a push of N points into the edge; a pause longer than the reset
  time (0.6 s by default, adjustable) starts the count again; hold Control to cross at once.
- **Viewing distance**: a display further away is scaled to look the same size.
- **Layout editor**: drag displays on a canvas with edge snapping, crossable edges highlighted; size,
  bezels, distance and every crossing option in a glass inspector with sliders and explanations.
  Opening the app again while it runs brings up the editor, for when the menu bar icon is hidden.
- **Match System Arrangement**: sets the macOS arrangement to follow the physical layout, so windows
  dragged across displays land where you expect.
- English and Simplified Chinese; launch at login; enable and disable from the menu bar.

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
scripts/build-app.sh            # build/Strait.app and build/strait-e2e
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

The scenarios assume two displays side by side. Creating a file named `trace` in the config folder
makes the app write its last 300 routing decisions to `trace.json`.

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

## License

Strait is released under the [MIT License](LICENSE).

LittleBigMouse is licensed under GPL-3.0. Strait shares no code with it, so its license does not
apply here; the acknowledgement above is a matter of credit, not of licensing.
