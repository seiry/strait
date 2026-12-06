#ifndef STRAIT_CSHIMS_H
#define STRAIT_CSHIMS_H

#include <CoreGraphics/CoreGraphics.h>
#include <stdbool.h>
#include <stdint.h>

/// Turns off the ~250 ms input freeze that follows a cursor warp in this process.
/// The API is deprecated and unavailable from Swift, but still honoured.
bool strait_disable_warp_suppression(void);

/// Opens the HID event driver for posting relative moves. Returns false without permission.
bool strait_hid_open(void);
void strait_hid_close(void);

/// Posts one relative mouse move, as a real mouse would report it.
bool strait_hid_post_move(int32_t dx, int32_t dy);

/// Presses or releases Control at the HID level, as a keyboard would.
bool strait_hid_set_control(bool down);

/// Registry ID of the HID service that sent the event, 0 for synthetic events (private API).
uint64_t strait_event_sender(CGEventRef event);

/// Product name of the HID service with this registry ID.
bool strait_service_product(uint64_t registry_id, char *out, size_t length);

typedef struct {
    uint64_t registry_id;
    char product[128];
    double scale;
} strait_pointing_service;

/// Mice and pointers (Generic Desktop usage) that take a pointer scale, up to `capacity`.
int strait_pointing_services(strait_pointing_service *out, int capacity);

/// Sets HIDMouseAcceleration (pointer scale, 1.0 = one point per count when linear) on one service.
bool strait_set_service_scale(uint64_t registry_id, double scale);

/// Whether pointer acceleration is off (System Settings > Mouse > Advanced).
bool strait_linear_pointer(void);

#endif
