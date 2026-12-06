#include "cshims.h"

#include <ApplicationServices/ApplicationServices.h>
#include <IOKit/hidsystem/IOHIDLib.h>
#include <IOKit/hidsystem/IOLLEvent.h>
#include <IOKit/hidsystem/event_status_driver.h>
#include <string.h>

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static NXEventHandle hid = 0;

bool strait_disable_warp_suppression(void) {
    return CGSetLocalEventsSuppressionInterval(0) == kCGErrorSuccess;
}

bool strait_hid_open(void) {
    if (hid == 0) hid = NXOpenEventStatus();
    return hid != 0;
}

void strait_hid_close(void) {
    if (hid != 0) NXCloseEventStatus(hid);
    hid = 0;
}

bool strait_hid_post_move(int32_t dx, int32_t dy, bool control) {
    if (hid == 0) return false;
    NXEventData data;
    memset(&data, 0, sizeof(data));
    data.mouseMove.dx = dx;
    data.mouseMove.dy = dy;
    IOGPoint location = {0, 0};
    IOOptionBits flags = control ? NX_CONTROLMASK : 0;
    return IOHIDPostEvent(hid, NX_MOUSEMOVED, location, &data, kNXEventDataVersion, flags,
                          kIOHIDPostHIDManagerEvent) == KERN_SUCCESS;
}

#pragma clang diagnostic pop
