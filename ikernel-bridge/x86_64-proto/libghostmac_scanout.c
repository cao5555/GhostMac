// Minimal x86_64 macOS 10.15 Catalina in-process scanout & UI pump for GhostMac.
// Zero framework link dependencies (uses dlopen/dlsym at runtime) and clears
// DYLD_INSERT_LIBRARIES on load so child processes (e.g. bash in Terminal.app)
// are unaffected.
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

typedef uint32_t CGDirectDisplayID;
typedef struct { double x, y; } CGPoint;
typedef struct { double width, height; } CGSize;
typedef struct { CGPoint origin; CGSize size; } CGRect;

struct GhostMacPtrShm {
    _Atomic uint32_t seq;
    uint32_t buttons;
    float x;
    float y;
};

static atomic_int g_tick_pending = 0;
static int g_activated = 0;
static double g_disp_w = 3072.0;
static double g_disp_h = 1920.0;

static void* pointer_thread(void* arg) {
    void* cg = arg;
    int (*fn_warp)(CGPoint) = dlsym(cg, "CGWarpMouseCursorPosition");
    if (!fn_warp) return NULL;

    struct GhostMacPtrShm* shm = NULL;
    uint32_t last_seq = 0;
    for (;;) {
        if (!shm) {
            int fd = open("/private/tmp/ghostmac_ptr.bin", O_RDONLY);
            if (fd >= 0) {
                void* p = mmap(NULL, 4096, PROT_READ, MAP_SHARED, fd, 0);
                close(fd);
                if (p != MAP_FAILED) {
                    shm = (struct GhostMacPtrShm*)p;
                    last_seq = 0;
                }
            }
            if (!shm) { usleep(50000); continue; }
        }
        uint32_t cur = atomic_load_explicit(&shm->seq, memory_order_acquire);
        if (cur != last_seq) {
            last_seq = cur;
            double x = shm->x < 0.0f ? 0.0 : (shm->x > 1.0f ? 1.0 : shm->x);
            double y = shm->y < 0.0f ? 0.0 : (shm->y > 1.0f ? 1.0 : shm->y);
            fn_warp((CGPoint){x * g_disp_w, y * g_disp_h});
        }
        usleep(2000);
    }
    return NULL;
}

static void tick_main_ui(void* ctx) {
    (void)ctx;
    void* (*fn_get_class)(const char*) = dlsym(RTLD_DEFAULT, "objc_getClass");
    void* (*fn_sel)(const char*) = dlsym(RTLD_DEFAULT, "sel_registerName");
    void* (*fn_msg0)(void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    signed char (*fn_msg0_b)(void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    void (*fn_msg1_bool)(void*, void*, signed char) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    void* (*fn_msg1_idx)(void*, void*, unsigned long) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    unsigned long (*fn_msg0_ul)(void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    if (fn_get_class && fn_sel && fn_msg0 && fn_msg0_b && fn_msg1_bool && fn_msg1_idx && fn_msg0_ul) {
        void* cls = fn_get_class("NSApplication");
        void* app = cls ? fn_msg0(cls, fn_sel("sharedApplication")) : NULL;
        void* wins = app ? fn_msg0(app, fn_sel("windows")) : NULL;
        unsigned long n = wins ? fn_msg0_ul(wins, fn_sel("count")) : 0;
        void* sel_vis = fn_sel("isVisible");
        void* sel_disp = fn_sel("displayIfNeeded");
        void* sel_idx = fn_sel("objectAtIndex:");
        void* sel_fr = fn_sel("firstResponder");
        void* sel_snd = fn_sel("setNeedsDisplay:");
        void* sel_resp = fn_sel("respondsToSelector:");
        signed char (*fn_resp)(void*, void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
        int has_visible = 0;
        for (unsigned long i = 0; i < n; i++) {
            void* w = fn_msg1_idx(wins, sel_idx, i);
            if (w && fn_msg0_b(w, sel_vis)) {
                has_visible = 1;
                if (g_activated) {
                    void* fr = fn_msg0(w, sel_fr);
                    if (fr && fn_resp && fn_resp(fr, sel_resp, sel_snd)) {
                        fn_msg1_bool(fr, sel_snd, 1);
                    }
                    fn_msg0(w, sel_disp);
                }
            }
        }
        if (has_visible && !g_activated) {
            g_activated = 1;
            fn_msg1_bool(app, fn_sel("activateIgnoringOtherApps:"), 1);
        }
    }
    atomic_store(&g_tick_pending, 0);
}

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

    void (*fn_dispatch_async_f)(void*, void*, void(*)(void*)) = dlsym(RTLD_DEFAULT, "dispatch_async_f");
    void* main_q = dlsym(RTLD_DEFAULT, "_dispatch_main_q");

    g_disp_w = (double)fn_w(d);
    g_disp_h = (double)fn_h(d);
    pthread_t pth;
    if (pthread_create(&pth, NULL, pointer_thread, cg) == 0) pthread_detach(pth);

    CGRect bounds = {{0.0, 0.0}, {g_disp_w, g_disp_h}};
    for (int iter = 0;; iter++) {
        if (fn_dispatch_async_f && main_q && (g_activated || (iter % 5) == 4)) {
            int expected = 0;
            if (atomic_compare_exchange_strong(&g_tick_pending, &expected, 1)) {
                fn_dispatch_async_f(main_q, NULL, tick_main_ui);
            }
        }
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
        usleep(120000);  // ~8 FPS live scanout & displayIfNeeded flush without starving Rosetta startup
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
