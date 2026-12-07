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

typedef struct {
    uint64_t registry_id;
    char product[128];
    double scale;
    int32_t vendor_id;
    int32_t product_id;
    /// HIDPointerResolution in counts per inch, NAN when the service reports none.
    double resolution;
} strait_pointing_service;

/// Takes a fresh look at the HID services, so devices plugged in since the last refresh show up.
void strait_hid_refresh(void);

/// Mice and pointers (Generic Desktop usage) that take a pointer scale, up to `capacity`.
int strait_pointing_services(strait_pointing_service *out, int capacity);

/// A property of the HID service with this registry ID, retained, or NULL.
CFTypeRef strait_service_copy_property(uint64_t registry_id, CFStringRef key) CF_RETURNS_RETAINED;

/// Sets a property on the HID service with this registry ID.
bool strait_service_set_property(uint64_t registry_id, CFStringRef key, CFTypeRef value);

/// Whether pointer acceleration is off (System Settings > Mouse > Advanced).
bool strait_linear_pointer(void);

#endif
