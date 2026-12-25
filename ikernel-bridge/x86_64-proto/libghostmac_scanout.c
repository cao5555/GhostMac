// Minimal x86_64 macOS 10.15 Catalina in-process scanout pump for GhostMac.
// Loaded via DYLD_INSERT_LIBRARIES into the foreground Catalina UI app so
// WindowServer allows full-display CompositorSW capture without TCC Screen
// Recording permission, presenting live frames into /tmp/ghostmac_fb.bin -> 27042.
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <unistd.h>

static void* scanout_thread(void* arg) {
    (void)arg;
    sleep(3);
    CGDirectDisplayID d = 0;
    for (int i = 0; i < 60; i++) {
        d = CGMainDisplayID();
        if (d != 0 && CGDisplayPixelsWide(d) > 0) break;
        usleep(250000);
    }
    if (!d) return NULL;

    typedef uint32_t (*fn_cid_t)(void);
    typedef void (*fn_en_t)(uint32_t);
    fn_cid_t fn_cid = (fn_cid_t)dlsym(RTLD_DEFAULT, "CGSMainConnectionID");
    if (!fn_cid) fn_cid = (fn_cid_t)dlsym(RTLD_DEFAULT, "SLSMainConnectionID");
    fn_en_t fn_en = (fn_en_t)dlsym(RTLD_DEFAULT, "SLSInitialEnableOfDisplayUpdates");
    if (!fn_en) fn_en = (fn_en_t)dlsym(RTLD_DEFAULT, "CGSInitialEnableOfDisplayUpdates");
    if (fn_cid && fn_en) {
        uint32_t cid = fn_cid();
        if (cid) fn_en(cid);
    }

    size_t w = CGDisplayPixelsWide(d), h = CGDisplayPixelsHigh(d);
    CGRect bounds = CGRectMake(0, 0, (CGFloat)w, (CGFloat)h);
    for (;;) {
        CGImageRef img = CGWindowListCreateImage(bounds, kCGWindowListOptionOnScreenOnly,
                                                 kCGNullWindowID, kCGWindowImageDefault);
        if (!img) img = CGDisplayCreateImage(d);
        if (img) {
            CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(img));
            if (data) CFRelease(data);
            CGImageRelease(img);
        }
        usleep(200000);
    }
    return NULL;
}

__attribute__((constructor))
static void ghostmac_scanout_init(void) {
    pthread_t th;
    pthread_create(&th, NULL, scanout_thread, NULL);
    pthread_detach(th);
}
