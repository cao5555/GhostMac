// Minimal x86_64 macOS 10.15 Catalina in-process scanout & UI pump for GhostMac.
// Zero framework link dependencies (uses dlopen/dlsym at runtime) and clears
// DYLD_INSERT_LIBRARIES on load so child processes (e.g. bash in Terminal.app)
// are unaffected.
#include <dirent.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

extern void* ghostmac_backdrop_window(void);
extern void ghostmac_backdrop_ensure(void);
extern void ghostmac_backdrop_handle_hover(double cg_x, double cg_y);
extern int ghostmac_backdrop_handle_click(double cg_x, double cg_y);
extern void* ghostmac_menubar_window(void);
extern void* ghostmac_popup_window(void);
extern void ghostmac_menubar_ensure(void);
extern int ghostmac_menubar_handle_click(double cg_x, double cg_y);

static uint32_t ghostmac_write_focus(pid_t target_pid, int record_as_self);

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
static atomic_int g_is_active_app = 0;
static atomic_uint g_last_focus_seq = 0;
static int g_is_scanout_owner = 0;
static int g_activated = 0;
static int g_ticks = 0;
static int g_reopened = 0;
static double g_disp_w = 3072.0;
static double g_disp_h = 1920.0;
static char g_app_reg_path[128] = {0};

struct GhostMacCFRLSourceCtx {
    long version;
    void* info;
    const void* (*retain)(const void*);
    void (*release)(const void*);
    const void* (*copyDescription)(const void*);
    unsigned char (*equal)(const void*, const void*);
    unsigned long (*hash)(const void*);
    void (*schedule)(void*, void*, const void*);
    void (*cancel)(void*, void*, const void*);
    void (*perform)(void*);
};

struct MouseDispatch {
    uint32_t ev_type;  // 1=LDown, 2=LUp, 3=RDown, 4=RUp, 5=Move, 6=LDrag, 7=RDrag
    double cg_x;
    double cg_y;
    int32_t ev_num;
};

static pthread_mutex_t g_mouse_q_lock = PTHREAD_MUTEX_INITIALIZER;
static struct MouseDispatch g_mouse_q[64];
static int g_mouse_q_head = 0;
static int g_mouse_q_tail = 0;
static void* g_main_rl = NULL;
static void* g_mouse_src = NULL;
static void (*g_fn_src_signal)(void*) = NULL;
static void (*g_fn_rl_wakeup)(void*) = NULL;

static int read_focus_file(uint32_t* out_seq, pid_t* out_pid) {
    FILE* f = fopen("/private/tmp/ghostmac_focus.txt", "r");
    if (!f) {
        if (out_seq) *out_seq = 0;
        if (out_pid) *out_pid = 0;
        return 0;
    }
    unsigned int seq = 0;
    int pid = 0;
    int ok = (fscanf(f, "%u %d", &seq, &pid) == 2) ? 1 : 0;
    fclose(f);
    if (out_seq) *out_seq = (uint32_t)seq;
    if (out_pid) *out_pid = (pid_t)pid;
    return ok;
}

static void ghostmac_unregister_app(void) {
    if (g_app_reg_path[0]) unlink(g_app_reg_path);
    pid_t self = getpid();
    uint32_t fseq = 0;
    pid_t fpid = 0;
    if (!read_focus_file(&fseq, &fpid) || fpid != self) return;
    DIR* dir = opendir("/private/tmp/ghostmac_apps");
    if (!dir) return;
    pid_t fallback_pid = 0;
    pid_t desktop_pid = 0;
    struct dirent* ent;
    while ((ent = readdir(dir)) != NULL) {
        if (ent->d_name[0] < '0' || ent->d_name[0] > '9') continue;
        long p = strtol(ent->d_name, NULL, 10);
        if (p <= 0 || (pid_t)p == self || kill((pid_t)p, 0) != 0) continue;
        if (fallback_pid == 0 || (pid_t)p < fallback_pid) fallback_pid = (pid_t)p;
        char path[160];
        snprintf(path, sizeof(path), "/private/tmp/ghostmac_apps/%s", ent->d_name);
        FILE* f = fopen(path, "r");
        if (f) {
            char buf[128] = {0};
            if (fgets(buf, sizeof(buf), f)) {
                if (strstr(buf, "GhostMac Desktop") != NULL || strstr(buf, "ghostmac-launcher") != NULL) {
                    desktop_pid = (pid_t)p;
                }
            }
            fclose(f);
        }
    }
    closedir(dir);
    pid_t next_pid = desktop_pid > 0 ? desktop_pid : fallback_pid;
    if (next_pid > 0) {
        ghostmac_write_focus(next_pid, 0);
    }
}

