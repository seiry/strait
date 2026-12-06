#include "cshims.h"

#include <ApplicationServices/ApplicationServices.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/hidsystem/IOHIDEventSystemClient.h>
#include <IOKit/hidsystem/IOHIDServiceClient.h>
#include <IOKit/hid/IOHIDUsageTables.h>
#include <math.h>
#include <string.h>

typedef struct __IOHIDEvent *IOHIDEventRef;
extern IOHIDEventRef CGEventCopyIOHIDEvent(CGEventRef);
extern uint64_t IOHIDEventGetSenderID(IOHIDEventRef);


uint64_t strait_event_sender(CGEventRef event) {
    IOHIDEventRef hid = CGEventCopyIOHIDEvent(event);
    if (!hid) return 0;
    uint64_t sender = IOHIDEventGetSenderID(hid);
    CFRelease(hid);
    return sender;
}

static bool copyString(CFTypeRef value, char *out, size_t length) {
    return value && CFGetTypeID(value) == CFStringGetTypeID()
        && CFStringGetCString(value, out, (CFIndex)length, kCFStringEncodingUTF8);
}

bool strait_service_product(uint64_t registry_id, char *out, size_t length) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(registry_id));
    if (!service) return false;
    CFTypeRef product = IORegistryEntryCreateCFProperty(service, CFSTR("Product"), kCFAllocatorDefault, 0);
    IOObjectRelease(service);
    bool ok = copyString(product, out, length);
    if (product) CFRelease(product);
    return ok;
}

static double fixedProperty(IOHIDServiceClientRef service, CFStringRef key) {
    CFTypeRef value = IOHIDServiceClientCopyProperty(service, key);
    double result = NAN;
    if (value && CFGetTypeID(value) == CFNumberGetTypeID()) CFNumberGetValue(value, kCFNumberDoubleType, &result);
    if (value) CFRelease(value);
    return result / 65536.0;
}

static uint64_t registryID(IOHIDServiceClientRef service) {
    uint64_t id = 0;
    CFTypeRef value = IOHIDServiceClientGetRegistryID(service);
    if (value && CFGetTypeID(value) == CFNumberGetTypeID()) CFNumberGetValue(value, kCFNumberSInt64Type, &id);
    return id;
}

typedef bool (*ServiceVisitor)(IOHIDServiceClientRef service, void *context);

static void eachService(ServiceVisitor visit, void *context) {
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault);
    if (!client) return;
    CFArrayRef services = IOHIDEventSystemClientCopyServices(client);
    for (CFIndex i = 0; services && i < CFArrayGetCount(services); ++i) {
        if (!visit((IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i), context)) break;
    }
    if (services) CFRelease(services);
    CFRelease(client);
}

static bool isPointer(IOHIDServiceClientRef service) {
    CFTypeRef pairs = IOHIDServiceClientCopyProperty(service, CFSTR("DeviceUsagePairs"));
    bool pointer = false;
    for (CFIndex i = 0; pairs && CFGetTypeID(pairs) == CFArrayGetTypeID() && i < CFArrayGetCount(pairs) && !pointer; ++i) {
        CFDictionaryRef pair = CFArrayGetValueAtIndex(pairs, i);
        if (CFGetTypeID(pair) != CFDictionaryGetTypeID()) continue;
        int page = 0, usage = 0;
        CFNumberRef p = CFDictionaryGetValue(pair, CFSTR("DeviceUsagePage"));
        CFNumberRef u = CFDictionaryGetValue(pair, CFSTR("DeviceUsage"));
        if (p) CFNumberGetValue(p, kCFNumberIntType, &page);
        if (u) CFNumberGetValue(u, kCFNumberIntType, &usage);
        pointer = page == kHIDPage_GenericDesktop && (usage == kHIDUsage_GD_Mouse || usage == kHIDUsage_GD_Pointer);
    }
    if (pairs) CFRelease(pairs);
    return pointer;
}

typedef struct {
    strait_pointing_service *out;
    int capacity, count;
} Listing;

static bool listService(IOHIDServiceClientRef service, void *context) {
    Listing *listing = context;
    double scale = fixedProperty(service, CFSTR("HIDMouseAcceleration"));
    if (isnan(scale) || !isPointer(service)) return true;
    strait_pointing_service *row = &listing->out[listing->count];
    memset(row, 0, sizeof(*row));
    CFTypeRef product = IOHIDServiceClientCopyProperty(service, CFSTR("Product"));
    bool named = copyString(product, row->product, sizeof(row->product));
    if (product) CFRelease(product);
    if (!named) return true;
    row->registry_id = registryID(service);
    row->scale = scale;
    return ++listing->count < listing->capacity;
}

int strait_pointing_services(strait_pointing_service *out, int capacity) {
    Listing listing = {out, capacity, 0};
    if (capacity > 0) eachService(listService, &listing);
    return listing.count;
}

typedef struct {
    uint64_t id;
    double scale;
    bool done;
} ScaleRequest;

static bool scaleService(IOHIDServiceClientRef service, void *context) {
    ScaleRequest *request = context;
    if (registryID(service) != request->id) return true;
    int32_t fixed = (int32_t)lround(request->scale * 65536.0);
    CFNumberRef number = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &fixed);
    request->done = IOHIDServiceClientSetProperty(service, CFSTR("HIDMouseAcceleration"), number);
    CFRelease(number);
    return false;
}

bool strait_set_service_scale(uint64_t registry_id, double scale) {
    ScaleRequest request = {registry_id, scale, false};
    eachService(scaleService, &request);
    return request.done;
}

bool strait_linear_pointer(void) {
    CFPropertyListRef value = CFPreferencesCopyValue(CFSTR("com.apple.mouse.linear"), kCFPreferencesAnyApplication,
                                                     kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    bool linear = false;
    if (value && CFGetTypeID(value) == CFBooleanGetTypeID()) linear = CFBooleanGetValue(value);
    if (value && CFGetTypeID(value) == CFNumberGetTypeID()) {
        int number = 0;
        CFNumberGetValue(value, kCFNumberIntType, &number);
        linear = number != 0;
    }
    if (value) CFRelease(value);
    return linear;
}
