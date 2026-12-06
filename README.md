# Strait

A native macOS menu bar app that moves the pointer between displays by their physical size and
position, not by the pixel grid macOS lays them out on. Pure Swift and SwiftUI, no dependencies.
Runs on macOS 14 or later; on macOS 26 and later the editor and icon use Liquid Glass.

Written from scratch, inspired by the feature set of [LittleBigMouse](https://github.com/mgth/LittleBigMouse)
(Windows).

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
- Launch at login, enable and disable from the menu bar.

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

The interface ships in Simplified Chinese (`Resources/zh-Hans.lproj`), which is also the development
region; the keys in code are English. To add a language, add `Resources/<lang>.lproj/Localizable.strings`
with the same keys. List the keys the code uses with:

```sh
swift build --product Strait -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc /tmp/strait-strings
```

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

## License

MIT