static void ghostmac_register_app(void) {
    mkdir("/private/tmp/ghostmac_apps", 0777);
    pid_t pid = getpid();
    snprintf(g_app_reg_path, sizeof(g_app_reg_path), "/private/tmp/ghostmac_apps/%d", (int)pid);
    FILE* f = fopen(g_app_reg_path, "w");
    if (f) {
        const char* pn = getprogname();
        fprintf(f, "%s\n", (pn && pn[0]) ? pn : "app");
        fclose(f);
        atexit(ghostmac_unregister_app);
    }
}

static uint32_t ghostmac_write_focus(pid_t target_pid, int record_as_self) {
    uint32_t cur_seq = 0;
    pid_t cur_pid = 0;
    read_focus_file(&cur_seq, &cur_pid);
    uint32_t next_seq = cur_seq + 1;
    char tmp_path[128];
    snprintf(tmp_path, sizeof(tmp_path), "/private/tmp/ghostmac_focus.tmp.%d", (int)getpid());
    FILE* f = fopen(tmp_path, "w");
    if (f) {
        fprintf(f, "%u %d\n", (unsigned int)next_seq, (int)target_pid);
        fclose(f);
        rename(tmp_path, "/private/tmp/ghostmac_focus.txt");
    }
    if (record_as_self) atomic_store(&g_last_focus_seq, next_seq);
    fprintf(stderr, "[scanout] focus -> pid=%d seq=%u\n", (int)target_pid, (unsigned int)next_seq);
    fflush(stderr);
    return next_seq;
}

