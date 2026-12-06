#ifndef STRAIT_CSHIMS_H
#define STRAIT_CSHIMS_H

#include <stdbool.h>
#include <stdint.h>

/// Turns off the ~250 ms input freeze that follows a cursor warp in this process.
/// The API is deprecated and unavailable from Swift, but still honoured.
bool strait_disable_warp_suppression(void);

/// Opens the HID event driver for posting relative moves. Returns false without permission.
bool strait_hid_open(void);
void strait_hid_close(void);

/// Posts one relative mouse move, as a real mouse would report it. `control` marks the
/// event as carrying the Control modifier without changing the global modifier state.
bool strait_hid_post_move(int32_t dx, int32_t dy, bool control);

#endif
