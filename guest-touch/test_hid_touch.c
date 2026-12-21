// Minimal macOS Virtual HID Multitouch Digitizer (UsagePage 0x0D / Usage 0x04)
// Tests whether registering a DisplayIntegrated=true virtual touchscreen via
// IOHIDUserDeviceCreate lights up macOS 27.3's native Touch Display settings pane.

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/hid/IOHIDKeys.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

typedef CFTypeRef IOHIDUserDeviceRef;
extern IOHIDUserDeviceRef IOHIDUserDeviceCreateWithProperties(
    CFAllocatorRef allocator, CFDictionaryRef properties, IOOptionBits options);

// Standard USB HID Multitouch Touchscreen Report Descriptor (10 contacts max, 0..32767)
static const uint8_t kTouchReportDescriptor[] = {
    0x05, 0x0D,        // Usage Page (Digitizer)
    0x09, 0x04,        // Usage (Touch Screen)
    0xA1, 0x01,        // Collection (Application)
    0x85, 0x01,        //   Report ID (1)
    0x09, 0x22,        //   Usage (Finger)
    0xA1, 0x02,        //   Collection (Logical)
    0x09, 0x42,        //     Usage (Tip Switch)
    0x15, 0x00,        //     Logical Minimum (0)
    0x25, 0x01,        //     Logical Maximum (1)
    0x75, 0x01,        //     Report Size (1)
    0x95, 0x01,        //     Report Count (1)
    0x81, 0x02,        //     Input (Data,Var,Abs)
    0x95, 0x07,        //     Report Count (7) padding
    0x81, 0x03,        //     Input (Const,Var,Abs)
    0x09, 0x51,        //     Usage (Contact Identifier)
    0x75, 0x08,        //     Report Size (8)
    0x95, 0x01,        //     Report Count (1)
    0x81, 0x02,        //     Input (Data,Var,Abs)
    0x05, 0x01,        //     Usage Page (Generic Desktop)
    0x09, 0x30,        //     Usage (X)
    0x15, 0x00,        //     Logical Minimum (0)
    0x26, 0xFF, 0x7F,  //     Logical Maximum (32767)
    0x75, 0x10,        //     Report Size (16)
    0x95, 0x01,        //     Report Count (1)
    0x81, 0x02,        //     Input (Data,Var,Abs)
    0x09, 0x31,        //     Usage (Y)
    0x15, 0x00,        //     Logical Minimum (0)
    0x26, 0xFF, 0x7F,  //     Logical Maximum (32767)
    0x75, 0x10,        //     Report Size (16)
    0x95, 0x01,        //     Report Count (1)
    0x81, 0x02,        //     Input (Data,Var,Abs)
    0xC0,              //   End Collection (Logical)
    0x05, 0x0D,        //   Usage Page (Digitizer)
    0x09, 0x54,        //   Usage (Contact Count)
    0x15, 0x00,        //   Logical Minimum (0)
    0x25, 0x0A,        //   Logical Maximum (10)
    0x75, 0x08,        //   Report Size (8)
    0x95, 0x01,        //   Report Count (1)
    0x81, 0x02,        //   Input (Data,Var,Abs)
    0x85, 0x02,        //   Report ID (2) Feature: Contact Count Maximum
    0x09, 0x55,        //   Usage (Contact Count Maximum)
    0x15, 0x00,        //   Logical Minimum (0)
    0x25, 0x0A,        //   Logical Maximum (10)
    0x75, 0x08,        //   Report Size (8)
    0x95, 0x01,        //   Report Count (1)
    0xB1, 0x02,        //   Feature (Data,Var,Abs)
    0xC0               // End Collection (Application)
};

int main(int argc, char **argv) {
    int duration_sec = (argc > 1) ? atoi(argv[1]) : 60;

    CFMutableDictionaryRef props = CFDictionaryCreateMutable(
        kCFAllocatorDefault, 0,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);

    CFDataRef desc = CFDataCreate(kCFAllocatorDefault,
                                  kTouchReportDescriptor,
                                  sizeof(kTouchReportDescriptor));
    CFDictionarySetValue(props, CFSTR(kIOHIDReportDescriptorKey), desc);
    CFRelease(desc);

    CFDictionarySetValue(props, CFSTR(kIOHIDProductKey), CFSTR("Built-in Touch Display"));
    CFDictionarySetValue(props, CFSTR(kIOHIDManufacturerKey), CFSTR("Apple Inc."));
    CFDictionarySetValue(props, CFSTR(kIOHIDTransportKey), CFSTR("Virtual"));
    CFDictionarySetValue(props, CFSTR("Built-In"), kCFBooleanTrue);
    CFDictionarySetValue(props, CFSTR("DisplayIntegrated"), kCFBooleanTrue);

    int32_t vid = 0x05AC, pid = 0x0299, usagePage = 0x0D, usage = 0x04;
    CFNumberRef nVid = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &vid);
    CFNumberRef nPid = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &pid);
    CFNumberRef nUp  = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &usagePage);
    CFNumberRef nUs  = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &usage);
    CFDictionarySetValue(props, CFSTR(kIOHIDVendorIDKey), nVid);
    CFDictionarySetValue(props, CFSTR(kIOHIDProductIDKey), nPid);
    CFDictionarySetValue(props, CFSTR(kIOHIDPrimaryUsagePageKey), nUp);
    CFDictionarySetValue(props, CFSTR(kIOHIDPrimaryUsageKey), nUs);
    CFRelease(nVid); CFRelease(nPid); CFRelease(nUp); CFRelease(nUs);

    IOHIDUserDeviceRef dev = IOHIDUserDeviceCreateWithProperties(
        kCFAllocatorDefault, props, 0);
    CFRelease(props);

    if (!dev) {
        fprintf(stderr, "[test-hid-touch] FAILED: IOHIDUserDeviceCreateWithProperties returned NULL (likely requires com.apple.developer.hid.virtual.device entitlement or root)\n");
        return 1;
    }

    printf("[test-hid-touch] SUCCESS: Virtual HID Touchscreen registered! Holding for %ds...\n", duration_sec);
    fflush(stdout);
    sleep(duration_sec);
    CFRelease(dev);
    return 0;
}
