#include "cshims.h"

#include <ApplicationServices/ApplicationServices.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/hidsystem/IOHIDEventSystemClient.h>
#include <IOKit/hidsystem/IOHIDServiceClient.h>
#include <IOKit/hid/IOHIDUsageTables.h>
#include <math.h>
#include <string.h>

#include <dlfcn.h>

static bool copyString(CFTypeRef value, char *out, size_t length) {
    return value && CFGetTypeID(value) == CFStringGetTypeID()
        && CFStringGetCString(value, out, (CFIndex)length, kCFStringEncodingUTF8);
}

static double fixedProperty(IOHIDServiceClientRef service, CFStringRef key) {
    CFTypeRef value = IOHIDServiceClientCopyProperty(service, key);
    double result = NAN;
    if (value && CFGetTypeID(value) == CFNumberGetTypeID()) CFNumberGetValue(value, kCFNumberDoubleType, &result);
    if (value) CFRelease(value);
    return result / 65536.0;
}

static int64_t intProperty(IOHIDServiceClientRef service, CFStringRef key) {
    CFTypeRef value = IOHIDServiceClientCopyProperty(service, key);
    int64_t result = 0;
    if (value && CFGetTypeID(value) == CFNumberGetTypeID()) CFNumberGetValue(value, kCFNumberSInt64Type, &result);
    if (value) CFRelease(value);
    return result;
}

static uint64_t registryID(IOHIDServiceClientRef service) {
    uint64_t id = 0;
    CFTypeRef value = IOHIDServiceClientGetRegistryID(service);
    if (value && CFGetTypeID(value) == CFNumberGetTypeID()) CFNumberGetValue(value, kCFNumberSInt64Type, &id);
    return id;
}

typedef bool (*ServiceVisitor)(IOHIDServiceClientRef service, void *context);

typedef IOHIDEventSystemClientRef (*ClientCreate)(CFAllocatorRef);

/// The SDK only declares the simple client, which ignores writes to acceleration properties; the
/// full client is exported but undeclared. A client sees only the services present when it was made.
static IOHIDEventSystemClientRef client = NULL;

void strait_hid_refresh(void) {
    if (client) CFRelease(client);
    client = NULL;
}

static IOHIDEventSystemClientRef currentClient(void) {
    if (!client) {
        ClientCreate create = (ClientCreate)dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCreate");
        client = create ? create(kCFAllocatorDefault) : IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault);
    }
    return client;
}

static void eachService(ServiceVisitor visit, void *context) {
    IOHIDEventSystemClientRef current = currentClient();
    if (!current) return;
    CFArrayRef services = IOHIDEventSystemClientCopyServices(current);
    for (CFIndex i = 0; services && i < CFArrayGetCount(services); ++i) {
        if (!visit((IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i), context)) break;
    }
    if (services) CFRelease(services);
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
    row->vendor_id = (int32_t)intProperty(service, CFSTR("VendorID"));
    row->product_id = (int32_t)intProperty(service, CFSTR("ProductID"));
    row->resolution = fixedProperty(service, CFSTR("HIDPointerResolution"));
    return ++listing->count < listing->capacity;
}

int strait_pointing_services(strait_pointing_service *out, int capacity) {
    Listing listing = {out, capacity, 0};
    if (capacity > 0) eachService(listService, &listing);
    return listing.count;
}

typedef struct {
    uint64_t id;
    CFStringRef key;
    CFTypeRef value;
    bool done;
} PropertyRequest;

static bool copyServiceProperty(IOHIDServiceClientRef service, void *context) {
    PropertyRequest *request = context;
    if (registryID(service) != request->id) return true;
    request->value = IOHIDServiceClientCopyProperty(service, request->key);
    request->done = true;
    return false;
}

CFTypeRef strait_service_copy_property(uint64_t registry_id, CFStringRef key) {
    PropertyRequest request = {registry_id, key, NULL, false};
    eachService(copyServiceProperty, &request);
    return request.value;
}

static bool setServiceProperty(IOHIDServiceClientRef service, void *context) {
    PropertyRequest *request = context;
    if (registryID(service) != request->id) return true;
    request->done = IOHIDServiceClientSetProperty(service, request->key, request->value);
    return false;
}

bool strait_service_set_property(uint64_t registry_id, CFStringRef key, CFTypeRef value) {
    PropertyRequest request = {registry_id, key, value, false};
    eachService(setServiceProperty, &request);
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
