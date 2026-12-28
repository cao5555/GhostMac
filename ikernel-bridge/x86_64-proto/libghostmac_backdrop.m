// SPDX-License-Identifier: MITNC-1.0
// GhostMac Phase 4 (M4.32): In-process Catalina Wallpaper & Interactive 10-Icon Dock + Trash Backdrop
// Zero DSMOS bypass — injected via libghostmac_scanout.dylib so every unsandboxed Catalina app
// (including GhostMac Files.app) floats over the Catalina Island wallpaper, authentic Dock icons,
// running dots, hover tooltips, Trash slot, and live clock pill.

#import "ghostmac_dock_common.h"

static BOOL is_backdrop_excluded_process(void) {
    static int s_cached = -1;
    if (s_cached >= 0) return s_cached ? YES : NO;
    const char* pn = getprogname();
    if (pn && (strstr(pn, "GhostMac Desktop") != NULL || strstr(pn, "ghostmac-launcher") != NULL)) {
        s_cached = 1;
        return YES;
    }
    if (NSClassFromString(@"NSApplication") == nil) {
        s_cached = 1;
        return YES;
    }
    NSString* bid = [NSBundle mainBundle].bundleIdentifier;
    if (bid && [bid isEqualToString:@"com.ghostmac.Desktop"]) {
        s_cached = 1;
        return YES;
    }
    s_cached = 0;
    return NO;
}

@interface GhostMacBackdropWindow : NSWindow
@end

@implementation GhostMacBackdropWindow
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface GhostMacBackdropView : NSView {
    NSImage* _wallpaper;
    NSMutableArray<NSImage*>* _icons;
    NSImage* _trashIcon;
    struct GhostMacDockLayout _layout;
    BOOL _running[16];
    int _hoverSlot;
    NSString* _clockText;
    NSTimer* _pollTimer;
}
- (int)handleClickAtWindowPoint:(NSPoint)pt;
- (void)handleHoverAtWindowPoint:(NSPoint)pt;
@end

@implementation GhostMacBackdropView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _hoverSlot = -1;
        _wallpaper = [[NSImage alloc] initWithContentsOfFile:@"/usr/local/share/catalina-wallpaper.jpg"];
        _icons = [NSMutableArray arrayWithCapacity:kDockAppCount];
        for (int i = 0; i < kDockAppCount; i++) {
            NSString* path = [NSString stringWithUTF8String:kDockApps[i].bundlePath];
            NSString* fb = kDockApps[i].fallbackIcns ? [NSString stringWithUTF8String:kDockApps[i].fallbackIcns] : nil;
            [_icons addObject:ghostmac_load_icon(path, fb)];
        }
        _trashIcon = ghostmac_load_icon(nil, [NSString stringWithUTF8String:kDockTrashIcns]);
        _clockText = ghostmac_formatted_clock();
        ghostmac_compute_dock_layout(frameRect, _clockText, &_layout);
        [self updateRunningStates:nil];
        _pollTimer = [NSTimer timerWithTimeInterval:1.0
                                            target:self
                                          selector:@selector(updateRunningStates:)
                                          userInfo:nil
                                           repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:_pollTimer forMode:NSRunLoopCommonModes];
    }
    return self;
}

- (void)dealloc {
    [_pollTimer invalidate];
}

- (void)updateRunningStates:(NSTimer*)timer {
    (void)timer;
    BOOL changed = NO;
    for (int i = 0; i < kDockAppCount; i++) {
        BOOL now = ghostmac_is_app_running(kDockApps[i].procMatch);
        if (now != _running[i]) {
            _running[i] = now;
            changed = YES;
        }
    }
    NSString* clk = ghostmac_formatted_clock();
    if (![_clockText isEqualToString:clk]) {
        _clockText = clk;
        changed = YES;
    }
    if (changed) [self setNeedsDisplay:YES];
}

