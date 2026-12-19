#include "Sensors.h"
#include <IOKit/IOKitLib.h>
#include <CoreFoundation/CoreFoundation.h>
#include <string.h>
#include <sys/sysctl.h>

// Private symbols: failure of one source must not disable the other.
extern CFTypeRef IOHIDEventSystemClientCreate(CFAllocatorRef) __attribute__((weak_import));
extern void IOHIDEventSystemClientSetMatching(CFTypeRef,CFDictionaryRef) __attribute__((weak_import));
extern CFArrayRef IOHIDEventSystemClientCopyServices(CFTypeRef) __attribute__((weak_import));
extern CFTypeRef IOHIDServiceClientCopyProperty(CFTypeRef,CFStringRef) __attribute__((weak_import));
extern CFTypeRef IOHIDServiceClientCopyEvent(CFTypeRef,int,int64_t,int) __attribute__((weak_import));
extern double IOHIDEventGetFloatValue(CFTypeRef,int) __attribute__((weak_import));
size_t readBatteryChannels(double *values, size_t capacity) {
    if (!IOHIDEventSystemClientCreate || !IOHIDEventSystemClientSetMatching ||
        !IOHIDEventSystemClientCopyServices || !IOHIDServiceClientCopyProperty ||
        !IOHIDServiceClientCopyEvent || !IOHIDEventGetFloatValue) return 0;
    CFTypeRef client = IOHIDEventSystemClientCreate(NULL);
    if (!client) return 0;
    size_t n = 0;
    int page = 0xff00, usage = 5;
    CFNumberRef p = CFNumberCreate(NULL, kCFNumberIntType, &page);
    CFNumberRef u = CFNumberCreate(NULL, kCFNumberIntType, &usage);
    const void *keys[] = {CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage")};
    const void *fields[] = {p, u};
    CFDictionaryRef match = p && u ? CFDictionaryCreate(NULL, keys, fields, 2,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks) : NULL;
    if (match) {
        IOHIDEventSystemClientSetMatching(client, match);
        CFArrayRef list = IOHIDEventSystemClientCopyServices(client);
        for (CFIndex i=0; list && i<CFArrayGetCount(list) && n<capacity; ++i) {
            CFTypeRef service = CFArrayGetValueAtIndex(list, i);
            CFTypeRef name = IOHIDServiceClientCopyProperty(service, CFSTR("Product"));
            if (name && CFEqual(name, CFSTR("gas gauge battery"))) {
                CFTypeRef event = IOHIDServiceClientCopyEvent(service, 15, 0, 0);
                if (event) {
                    values[n++] = IOHIDEventGetFloatValue(event, 15<<16);
                    CFRelease(event);
                }
            }
            if (name) CFRelease(name);
        }
        if (list) CFRelease(list);
        CFRelease(match);
    }
    if (p) CFRelease(p);
    if (u) CFRelease(u);
    CFRelease(client);
    return n;
}

typedef struct {uint32_t key;uint8_t version[6];uint8_t pad[2];uint8_t plimit[16];uint32_t size,type;uint8_t attr;uint8_t padding[3];uint8_t result,status,cmd;uint32_t index;unsigned char bytes[32];} S;
_Static_assert(sizeof(S)==80,"SMC");

static int readChannel(io_connect_t con, unsigned char suffix, double *value) {
    S a={0}, r={0};
    size_t len=sizeof(r);
    a.key=('T'<<24)|('p'<<16)|('0'<<8)|suffix;
    a.cmd=9; // metadata only
    if (IOConnectCallStructMethod(con,2,&a,sizeof(a),&r,&len) || len!=sizeof(r) ||
        r.result || r.size!=4 || r.type!=0x666c7420) return 0;
    a.size=4;
    a.cmd=5; // read bytes
    memset(&r,0,sizeof(r));
    if (IOConnectCallStructMethod(con,2,&a,sizeof(a),&r,&len) || len!=sizeof(r) || r.result) return 0;
    float f;
    memcpy(&f,r.bytes,sizeof(f));
    *value=f;
    return 1;
}
size_t readCPUChannels(double *values, size_t capacity) {
    char model[64]={0};
    size_t size=sizeof(model);
    if (sysctlbyname("hw.model",model,&size,NULL,0) || size!=sizeof("Mac17,6") ||
        memcmp(model,"Mac17,6",sizeof("Mac17,6"))) return 0;
    io_service_t svc=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("AppleSMC"));
    if (!svc) return 0;
    io_connect_t con=0;
    kern_return_t rc=IOServiceOpen(svc,mach_task_self(),0,&con);
    IOObjectRelease(svc);
    if (rc) return 0;
    size_t n=0;
    for (const char *k="048CGKORUXadgjmpuy"; *k && n<capacity; ++k)
        if (readChannel(con,*k,&values[n])) ++n;
    IOServiceClose(con);
    return n;
}
