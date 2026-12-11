# Failure modes

Every way pointer crossing can go wrong, written before the engine. Each line names the
E2E scenario that catches it (`strait-e2e`), or says why no automated check can.

## Crossing position

| # | Failure | Caught by |
|---|---|---|
| F1 | Crossing keeps the logical (pixel) height instead of the physical one, so the pointer jumps up or down at the border | `straight-cross-mid`, `straight-cross-back` |
| F2 | Physical position maps through the wrong display's scale (source vs target mm per point) | `straight-cross-back` (inverse direction must land where the forward one started) |
| F3 | A diagonal move ignores the bezel gap, so a line drawn across the border bends | `diagonal-through-bezel` |
| F4 | The crossing lands on the outermost pixel row and immediately re-crosses on the next event | `straight-cross-mid` keeps moving after the crossing and checks travel continues on the target |
| F5 | Fast motion (large deltas) skips the edge test and crosses where it should block | `fast-push-blocked` |

## Blocking and holding

| # | Failure | Caught by |
|---|---|---|
| F6 | Where no display is physically beside the edge, macOS's own arrangement lets the pointer through (the Hammerspoon kit's HID-tap bug) | `blocked-unmatched-edge` |
| F7 | A free edge in the system arrangement pins the pointer, and the engine never sees the push, so a physical neighbour is unreachable | `cross-from-free-edge` |
| F8 | Holding the pointer leaves the event location stale, so the app under the pointer sees a different point than the one drawn | Not automatable without a target app; the tap stamps every held or warped event (code review) |
| F9 | A pull-back loops: warp, then the warp's own report is treated as new motion | `blocked-unmatched-edge` repeats the push 40 times and checks the pointer never leaves the edge |

## Options

| # | Failure | Caught by |
|---|---|---|
| F10 | Corner crossing snaps even when the gap is wider than the configured distance | `corner-within`, `corner-beyond` |
| F11 | Border resistance ignores speed: a slow push crosses however long it lasts, or a fast one is held | `speed-slow-holds`, `speed-fast-crosses` |
| F12 | Control does not force through resistance | `speed-ctrl-forces` |
| F20 | Speed is measured over stale motion: a fast move well before the edge lets a later slow push through | `speed-stale-flick-holds` |
| F21 | Small moves at a border flip the pointer between displays: right after a crossing, a nudge back crosses back | `cross-back-debounced`, `cross-back-after-delay` |
| F22 | A held pointer wobbles: the pull-back alternates by a whole point (or more) on every report | `hold-steady` |
| F13 | Looping wraps at an inner edge (one with a neighbour) instead of only at the outer boundary | `loop-outer-edge`, `straight-cross-mid` with looping on |

## Lifecycle

| # | Failure | Caught by |
|---|---|---|
| F14 | macOS disables the tap after a slow callback and crossing silently stops | Tap re-enables on `kCGEventTapDisabledByTimeout`; status shows it (manual check) |
| F15 | A display is plugged, unplugged or rearranged and the engine keeps stale frames | Display reconfiguration callback rebuilds the runtime layout; manual check by unplugging |
| F16 | A display missing from the config stops all mapping | Unknown displays are added with EDID size and placed by the system arrangement (manual check) |
| F31 | A display moved to another port (HDMI to DP) comes back under a new macOS UUID and gets a second entry, losing its measured size, bezel and position | `display-new-port` |
| F32 | The stale entry from the old port still shows as connected in the editor (matched by name), so it cannot be forgotten | `display-new-port` (one entry left, under the new UUID) |
| F33 | A new-port display takes over an entry that belongs to another display: a different name, one still connected, or one of several same-named entries | `display-new-port` (an unrelated orphan stays untouched); adoption needs exactly one same-named orphan |
| F17 | The app is not trusted for Accessibility, the tap fails, and nothing says so | Menu bar shows the state and prompts; retried every 2 s |
| F18 | A game detaches the cursor (deltas move, location frozen) and the engine warps it | Location unchanged under motion passes through untouched (code review) |
| F19 | The E2E run leaves the user's config or pointer changed | Harness restores config and pointer in a `defer`, even on failure |
| F23 | A mouse re-enumerates (replug, KVM, Karabiner restart) under a new registry ID and Windows Feel loses it: "No mouse found", no table | Every upkeep pass refreshes the HID client; manual check by replugging |
| F24 | The wheel reaches 6 or more Windows lines but Firefox scrolls one line fewer: it rounds each event's Mac lines up, and 6 × 2.5/3 is exactly 5 | `strait-feel-e2e` speed-up scenario: every notch rounds up to its Windows lines and stays within 1 point of 100/3 points a line |