- (void)drawWallpaperInRect:(NSRect)bounds {
    if (_wallpaper && _wallpaper.size.width > 1.0 && _wallpaper.size.height > 1.0) {
        CGFloat imgAspect = _wallpaper.size.width / _wallpaper.size.height;
        CGFloat dstAspect = bounds.size.width / bounds.size.height;
        NSRect drawRect = bounds;
        if (imgAspect > dstAspect) {
            CGFloat newW = bounds.size.height * imgAspect;
            drawRect = NSMakeRect((bounds.size.width - newW) * 0.5, 0, newW, bounds.size.height);
        } else {
            CGFloat newH = bounds.size.width / imgAspect;
            drawRect = NSMakeRect(0, (bounds.size.height - newH) * 0.5, bounds.size.width, newH);
        }
        [_wallpaper drawInRect:drawRect
                      fromRect:NSZeroRect
                     operation:NSCompositingOperationCopy
                      fraction:1.0];
    } else {
        NSGradient* grad = [[NSGradient alloc]
            initWithStartingColor:[NSColor colorWithCalibratedRed:0.06 green:0.13 blue:0.28 alpha:1.0]
                      endingColor:[NSColor colorWithCalibratedRed:0.14 green:0.35 blue:0.56 alpha:1.0]];
        [grad drawInRect:bounds angle:90.0];
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    [self drawWallpaperInRect:b];
    ghostmac_compute_dock_layout(b, _clockText, &_layout);
    ghostmac_draw_dock_chrome(b, _clockText, _icons, _trashIcon, _running, _hoverSlot, &_layout);
}

- (void)handleHoverAtWindowPoint:(NSPoint)pt {
    ghostmac_compute_dock_layout(self.bounds, _clockText, &_layout);
    int slot = ghostmac_dock_hit_slot(pt, &_layout);
    if (slot != _hoverSlot) {
        _hoverSlot = slot;
        [self setNeedsDisplay:YES];
    }
}

- (int)handleClickAtWindowPoint:(NSPoint)pt {
    ghostmac_compute_dock_layout(self.bounds, _clockText, &_layout);
    if (NSPointInRect(pt, NSInsetRect(_layout.badgeRect, -8.0, -8.0))) {
        ghostmac_spawn_bg("/usr/local/bin/ghostmac-switch", "next", NULL);
        return 1;
    }
    int slot = ghostmac_dock_hit_slot(pt, &_layout);
    if (slot >= 0) {
        const char* label = (slot == kDockAppCount) ? "Trash" : kDockApps[slot].name;
        fprintf(stderr, "[backdrop] dock click '%s' slot=%d at (%.1f,%.1f)\n", label, slot, pt.x, pt.y);
        fflush(stderr);
        ghostmac_dock_activate_slot(slot);
        return 1;
    }
    return 0;
}

@end

static GhostMacBackdropWindow* g_backdrop_win = nil;
static GhostMacBackdropView* g_backdrop_view = nil;

void* ghostmac_backdrop_window(void) {
    return (__bridge void*)g_backdrop_win;
}

void ghostmac_backdrop_ensure(void) {
    if (is_backdrop_excluded_process()) return;
    if (g_backdrop_win) {
        [g_backdrop_win orderBack:nil];
        return;
    }
    @autoreleasepool {
        NSApplication* app = [NSApplication sharedApplication];
        if (!app) return;
        NSScreen* scr = [NSScreen mainScreen];
        NSRect full = scr ? scr.frame : NSMakeRect(0, 0, 3072, 1920);
        CGFloat menuH = 22.0;
        NSRect winRect = NSMakeRect(0, 0, full.size.width, full.size.height - menuH);
        GhostMacBackdropWindow* win = [[GhostMacBackdropWindow alloc]
            initWithContentRect:winRect
                      styleMask:NSWindowStyleMaskBorderless
                        backing:NSBackingStoreBuffered
                          defer:NO];
        win.level = -1;
        win.opaque = YES;
        win.hasShadow = NO;
        win.releasedWhenClosed = NO;
        win.hidesOnDeactivate = NO;
        win.canHide = NO;
        win.ignoresMouseEvents = YES;
        win.backgroundColor = [NSColor blackColor];

        GhostMacBackdropView* view = [[GhostMacBackdropView alloc]
            initWithFrame:NSMakeRect(0, 0, winRect.size.width, winRect.size.height)];
        win.contentView = view;
        g_backdrop_win = win;
        g_backdrop_view = view;
        [win orderBack:nil];
        [win display];
        fprintf(stderr, "[backdrop] initialized %.0fx%.0f level=-1 for pid=%d (%s)\n",
                winRect.size.width, winRect.size.height, (int)getpid(), getprogname() ?: "?");
        fflush(stderr);
    }
}

void ghostmac_backdrop_handle_hover(double cg_x, double cg_y) {
    if (!g_backdrop_win || !g_backdrop_view) return;
    @autoreleasepool {
        NSScreen* scr = g_backdrop_win.screen ?: [NSScreen mainScreen];
        double scr_h = scr ? scr.frame.size.height : 1920.0;
        NSPoint winPt = NSMakePoint(cg_x - g_backdrop_win.frame.origin.x,
                                    (scr_h - cg_y) - g_backdrop_win.frame.origin.y);
        [g_backdrop_view handleHoverAtWindowPoint:winPt];
    }
}

int ghostmac_backdrop_handle_click(double cg_x, double cg_y) {
    if (!g_backdrop_win || !g_backdrop_view) return 0;
    @autoreleasepool {
        NSScreen* scr = g_backdrop_win.screen ?: [NSScreen mainScreen];
        double scr_h = scr ? scr.frame.size.height : 1920.0;
        NSPoint winPt = NSMakePoint(cg_x - g_backdrop_win.frame.origin.x,
                                    (scr_h - cg_y) - g_backdrop_win.frame.origin.y);
        return [g_backdrop_view handleClickAtWindowPoint:winPt];
    }
}
