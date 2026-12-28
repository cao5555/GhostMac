// SPDX-License-Identifier: MITNC-1.0
// GhostMac Phase 4 (M4.33): In-process Catalina Wallpaper/Dock Backdrop (level=-1)
// AND Native Top-Right System Menu Bar Extras Overlay (NSStatusWindowLevel=25).
// Zero DSMOS bypass — renders authentic Catalina Menu Bar extras (App Switcher, Wi-Fi,
// 100% + Battery, live local clock, Spotlight) directly inside the native 22px white Menu Bar
// across EVERY AppKit process (including GhostMac Desktop.app and GhostMac Files.app).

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

// =============================================================================
// 1. Native Top-Right System Menu Bar Extras Overlay (NSStatusWindowLevel = 25)
// =============================================================================

@interface GhostMacMenuBarWindow : NSWindow
@end

@implementation GhostMacMenuBarWindow
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
- (NSRect)constrainFrameRect:(NSRect)frameRect toScreen:(NSScreen*)screen {
    (void)screen;
    return frameRect;
}
@end

@interface GhostMacMenuBarView : NSView {
    NSString* _clockText;
    BOOL _showDate;
    NSTimer* _clockTimer;
    BOOL _loggedLayout;
    NSRect _switcherRect;
    NSRect _wifiRect;
    NSRect _batteryRect;
    NSRect _clockRect;
    NSRect _spotlightRect;
}
- (int)handleClickAtWindowPoint:(NSPoint)pt;
@end

@implementation GhostMacMenuBarView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _showDate = NO;
        _clockText = ghostmac_formatted_menubar_clock(_showDate);
        _clockTimer = [NSTimer timerWithTimeInterval:1.0
                                             target:self
                                           selector:@selector(tickClock:)
                                           userInfo:nil
                                            repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:_clockTimer forMode:NSRunLoopCommonModes];
    }
    return self;
}

- (void)dealloc {
    [_clockTimer invalidate];
}

- (void)tickClock:(NSTimer*)timer {
    (void)timer;
    NSString* now = ghostmac_formatted_menubar_clock(_showDate);
    if (![_clockText isEqualToString:now]) {
        _clockText = now;
        [self display];
    }
}

- (void)drawSpotlightAtRightX:(CGFloat)rightX ink:(NSColor*)ink {
    // 1. Spotlight magnifying glass (rightmost icon)
    CGFloat cx = rightX - 9.0;
    CGFloat cy = 12.2;
    CGFloat r = 4.6;
    [ink setStroke];
    NSBezierPath* lens = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - r, cy - r, r * 2.0, r * 2.0)];
    lens.lineWidth = 1.5;
    [lens stroke];

    NSBezierPath* handle = [NSBezierPath bezierPath];
    [handle moveToPoint:NSMakePoint(cx + r * 0.72, cy - r * 0.72)];
    [handle lineToPoint:NSMakePoint(cx + r * 0.72 + 4.3, cy - r * 0.72 - 4.3)];
    handle.lineWidth = 1.65;
    handle.lineCapStyle = NSLineCapStyleRound;
    [handle stroke];
}

- (void)drawBatteryAtRightX:(CGFloat)rightX ink:(NSColor*)ink {
    // Terminal nub on right
    [ink setFill];
    NSRect nub = NSMakeRect(rightX - 1.8, 9.0, 1.8, 4.0);
    [[NSBezierPath bezierPathWithRoundedRect:nub xRadius:0.7 yRadius:0.7] fill];

    // Battery body (21 x 10)
    NSRect body = NSMakeRect(rightX - 2.6 - 21.0, 6.0, 21.0, 10.0);
    NSBezierPath* outline = [NSBezierPath bezierPathWithRoundedRect:body xRadius:2.2 yRadius:2.2];
    [[ink colorWithAlphaComponent:0.55] setStroke];
    outline.lineWidth = 1.05;
    [outline stroke];

    // Full charge fill bar
    NSRect fillRect = NSInsetRect(body, 2.0, 2.0);
    [ink setFill];
    [[NSBezierPath bezierPathWithRoundedRect:fillRect xRadius:1.0 yRadius:1.0] fill];
}

- (void)drawWifiAtCenterX:(CGFloat)cx ink:(NSColor*)ink {
    CGFloat cy = 6.2;
    [ink setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 1.5, cy - 0.5, 3.0, 3.0)] fill];

    [ink setStroke];
    const CGFloat radii[3] = {4.8, 8.2, 11.6};
    for (int i = 0; i < 3; i++) {
        NSBezierPath* arc = [NSBezierPath bezierPath];
        [arc appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy + 0.5)
                                        radius:radii[i]
                                    startAngle:48.0
                                      endAngle:132.0
                                     clockwise:NO];
        arc.lineWidth = 1.55;
        arc.lineCapStyle = NSLineCapStyleRound;
        [arc stroke];
    }
}