static void activate_self_on_main(void* ctx) {
    (void)ctx;
    void* (*fn_get_class)(const char*) = dlsym(RTLD_DEFAULT, "objc_getClass");
    void* (*fn_sel)(const char*) = dlsym(RTLD_DEFAULT, "sel_registerName");
    void* (*fn_msg0)(void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    signed char (*fn_msg0_b)(void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    void (*fn_msg1_bool)(void*, void*, signed char) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    void (*fn_msg1_obj)(void*, void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    void* (*fn_msg1_idx)(void*, void*, unsigned long) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    unsigned long (*fn_msg0_ul)(void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    if (!fn_get_class || !fn_sel || !fn_msg0 || !fn_msg0_b || !fn_msg1_bool || !fn_msg1_idx || !fn_msg0_ul) return;
    void* cls = fn_get_class("NSApplication");
    void* app = cls ? fn_msg0(cls, fn_sel("sharedApplication")) : NULL;
    if (!app) return;
    fn_msg1_bool(app, fn_sel("activateIgnoringOtherApps:"), 1);
    ghostmac_backdrop_ensure();
    ghostmac_menubar_ensure();
    void* backdrop = ghostmac_backdrop_window();
    void* menubar = ghostmac_menubar_window();
    void* popup = ghostmac_popup_window();
    if (backdrop && fn_msg1_obj) fn_msg1_obj(backdrop, fn_sel("orderBack:"), NULL);
    void* wins = fn_msg0(app, fn_sel("windows"));
    unsigned long n = wins ? fn_msg0_ul(wins, fn_sel("count")) : 0;
    long (*fn_msg0_l)(void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    void* sel_idx = fn_sel("objectAtIndex:");
    void* sel_vis = fn_sel("isVisible");
    void* sel_lvl = fn_sel("level");
    void* sel_resp = fn_sel("respondsToSelector:");
    signed char (*fn_resp)(void*, void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    void* del = fn_msg0(app, fn_sel("delegate"));
    if (del && fn_resp) {
        void* sel_show_sp = fn_sel("showSearchWindow");
        if (fn_resp(del, sel_resp, sel_show_sp)) {
            fprintf(stderr, "[scanout] calling -[SPAppDelegate showSearchWindow] on focus\n");
            fflush(stderr);
            fn_msg0(del, sel_show_sp);
        }
    }
    for (unsigned long i = 0; i < n; i++) {
        void* w = fn_msg1_idx(wins, sel_idx, i);
        if (!w || w == backdrop || w == menubar || w == popup || !fn_msg0_b(w, sel_vis)) continue;
        long lvl = fn_msg0_l ? fn_msg0_l(w, sel_lvl) : 0;
        if (lvl < 0 || lvl >= 25) continue;
        if (fn_msg1_obj) fn_msg1_obj(w, fn_sel("makeKeyAndOrderFront:"), NULL);
        fn_msg0(w, fn_sel("orderFrontRegardless"));
        fn_msg0(w, fn_sel("display"));
    }
    if (backdrop && fn_msg1_obj) fn_msg1_obj(backdrop, fn_sel("orderBack:"), NULL);
    if (menubar) fn_msg0(menubar, fn_sel("orderFrontRegardless"));
    atomic_store(&g_is_active_app, 1);
    fprintf(stderr, "[scanout] activated self by focus request (pid=%d)\n", (int)getpid());
    fflush(stderr);
}

static void* g_drag_win = NULL;
static double g_drag_off_x = 0.0;
static double g_drag_off_y = 0.0;

static void dispatch_mouse_item(const struct MouseDispatch* md) {
    if (!md) return;
    void* (*fn_get_class)(const char*) = dlsym(RTLD_DEFAULT, "objc_getClass");
    void* (*fn_sel)(const char*) = dlsym(RTLD_DEFAULT, "sel_registerName");
    void* (*fn_msg0)(void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    signed char (*fn_msg0_b)(void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    long (*fn_msg0_l)(void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    unsigned long (*fn_msg0_ul)(void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    void* (*fn_msg1_idx)(void*, void*, unsigned long) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    CGRect (*fn_frame)(void*, void*) = (CGRect (*)(void*, void*))dlsym(RTLD_DEFAULT, "objc_msgSend_stret");
    void (*fn_set_origin)(void*, void*, CGPoint) = (void (*)(void*, void*, CGPoint))dlsym(RTLD_DEFAULT, "objc_msgSend");
    void* (*fn_mk_ev)(void*, void*, unsigned long, CGPoint, unsigned long, double, long, void*, long, long, float) = dlsym(RTLD_DEFAULT, "objc_msgSend");
    void (*fn_post_ev)(void*, void*, void*, signed char) = dlsym(RTLD_DEFAULT, "objc_msgSend");

    if (fn_get_class && fn_sel && fn_msg0 && fn_msg0_b && fn_msg0_l && fn_msg0_ul && fn_msg1_idx && fn_frame && fn_mk_ev && fn_post_ev) {
        void* app_cls = fn_get_class("NSApplication");
        void* ev_cls = fn_get_class("NSEvent");
        void* app = app_cls ? fn_msg0(app_cls, fn_sel("sharedApplication")) : NULL;
        if (!app || !fn_msg0_b(app, fn_sel("isActive"))) {
            return;
        }
        void* wins = fn_msg0(app, fn_sel("windows"));
        unsigned long n = wins ? fn_msg0_ul(wins, fn_sel("count")) : 0;
        double scr_h = g_disp_h;
        void* scr_cls = fn_get_class("NSScreen");
        if (scr_cls) {
            void* ms = fn_msg0(scr_cls, fn_sel("mainScreen"));
            if (ms) {
                CGRect sf = fn_frame(ms, fn_sel("frame"));
                if (sf.size.height > 0.0) scr_h = sf.size.height;
            }
        }
        double ns_x = md->cg_x;
        double ns_y = scr_h - md->cg_y;

        // Smooth native titlebar window dragging
        if (g_drag_win) {
            if (md->ev_type == 6 /* LeftMouseDragged */ && fn_set_origin) {
                CGPoint np = {ns_x - g_drag_off_x, ns_y - g_drag_off_y};
                fn_set_origin(g_drag_win, fn_sel("setFrameOrigin:"), np);
                return;
            }
            if (md->ev_type == 2 /* LeftMouseUp */) {
                g_drag_win = NULL;
                return;
            }
        }

        void* hit_win = NULL;
        CGRect hit_frame = {{0, 0}, {0, 0}};
        long hit_lvl = -999999;
        void* backdrop = ghostmac_backdrop_window();
        void* menubar = ghostmac_menubar_window();
        void* popup = ghostmac_popup_window();
        if (md->ev_type == 1 /* LeftMouseDown */) {
            if (ghostmac_menubar_handle_click(md->cg_x, md->cg_y)) {
                fprintf(stderr, "[scanout] click hit=menubar/popup (%.1f,%.1f) ev=%d\n",
                        md->cg_x, md->cg_y, (int)md->ev_num);
                fflush(stderr);
                return;
            }
        }
        void* sel_vis = fn_sel("isVisible");
        void* sel_idx = fn_sel("objectAtIndex:");
        void* sel_frame = fn_sel("frame");
        void* sel_lvl = fn_sel("level");
        // Pick highest window.level, top z-order wins ties.
        for (unsigned long i = n; i > 0; i--) {
            void* w = fn_msg1_idx(wins, sel_idx, i - 1);
            if (!w || w == backdrop || w == menubar || w == popup || !fn_msg0_b(w, sel_vis)) continue;
            CGRect f = fn_frame(w, sel_frame);
            if (ns_x >= f.origin.x && ns_x <= f.origin.x + f.size.width &&
                ns_y >= f.origin.y && ns_y <= f.origin.y + f.size.height) {
                long lvl = fn_msg0_l(w, sel_lvl);
                if (!hit_win || lvl > hit_lvl) {
                    hit_win = w;
                    hit_frame = f;
                    hit_lvl = lvl;
                }
            }
        }
        if (hit_win && hit_lvl == 0 && hit_frame.size.height >= 40.0 &&
            hit_frame.size.width < g_disp_w - 10.0 && md->ev_type == 1 /* LeftMouseDown */) {
            double lx = ns_x - hit_frame.origin.x;
            double ly = ns_y - hit_frame.origin.y;
            if (ly >= hit_frame.size.height - 24.0 && lx >= 70.0) {
                g_drag_win = hit_win;
                g_drag_off_x = lx;
                g_drag_off_y = ly;
                return;
            }
        }
        if (md->ev_type == 5 /* MouseMoved */) {
            ghostmac_backdrop_handle_hover(md->cg_x, md->cg_y);
            if (backdrop) return;
        }
        if (!hit_win && md->ev_type == 1 /* LeftMouseDown */) {
            if (ghostmac_backdrop_handle_click(md->cg_x, md->cg_y)) {
                fprintf(stderr, "[scanout] click hit=backdrop (%.1f,%.1f) ev=%d\n",
                        md->cg_x, md->cg_y, (int)md->ev_num);
                fflush(stderr);
                return;
            }
        }
        if (!hit_win && app) {
            void* kw = fn_msg0(app, fn_sel("keyWindow"));
            if (kw && kw != backdrop && fn_msg0_l(kw, sel_lvl) == 0) {
                hit_win = kw;
                hit_frame = fn_frame(hit_win, sel_frame);
                hit_lvl = 0;
            }
        }
        if (hit_win && ev_cls) {
            long wnum = fn_msg0_l(hit_win, fn_sel("windowNumber"));
            CGPoint loc = {ns_x - hit_frame.origin.x, ns_y - hit_frame.origin.y};
            if (md->ev_type == 1 /* LeftMouseDown */) {
                const char* (*fn_cls_name)(void*) = dlsym(RTLD_DEFAULT, "object_getClassName");
                const char* vcls = "(nil)";
                void* cv = fn_msg0(hit_win, fn_sel("contentView"));
                if (cv) {
                    void* sv = fn_msg0(cv, fn_sel("superview"));
                    void* rootv = sv ? sv : cv;
                    void* (*fn_hittest)(void*, void*, CGPoint) = (void* (*)(void*, void*, CGPoint))dlsym(RTLD_DEFAULT, "objc_msgSend");
                    void* hv = fn_hittest ? fn_hittest(rootv, fn_sel("hitTest:"), loc) : NULL;
                    if (hv && fn_cls_name) vcls = fn_cls_name(hv);
                }
                fprintf(stderr, "[scanout] click hit=%s view=%s wnum=%ld loc=(%.1f,%.1f) ev=%d\n",
                        fn_cls_name ? fn_cls_name(hit_win) : "?", vcls, wnum, loc.x, loc.y, (int)md->ev_num);
                fflush(stderr);
            } else if (md->ev_type == 2 /* LeftMouseUp */) {
                const char* (*fn_cls_name)(void*) = dlsym(RTLD_DEFAULT, "object_getClassName");
                fprintf(stderr, "[scanout] mouseUp hit=%s wnum=%ld loc=(%.1f,%.1f) ev=%d\n",
                        fn_cls_name ? fn_cls_name(hit_win) : "?", wnum, loc.x, loc.y, (int)md->ev_num);
                fflush(stderr);
            }
            double ts = 0.0;
            void* pi_cls = fn_get_class("NSProcessInfo");
            if (pi_cls) {
                void* pi = fn_msg0(pi_cls, fn_sel("processInfo"));
                double (*fn_uptime)(void*, void*) = (double (*)(void*, void*))dlsym(RTLD_DEFAULT, "objc_msgSend_fpret");
                if (pi && fn_uptime) ts = fn_uptime(pi, fn_sel("systemUptime"));
            }
            float pressure = (md->ev_type == 1 || md->ev_type == 3 || md->ev_type == 6 || md->ev_type == 7) ? 1.0f : 0.0f;
            long clicks = (md->ev_type == 1 || md->ev_type == 2 || md->ev_type == 3 || md->ev_type == 4) ? 1 : 0;
            void* ev = fn_mk_ev(
                ev_cls,
                fn_sel("mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:"),
                (unsigned long)md->ev_type, loc, 0ul, ts, wnum, NULL, (long)md->ev_num, clicks, pressure);
            if (ev) fn_post_ev(app, fn_sel("postEvent:atStart:"), ev, 0);
        }
    }
}

static void dispatch_mouse_on_main(void* ctx) {
    struct MouseDispatch* md = (struct MouseDispatch*)ctx;
    if (!md) return;
    dispatch_mouse_item(md);
    free(md);
}

static void drain_mouse_queue_on_main(void* info) {
    (void)info;
    for (;;) {
        struct MouseDispatch item;
        int has_item = 0;
        pthread_mutex_lock(&g_mouse_q_lock);
        if (g_mouse_q_tail != g_mouse_q_head) {
            item = g_mouse_q[g_mouse_q_tail];
            g_mouse_q_tail = (g_mouse_q_tail + 1) % 64;
            has_item = 1;
        }
        pthread_mutex_unlock(&g_mouse_q_lock);
        if (!has_item) break;
        dispatch_mouse_item(&item);
    }
}

static void init_mouse_runloop_source(void* cf) {
    if (!cf || g_mouse_src) return;
    void* (*fn_rl_main)(void) = dlsym(cf, "CFRunLoopGetMain");
    void* (*fn_src_create)(void*, long, struct GhostMacCFRLSourceCtx*) = dlsym(cf, "CFRunLoopSourceCreate");
    void (*fn_rl_add)(void*, void*, const void*) = dlsym(cf, "CFRunLoopAddSource");
    g_fn_src_signal = dlsym(cf, "CFRunLoopSourceSignal");
    g_fn_rl_wakeup = dlsym(cf, "CFRunLoopWakeUp");
    void** p_common_modes = dlsym(cf, "kCFRunLoopCommonModes");
    if (!fn_rl_main || !fn_src_create || !fn_rl_add || !g_fn_src_signal || !g_fn_rl_wakeup || !p_common_modes || !*p_common_modes) {
        return;
    }
    void* rl = fn_rl_main();
    if (!rl) return;
    struct GhostMacCFRLSourceCtx ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.perform = drain_mouse_queue_on_main;
    void* src = fn_src_create(NULL, 0, &ctx);
    if (!src) return;
    fn_rl_add(rl, src, *p_common_modes);
    g_main_rl = rl;
    g_mouse_src = src;
}

static void* pointer_thread(void* arg) {
    void* cg = arg;
    int (*fn_warp)(CGPoint) = dlsym(cg, "CGWarpMouseCursorPosition");
    int (*fn_assoc)(int) = dlsym(cg, "CGAssociateMouseAndMouseCursorPosition");
    void (*fn_suppress)(void*, double) = dlsym(cg, "CGEventSourceSetLocalEventsSuppressionInterval");
    void* (*fn_ev_src)(int32_t) = dlsym(cg, "CGEventSourceCreate");
    void (*fn_dispatch_async_f)(void*, void*, void(*)(void*)) = dlsym(RTLD_DEFAULT, "dispatch_async_f");
    void* main_q = dlsym(RTLD_DEFAULT, "_dispatch_main_q");
    void* cf = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", RTLD_LAZY | RTLD_GLOBAL);
    void (*fn_cf_rel)(void*) = cf ? dlsym(cf, "CFRelease") : NULL;
    if (!fn_warp) return NULL;
    if (g_is_scanout_owner) {
        if (fn_suppress) {
            fn_suppress(NULL, 0.0);
            if (fn_ev_src) {
                void* src = fn_ev_src(1);
                if (src) {
                    fn_suppress(src, 0.0);
                    if (fn_cf_rel) fn_cf_rel(src);
                }
            }
        }
        if (fn_assoc) fn_assoc(1);
    }

    struct GhostMacPtrShm* shm = NULL;
    uint32_t last_seq = 0;
    uint32_t last_btns = 0;
    int32_t ev_num = 0;
    double last_x = -1.0, last_y = -1.0;
    double last_hover_x = -1000.0, last_hover_y = -1000.0;
    int64_t last_hover_ms = 0;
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
            uint32_t btns = shm->buttons;
            double x = shm->x < 0.0f ? 0.0 : (shm->x > 1.0f ? 1.0 : shm->x);
            double y = shm->y < 0.0f ? 0.0 : (shm->y > 1.0f ? 1.0 : shm->y);
            CGPoint pt = {x * g_disp_w, y * g_disp_h};
            if (g_is_scanout_owner && (x != last_x || y != last_y)) {
                last_x = x; last_y = y;
                fn_warp(pt);
                if (fn_assoc) fn_assoc(1);
            }
            uint32_t ev_type = 5;  // NSEventTypeMouseMoved
            if ((btns & 1) && !(last_btns & 1)) ev_type = 1;       // LeftMouseDown
            else if (!(btns & 1) && (last_btns & 1)) ev_type = 2;  // LeftMouseUp
            else if ((btns & 2) && !(last_btns & 2)) ev_type = 3;  // RightMouseDown
            else if (!(btns & 2) && (last_btns & 2)) ev_type = 4;  // RightMouseUp
            else if (btns & 1) ev_type = 6;                        // LeftMouseDragged
            else if (btns & 2) ev_type = 7;                        // RightMouseDragged
            last_btns = btns;
            if (atomic_load(&g_is_active_app)) {
                int should_send = 0;
                if (ev_type == 5) {
                    struct timespec ts;
                    clock_gettime(CLOCK_MONOTONIC, &ts);
                    int64_t now_ms = (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
                    if ((fabs(pt.x - last_hover_x) >= 4.0 || fabs(pt.y - last_hover_y) >= 4.0) &&
                        (now_ms - last_hover_ms) >= 50) {
                        last_hover_x = pt.x;
                        last_hover_y = pt.y;
                        last_hover_ms = now_ms;
                        should_send = 1;
                    }
                } else {
                    if (ev_type == 1 || ev_type == 3) ev_num++;
                    should_send = 1;
                }
                if (should_send) {
                    struct MouseDispatch item;
                    item.ev_type = ev_type;
                    item.cg_x = pt.x;
                    item.cg_y = pt.y;
                    item.ev_num = ev_num;
                    if (g_mouse_src && g_main_rl && g_fn_src_signal && g_fn_rl_wakeup) {
                        pthread_mutex_lock(&g_mouse_q_lock);
                        int next_h = (g_mouse_q_head + 1) % 64;
                        if (next_h != g_mouse_q_tail) {
                            g_mouse_q[g_mouse_q_head] = item;
                            g_mouse_q_head = next_h;
                        }
                        pthread_mutex_unlock(&g_mouse_q_lock);
                        g_fn_src_signal(g_mouse_src);
                        g_fn_rl_wakeup(g_main_rl);
                    } else if (fn_dispatch_async_f && main_q) {
                        struct MouseDispatch* md = (struct MouseDispatch*)malloc(sizeof(*md));
                        if (md) {
                            *md = item;
                            fn_dispatch_async_f(main_q, md, dispatch_mouse_on_main);
                        }
                    }
                }
            }
        }
        usleep((g_is_scanout_owner || atomic_load(&g_is_active_app)) ? 4000 : 25000);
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
        long (*fn_msg0_l)(void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
        void* sel_lvl = fn_sel("level");
        void* backdrop = ghostmac_backdrop_window();
        void* menubar = ghostmac_menubar_window();
        void* popup = ghostmac_popup_window();
        int has_visible = 0;
        for (unsigned long i = 0; i < n; i++) {
            void* w = fn_msg1_idx(wins, sel_idx, i);
            if (!w || w == backdrop || w == menubar || w == popup || !fn_msg0_b(w, sel_vis)) continue;
            long lvl = fn_msg0_l ? fn_msg0_l(w, sel_lvl) : 0;
            if (lvl < 0 || lvl >= 25) continue;
            has_visible = 1;
            if (g_activated) {
                void* fr = fn_msg0(w, sel_fr);
                if (fr && fn_resp && fn_resp(fr, sel_resp, sel_snd)) {
                    fn_msg1_bool(fr, sel_snd, 1);
                }
                fn_msg0(w, sel_disp);
            }
        }
        if (g_activated && has_visible) {
            ghostmac_backdrop_ensure();
            backdrop = ghostmac_backdrop_window();
            if (backdrop) {
                void (*fn_msg1_obj)(void*, void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
                if (fn_msg1_obj) fn_msg1_obj(backdrop, fn_sel("orderBack:"), NULL);
            }
            ghostmac_menubar_ensure();
            menubar = ghostmac_menubar_window();
            if (menubar) {
                fn_msg0(menubar, fn_sel("orderFrontRegardless"));
            }
        }
        g_ticks++;
        if (app) {
            atomic_store(&g_is_active_app, fn_msg0_b(app, fn_sel("isActive")) ? 1 : 0);
        }
        if (app && !g_activated && (has_visible || g_ticks >= 15)) {
            g_activated = 1;
            fn_msg1_bool(app, fn_sel("activateIgnoringOtherApps:"), 1);
            atomic_store(&g_is_active_app, 1);
            ghostmac_write_focus(getpid(), 1);
        }
        if (app && (g_ticks == 15 || g_ticks == 25 || g_ticks == 35)) {
            const char* (*fn_cls_name)(void*) = dlsym(RTLD_DEFAULT, "object_getClassName");
            void* del = fn_msg0(app, fn_sel("delegate"));
            const char* dname = (del && fn_cls_name) ? fn_cls_name(del) : "(nil)";
            fprintf(stderr, "[scanout] tick=%d wins=%lu visible=%d activated=%d delegate=%s\n",
                    g_ticks, n, has_visible, g_activated, dname);
            fflush(stderr);
            if (!has_visible && g_ticks == 15 && del && fn_resp) {
                void* sel_show_sp = fn_sel("showSearchWindow");
                void* sel_reopen = fn_sel("applicationShouldHandleReopen:hasVisibleWindows:");
                if (fn_resp(del, sel_resp, sel_show_sp)) {
                    fprintf(stderr, "[scanout] calling -[SPAppDelegate showSearchWindow]\n");
                    fflush(stderr);
                    fn_msg0(del, sel_show_sp);
                } else if (!g_reopened && fn_resp(del, sel_resp, sel_reopen)) {
                    signed char (*fn_reopen)(void*, void*, void*, signed char) = dlsym(RTLD_DEFAULT, "objc_msgSend");
                    g_reopened = 1;
                    fprintf(stderr, "[scanout] calling applicationShouldHandleReopen:hasVisibleWindows:NO\n");
                    fflush(stderr);
                    fn_reopen(del, sel_reopen, app, 0);
                }
            } else if (!has_visible && g_ticks == 25 && del && fn_resp) {
                void* sel_untitled = fn_sel("applicationOpenUntitledFile:");
                if (fn_resp(del, sel_resp, sel_untitled)) {
                    signed char (*fn_open)(void*, void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
                    fprintf(stderr, "[scanout] calling applicationOpenUntitledFile:\n");
                    fflush(stderr);
                    fn_open(del, sel_untitled, app);
                } else {
                    signed char (*fn_send_act)(void*, void*, void*, void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
                    fprintf(stderr, "[scanout] sending newDocument: action\n");
                    fflush(stderr);
                    fn_send_act(app, fn_sel("sendAction:to:from:"), fn_sel("newDocument:"), NULL, NULL);
                }
            } else if (g_ticks == 35) {
                CGRect (*fn_frame)(void*, void*) = (CGRect (*)(void*, void*))dlsym(RTLD_DEFAULT, "objc_msgSend_stret");
                long (*fn_msg0_l)(void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
                double (*fn_fpret)(void*, void*) = (double (*)(void*, void*))dlsym(RTLD_DEFAULT, "objc_msgSend_fpret");
                void (*fn_msg1_obj)(void*, void*, void*) = dlsym(RTLD_DEFAULT, "objc_msgSend");
                void (*fn_msg1_d)(void*, void*, double) = (void (*)(void*, void*, double))dlsym(RTLD_DEFAULT, "objc_msgSend");
                void* sel_frame = fn_sel("frame");
                void* sel_lvl = fn_sel("level");
                void* sel_alpha = fn_sel("alphaValue");
                void* sel_space = fn_sel("isOnActiveSpace");
                void* sel_key = fn_sel("isKeyWindow");
                void* sel_wnum = fn_sel("windowNumber");
                for (unsigned long i = 0; i < n && i < 12; i++) {
                    void* w = fn_msg1_idx(wins, sel_idx, i);
                    if (!w || w == backdrop || w == menubar || w == popup) continue;
                    int vis = fn_msg0_b(w, sel_vis) ? 1 : 0;
                    int spc = fn_msg0_b(w, sel_space) ? 1 : 0;
                    int key = fn_msg0_b(w, sel_key) ? 1 : 0;
                    long lvl = fn_msg0_l(w, sel_lvl);
                    long wnum = fn_msg0_l(w, sel_wnum);
                    double alpha = fn_fpret ? fn_fpret(w, sel_alpha) : -1.0;
                    const char* wcls = fn_cls_name ? fn_cls_name(w) : "?";
                    if (fn_frame) {
                        CGRect f = fn_frame(w, sel_frame);
                        fprintf(stderr, "[scanout] win[%lu] cls=%s wnum=%ld vis=%d spc=%d key=%d lvl=%ld alpha=%.2f frame=(%.0f,%.0f %.0fx%.0f)\n",
                                i, wcls, wnum, vis, spc, key, lvl, alpha, f.origin.x, f.origin.y, f.size.width, f.size.height);
                    }
                    if (vis && lvl >= 0 && lvl < 25) {
                        if (fn_msg1_d && alpha < 0.99) fn_msg1_d(w, fn_sel("setAlphaValue:"), 1.0);
                        if (fn_msg1_obj) fn_msg1_obj(w, fn_sel("makeKeyAndOrderFront:"), NULL);
                        fn_msg0(w, fn_sel("orderFrontRegardless"));
                        fn_msg0(w, fn_sel("display"));
                    }
                }
                fflush(stderr);
            }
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
    if (!d) {
        fprintf(stderr, "[scanout] CGMainDisplayID failed\n"); fflush(stderr);
        return NULL;
    }
    fprintf(stderr, "[scanout] main display=%u %zux%zu\n", d, fn_w(d), fn_h(d)); fflush(stderr);

    int lock_fd = open("/private/tmp/ghostmac_scanout.lock", O_CREAT | O_RDWR, 0666);
    int is_scanout_owner = (lock_fd >= 0 && flock(lock_fd, LOCK_EX | LOCK_NB) == 0) ? 1 : 0;
    g_is_scanout_owner = is_scanout_owner;
    if (!is_scanout_owner && lock_fd >= 0) {
        close(lock_fd);
        lock_fd = -1;
    }
    ghostmac_register_app();
    {
        uint32_t init_seq = 0;
        pid_t init_pid = 0;
        read_focus_file(&init_seq, &init_pid);
        atomic_store(&g_last_focus_seq, init_seq);
    }
    fprintf(stderr, "[scanout] role=%s pid=%d\n", is_scanout_owner ? "primary-owner" : "secondary-app", (int)getpid());
    fflush(stderr);

    if (is_scanout_owner) {
        // primary owner runs continuous scanout loop
    }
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
    init_mouse_runloop_source(cf);
    pthread_t pth;
    if (pthread_create(&pth, NULL, pointer_thread, cg) == 0) pthread_detach(pth);

    CGRect bounds = {{0.0, 0.0}, {g_disp_w, g_disp_h}};
    pid_t my_pid = getpid();
    for (int iter = 0;; iter++) {
        uint32_t fseq = 0;
        pid_t fpid = 0;
        if (read_focus_file(&fseq, &fpid)) {
            uint32_t seen = atomic_load(&g_last_focus_seq);
            if (fseq != seen) {
                atomic_store(&g_last_focus_seq, fseq);
                if (fpid == my_pid && fn_dispatch_async_f && main_q) {
                    fn_dispatch_async_f(main_q, NULL, activate_self_on_main);
                }
            }
        }
        // Catalina TCC restricts CGWindowListCreateImage to the Menu Bar + calling process's windows,
        // so strictly the currently focused app runs scanout (zero overwrites, zero extra CPU).
        int is_focused = (fpid > 0) ? (fpid == my_pid) : is_scanout_owner;
        if (fn_dispatch_async_f && main_q && (g_activated || (iter % 5) == 4)) {
            int expected = 0;
            if (atomic_compare_exchange_strong(&g_tick_pending, &expected, 1)) {
                fn_dispatch_async_f(main_q, NULL, tick_main_ui);
            }
        }
        if (is_focused) {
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
        }
        usleep(is_focused ? 120000 : 180000);
    }
    return NULL;
}

static signed char ghostmac_ret_yes(void* self, void* cmd) {
    (void)self;
    (void)cmd;
    return 1;
}

__attribute__((constructor))
static void ghostmac_scanout_init(void) {
    unsetenv("DYLD_INSERT_LIBRARIES");
    fprintf(stderr, "[scanout] constructor loaded\n"); fflush(stderr);
    void* (*fn_get_class)(const char*) = dlsym(RTLD_DEFAULT, "objc_getClass");
    void* (*fn_sel)(const char*) = dlsym(RTLD_DEFAULT, "sel_registerName");
    void* (*fn_cls_method)(void*, void*) = dlsym(RTLD_DEFAULT, "class_getClassMethod");
    void* (*fn_set_imp)(void*, void*) = dlsym(RTLD_DEFAULT, "method_setImplementation");
    if (fn_get_class && fn_sel && fn_cls_method && fn_set_imp) {
        void* tt_cls = fn_get_class("TTApplication");
        if (tt_cls) {
            void* m = fn_cls_method(tt_cls, fn_sel("isRunningInInstallEnvironment"));
            if (m) {
                fn_set_imp(m, (void*)ghostmac_ret_yes);
                fprintf(stderr, "[scanout] patched +[TTApplication isRunningInInstallEnvironment] -> YES\n");
                fflush(stderr);
            }
        }
    }
    pthread_t th;
    pthread_create(&th, NULL, scanout_thread, NULL);
    pthread_detach(th);
}
