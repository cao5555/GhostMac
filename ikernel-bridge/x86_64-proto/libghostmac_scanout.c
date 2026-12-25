// Minimal x86_64 macOS 10.15 Catalina in-process scanout pump for GhostMac.
// Zero framework link dependencies (uses dlopen/dlsym at runtime) and clears
// DYLD_INSERT_LIBRARIES on load so child processes (e.g. bash in Terminal.app)
// are unaffected.
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>

typedef uint32_t CGDirectDisplayID;
typedef struct { double x, y; } CGPoint;
typedef struct { double width, height; } CGSize;
typedef struct { CGPoint origin; CGSize size; } CGRect;

static void* scanout_thread(void* arg) {
    (void)arg;
    sleep(3);
    void* cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY | RTLD_GLOBAL);
    void* cf = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", RTLD_LAZY | RTLD_GLOBAL);
    if (!cg || !cf) return NULL;

    CGDirectDisplayID (*fn_main_disp)(void) = dlsym(cg, "CGMainDisplayID");
    size_t (*fn_w)(CGDirectDisplayID) = dlsym(cg, "CGDisplayPixelsWide");
    size_t (*fn_h)(CGDirectDisplayID) = dlsym(cg, "CGDisplayPixelsHigh");
    void* (*fn_wlist)(CGRect, uint32_t, uint32_t, uint32_t) = dlsym(cg, "CGWindowListCreateImage");
    void* (*fn_disp_img)(CGDirectDisplayID) = dlsym(cg, "CGDisplayCreateImage");
    void* (*fn_get_dp)(void*) = dlsym(cg, "CGImageGetDataProvider");
    void* (*fn_copy_data)(void*) = dlsym(cg, "CGDataProviderCopyData");
    void (*fn_img_rel)(void*) = dlsym(cg, "CGImageRelease");
    void (*fn_cf_rel)(void*) = dlsym(cf, "CFRelease");
    if (!fn_main_disp || !fn_w || !fn_h || !fn_wlist || !fn_get_dp || !fn_copy_data || !fn_img_rel || !fn_cf_rel)
        return NULL;

    CGDirectDisplayID d = 0;
    for (int i = 0; i < 60; i++) {
        d = fn_main_disp();
        if (d != 0 && fn_w(d) > 0) break;
        usleep(250000);
    }
    if (!d) return NULL;

    uint32_t (*fn_cid)(void) = dlsym(RTLD_DEFAULT, "CGSMainConnectionID");
    if (!fn_cid) fn_cid = dlsym(RTLD_DEFAULT, "SLSMainConnectionID");
    void (*fn_en)(uint32_t) = dlsym(RTLD_DEFAULT, "SLSInitialEnableOfDisplayUpdates");
    if (!fn_en) fn_en = dlsym(RTLD_DEFAULT, "CGSInitialEnableOfDisplayUpdates");
    if (fn_cid && fn_en) {
        uint32_t cid = fn_cid();
        if (cid) fn_en(cid);
    }

    CGRect bounds = {{0.0, 0.0}, {(double)fn_w(d), (double)fn_h(d)}};
    for (;;) {
        void* img = fn_wlist(bounds, 1u /* kCGWindowListOptionOnScreenOnly */, 0u, 0u);
        if (!img && fn_disp_img) img = fn_disp_img(d);
        if (img) {
            void* dp = fn_get_dp(img);
            if (dp) {
                void* data = fn_copy_data(dp);
                if (data) fn_cf_rel(data);
            }
            fn_img_rel(img);
        }
        usleep(200000);
    }
    return NULL;
}

__attribute__((constructor))
static void ghostmac_scanout_init(void) {
    unsetenv("DYLD_INSERT_LIBRARIES");
    pthread_t th;
    pthread_create(&th, NULL, scanout_thread, NULL);
    pthread_detach(th);
}