- (void)drawAppSwitcherAtCenterX:(CGFloat)cx ink:(NSColor*)ink {
    // Overlapping dual-window monochrome icon matching Catalina Menu Bar weight
    [ink setStroke];
    NSRect backWin = NSMakeRect(cx - 4.0, 8.2, 11.0, 7.6);
    NSBezierPath* bp = [NSBezierPath bezierPathWithRoundedRect:backWin xRadius:1.4 yRadius:1.4];
    bp.lineWidth = 1.25;
    [[ink colorWithAlphaComponent:0.65] setStroke];
    [bp stroke];

    // Clear cutout for front window
    NSRect frontWin = NSMakeRect(cx - 7.0, 5.6, 11.0, 7.6);
    [[NSColor colorWithCalibratedRed:0.984 green:0.988 blue:0.984 alpha:1.0] setFill];
    NSRectFill(NSInsetRect(frontWin, -0.4, -0.4));
    [ink setStroke];
    NSBezierPath* fp = [NSBezierPath bezierPathWithRoundedRect:frontWin xRadius:1.4 yRadius:1.4];
    fp.lineWidth = 1.3;
    [fp stroke];

    // Subtle titlebar stripe inside front window
    [ink setFill];
    NSRectFill(NSMakeRect(frontWin.origin.x + 1.5, frontWin.origin.y + frontWin.size.height - 2.6, frontWin.size.width - 3.0, 1.3));
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    [[NSColor clearColor] setFill];
    NSRectFill(b);

    NSColor* ink = [NSColor colorWithCalibratedWhite:0.08 alpha:0.92];
    NSDictionary* clockAttrs = @{
        NSFontAttributeName: [NSFont menuBarFontOfSize:14.0],
        NSForegroundColorAttributeName: ink
    };
    NSDictionary* pctAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:12.0 weight:NSFontWeightRegular],
        NSForegroundColorAttributeName: ink
    };

    CGFloat rightEdge = b.size.width - 14.0;

    // 1. Spotlight (rightmost)
    [self drawSpotlightAtRightX:rightEdge ink:ink];
    _spotlightRect = NSMakeRect(rightEdge - 22.0, 0.0, 32.0, b.size.height);
    rightEdge -= 30.0;

    // 2. Native Clock ("Tue 07:08" or "Dec 29  07:08")
    NSString* clk = _clockText ?: ghostmac_formatted_menubar_clock(_showDate);
    NSSize clkSize = [clk sizeWithAttributes:clockAttrs];
    CGFloat clkX = rightEdge - clkSize.width;
    [clk drawAtPoint:NSMakePoint(clkX, 3.0) withAttributes:clockAttrs];
    _clockRect = NSMakeRect(clkX - 8.0, 0.0, clkSize.width + 16.0, b.size.height);
    rightEdge = clkX - 18.0;

    // 3. Battery icon + "100%"
    [self drawBatteryAtRightX:rightEdge ink:ink];
    NSString* pct = @"100%";
    NSSize pctSize = [pct sizeWithAttributes:pctAttrs];
    CGFloat pctX = rightEdge - 27.0 - pctSize.width;
    [pct drawAtPoint:NSMakePoint(pctX, 4.0) withAttributes:pctAttrs];
    _batteryRect = NSMakeRect(pctX - 6.0, 0.0, (rightEdge - pctX) + 12.0, b.size.height);
    rightEdge = pctX - 20.0;

    // 4. Wi-Fi icon
    CGFloat wifiCX = rightEdge - 9.0;
    [self drawWifiAtCenterX:wifiCX ink:ink];
    _wifiRect = NSMakeRect(wifiCX - 14.0, 0.0, 28.0, b.size.height);
    rightEdge = wifiCX - 26.0;

    // 5. App Switcher dual-window icon
    CGFloat swCX = rightEdge - 8.0;
    [self drawAppSwitcherAtCenterX:swCX ink:ink];
    _switcherRect = NSMakeRect(swCX - 14.0, 0.0, 28.0, b.size.height);

    if (!_loggedLayout && self.window) {
        NSScreen* scr = self.window.screen ?: [NSScreen mainScreen];
        CGFloat sw = scr ? scr.frame.size.width : 3072.0;
        CGFloat sh = scr ? scr.frame.size.height : 1920.0;
        CGFloat ox = self.window.frame.origin.x;
        fprintf(stderr, "[menubar] items norm: switcher=(%.4f,%.4f) wifi=(%.4f,%.4f) battery=(%.4f,%.4f) clock=(%.4f,%.4f) spotlight=(%.4f,%.4f)\n",
                (ox + NSMidX(_switcherRect)) / sw, 11.0 / sh,
                (ox + NSMidX(_wifiRect)) / sw, 11.0 / sh,
                (ox + NSMidX(_batteryRect)) / sw, 11.0 / sh,
                (ox + NSMidX(_clockRect)) / sw, 11.0 / sh,
                (ox + NSMidX(_spotlightRect)) / sw, 11.0 / sh);
        fflush(stderr);
        _loggedLayout = YES;
    }
}

- (void)openOrSwitchAppName:(const char*)name procMatch:(const char*)match {
    if (ghostmac_is_app_running(match)) {
        ghostmac_spawn_bg("/usr/local/bin/ghostmac-switch", name, NULL);
    } else {
        ghostmac_spawn_bg("/usr/local/bin/ghostmac-open", name, NULL);
    }
}

- (int)handleClickAtWindowPoint:(NSPoint)pt {
    if (NSPointInRect(pt, _spotlightRect)) {
        fprintf(stderr, "[menubar] click spotlight -> Files\n"); fflush(stderr);
        [self openOrSwitchAppName:"Files" procMatch:"GhostMac Files"];
        return 1;
    }
    if (NSPointInRect(pt, _clockRect)) {
        _showDate = !_showDate;
        _clockText = ghostmac_formatted_menubar_clock(_showDate);
        fprintf(stderr, "[menubar] click clock -> toggle showDate=%d\n", _showDate ? 1 : 0); fflush(stderr);
        [self display];
        return 1;
    }
    if (NSPointInRect(pt, _batteryRect)) {
        fprintf(stderr, "[menubar] click battery -> Activity Monitor\n"); fflush(stderr);
        [self openOrSwitchAppName:"Activity Monitor" procMatch:"Activity Monitor"];
        return 1;
    }
    if (NSPointInRect(pt, _wifiRect)) {
        fprintf(stderr, "[menubar] click wifi -> System Preferences\n"); fflush(stderr);
        [self openOrSwitchAppName:"System Preferences" procMatch:"System Preferences"];
        return 1;
    }
    if (NSPointInRect(pt, _switcherRect)) {
        fprintf(stderr, "[menubar] click switcher -> next\n"); fflush(stderr);
        ghostmac_spawn_bg("/usr/local/bin/ghostmac-switch", "next", NULL);
        return 1;
    }
    return 0;
}

@end

static GhostMacMenuBarWindow* g_menubar_win = nil;
static GhostMacMenuBarView* g_menubar_view = nil;

void* ghostmac_menubar_window(void) {
    return (__bridge void*)g_menubar_win;
}

void ghostmac_menubar_ensure(void) {
    if (NSClassFromString(@"NSApplication") == nil) return;
    if (g_menubar_win) {
        [g_menubar_win orderFrontRegardless];
        return;
    }
    @autoreleasepool {
        NSScreen* scr = [NSScreen mainScreen];
        NSRect full = scr ? scr.frame : NSMakeRect(0, 0, 3072, 1920);
        const CGFloat barW = 340.0;
        const CGFloat barH = 22.0;
        NSRect winRect = NSMakeRect(full.size.width - barW, full.size.height - barH, barW, barH);
        GhostMacMenuBarWindow* win = [[GhostMacMenuBarWindow alloc]
            initWithContentRect:winRect
                      styleMask:NSWindowStyleMaskBorderless
                        backing:NSBackingStoreBuffered
                          defer:NO];
        win.level = NSStatusWindowLevel;
        win.opaque = NO;
        win.hasShadow = NO;
        win.releasedWhenClosed = NO;
        win.hidesOnDeactivate = NO;
        win.canHide = NO;
        win.ignoresMouseEvents = YES;
        win.backgroundColor = [NSColor clearColor];

        GhostMacMenuBarView* view = [[GhostMacMenuBarView alloc] initWithFrame:NSMakeRect(0, 0, barW, barH)];
        win.contentView = view;
        g_menubar_win = win;
        g_menubar_view = view;
        [win setFrame:winRect display:YES];
        [win orderFrontRegardless];
        [win display];
        fprintf(stderr, "[menubar] initialized %.0fx%.0f at (%.0f,%.0f) level=%ld for pid=%d (%s)\n",
                barW, barH, winRect.origin.x, winRect.origin.y, (long)win.level,
                (int)getpid(), getprogname() ?: "?");
        fflush(stderr);
    }
}

int ghostmac_menubar_handle_click(double cg_x, double cg_y) {
    if (!g_menubar_win || !g_menubar_view) return 0;
    if (cg_y > 24.0) return 0;
    NSRect f = g_menubar_win.frame;
    if (cg_x < f.origin.x) return 0;
    @autoreleasepool {
        NSPoint winPt = NSMakePoint(cg_x - f.origin.x, f.size.height - cg_y);
        return [g_menubar_view handleClickAtWindowPoint:winPt];
    }
}

// =============================================================================
// 2. Persistent Catalina Wallpaper & 10-Icon Dock + Trash Backdrop (level = -1)
// =============================================================================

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
        ghostmac_compute_dock_layout(frameRect, &_layout);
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
    ghostmac_compute_dock_layout(b, &_layout);
    ghostmac_draw_dock_chrome(b, _icons, _trashIcon, _running, _hoverSlot, &_layout);
}

- (void)handleHoverAtWindowPoint:(NSPoint)pt {
    ghostmac_compute_dock_layout(self.bounds, &_layout);
    int slot = ghostmac_dock_hit_slot(pt, &_layout);
    if (slot != _hoverSlot) {
        _hoverSlot = slot;
        [self setNeedsDisplay:YES];
        [self display];
    }
}

- (int)handleClickAtWindowPoint:(NSPoint)pt {
    ghostmac_compute_dock_layout(self.bounds, &_layout);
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
