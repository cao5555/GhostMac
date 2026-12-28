// SPDX-License-Identifier: MITNC-1.0
// GhostMac Phase 4 (M4.34): Non-Modal Catalina Menu Bar Extras (NSStatusWindowLevel=25)
// with Blue Active Highlight, Non-Modal Rounded Dropdown Popup (NSPopUpMenuWindowLevel=101),
// Live Spotlight.app Launch Test, AND Persistent Wallpaper & 10-Icon Dock Backdrop (level=-1).
// Zero DSMOS bypass — zero modal HIToolbox deadlock.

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
// 1. Non-Modal Catalina Popup Menu Window (NSPopUpMenuWindowLevel = 101)
// =============================================================================

enum PopupRowKind {
    kPopupRowHeader = 0,     // disabled muted gray label
    kPopupRowSeparator = 1,  // hairline divider
    kPopupRowAction = 2,     // clickable item with optional checkmark
};

enum PopupActionId {
    kActNone = 0,
    kActToggleDate = 1,
    kActOpenSysPrefs = 2,
    kActOpenActivityMonitor = 3,
    kActSwitchNext = 4,
    kActOpenFiles = 5,
    kActOpenTerminal = 6,
    kActSwitchPid = 7,
};

@interface GhostMacPopupItem : NSObject
@property (nonatomic, assign) enum PopupRowKind kind;
@property (nonatomic, copy) NSString* title;
@property (nonatomic, assign) BOOL checked;
@property (nonatomic, assign) enum PopupActionId actionId;
@property (nonatomic, assign) long tag;
@property (nonatomic, assign) NSRect frame;
@end

@implementation GhostMacPopupItem
@end

@interface GhostMacPopupMenuWindow : NSWindow
@end

@implementation GhostMacPopupMenuWindow
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
- (NSRect)constrainFrameRect:(NSRect)frameRect toScreen:(NSScreen*)screen {
    (void)screen;
    return frameRect;
}
@end

@interface GhostMacPopupMenuView : NSView
@property (nonatomic, strong) NSArray<GhostMacPopupItem*>* items;
@property (nonatomic, assign) int hoverIdx;
@end

@implementation GhostMacPopupMenuView

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    [[NSColor clearColor] setFill];
    NSRectFill(b);

    NSRect card = NSInsetRect(b, 0.5, 0.5);
    NSBezierPath* bg = [NSBezierPath bezierPathWithRoundedRect:card xRadius:6.0 yRadius:6.0];
    [[NSColor colorWithCalibratedWhite:0.965 alpha:0.96] setFill];
    [bg fill];
    [[NSColor colorWithCalibratedWhite:0.0 alpha:0.16] setStroke];
    bg.lineWidth = 1.0;
    [bg stroke];

    NSDictionary* hdrAttrs = @{
        NSFontAttributeName: [NSFont menuFontOfSize:13.5],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:0.46 alpha:1.0]
    };
    NSDictionary* actAttrs = @{
        NSFontAttributeName: [NSFont menuFontOfSize:14.0],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:0.08 alpha:0.95]
    };
    NSDictionary* selAttrs = @{
        NSFontAttributeName: [NSFont menuFontOfSize:14.0],
        NSForegroundColorAttributeName: [NSColor whiteColor]
    };

    for (NSUInteger i = 0; i < _items.count; i++) {
        GhostMacPopupItem* it = _items[i];
        NSRect r = it.frame;
        if (it.kind == kPopupRowSeparator) {
            [[NSColor colorWithCalibratedWhite:0.0 alpha:0.12] setFill];
            NSRectFill(NSMakeRect(r.origin.x + 1.0, floor(NSMidY(r)), r.size.width - 2.0, 1.0));
        } else if (it.kind == kPopupRowHeader) {
            [it.title drawAtPoint:NSMakePoint(22.0, r.origin.y + 4.0) withAttributes:hdrAttrs];
        } else {
            BOOL hovered = ((int)i == _hoverIdx);
            if (hovered) {
                [[NSColor colorWithCalibratedRed:0.10 green:0.45 blue:0.96 alpha:1.0] setFill];
                NSRectFill(NSMakeRect(1.0, r.origin.y, b.size.width - 2.0, r.size.height));
            }
            NSDictionary* attrs = hovered ? selAttrs : actAttrs;
            if (it.checked) {
                [@"✓" drawAtPoint:NSMakePoint(8.0, r.origin.y + 3.0) withAttributes:attrs];
            }
            [it.title drawAtPoint:NSMakePoint(22.0, r.origin.y + 3.0) withAttributes:attrs];
        }
    }
}

@end

// =============================================================================
// 2. Top-Right Menu Bar Extras (NSStatusWindowLevel = 25)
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
    int _activeItem; // -1 none, 0 switcher, 1 wifi, 2 battery, 3 clock, 4 spotlight
    NSTimer* _clockTimer;
    BOOL _loggedLayout;
    NSRect _switcherRect;
    NSRect _wifiRect;
    NSRect _batteryRect;
    NSRect _clockRect;
    NSRect _spotlightRect;
}
- (int)activeItem;
- (void)closePopup;
- (void)handleHoverCG:(double)cg_x y:(double)cg_y;
- (int)handleClickCG:(double)cg_x y:(double)cg_y;
@end

static GhostMacMenuBarWindow* g_menubar_win = nil;
static GhostMacMenuBarView* g_menubar_view = nil;
static GhostMacPopupMenuWindow* g_popup_win = nil;
static GhostMacPopupMenuView* g_popup_view = nil;

@implementation GhostMacMenuBarView

- (int)activeItem { return _activeItem; }

- (NSString*)formattedFullDate {
    time_t now = time(NULL);
    struct tm lt;
    localtime_r(&now, &lt);
    char buf[96] = {0};
    strftime(buf, sizeof(buf), "%A, %B %e, %Y", &lt);
    return [NSString stringWithUTF8String:buf] ?: @"";
}

- (void)openOrSwitchAppName:(const char*)name procMatch:(const char*)match {
    if (ghostmac_is_app_running(match)) {
        ghostmac_spawn_bg("/usr/local/bin/ghostmac-switch", name, NULL);
    } else {
        ghostmac_spawn_bg("/usr/local/bin/ghostmac-open", name, NULL);
    }
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _showDate = NO;
        _activeItem = -1;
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

- (GhostMacPopupItem*)makeItemKind:(enum PopupRowKind)kind title:(NSString*)title checked:(BOOL)checked action:(enum PopupActionId)act tag:(long)tag {
    GhostMacPopupItem* it = [[GhostMacPopupItem alloc] init];
    it.kind = kind;
    it.title = title ?: @"";
    it.checked = checked;
    it.actionId = act;
    it.tag = tag;
    return it;
}

- (NSArray<GhostMacPopupItem*>*)itemsForMenuIdx:(int)idx {
    NSMutableArray<GhostMacPopupItem*>* arr = [NSMutableArray array];
    if (idx == 0) {
        pid_t myPid = getpid();
        DIR* dir = opendir("/private/tmp/ghostmac_apps");
        if (dir) {
            struct dirent* ent;
            while ((ent = readdir(dir)) != NULL) {
                if (ent->d_name[0] < '0' || ent->d_name[0] > '9') continue;
                long p = strtol(ent->d_name, NULL, 10);
                if (p <= 0 || kill((pid_t)p, 0) != 0) continue;
                char path[160];
                snprintf(path, sizeof(path), "/private/tmp/ghostmac_apps/%s", ent->d_name);
                char buf[128] = "App";
                FILE* f = fopen(path, "r");
                if (f) {
                    if (fgets(buf, sizeof(buf), f)) {
                        size_t ln = strlen(buf);
                        while (ln > 0 && (buf[ln - 1] == '\n' || buf[ln - 1] == '\r')) buf[--ln] = '\0';
                    }
                    fclose(f);
                }
                NSString* label = [NSString stringWithFormat:@"%s (%ld)", buf[0] ? buf : "App", p];
                [arr addObject:[self makeItemKind:kPopupRowAction title:label checked:((pid_t)p == myPid) action:kActSwitchPid tag:p]];
            }
            closedir(dir);
        }
        [arr addObject:[self makeItemKind:kPopupRowSeparator title:@"" checked:NO action:kActNone tag:0]];
        [arr addObject:[self makeItemKind:kPopupRowAction title:@"Switch to Next App" checked:NO action:kActSwitchNext tag:0]];
        [arr addObject:[self makeItemKind:kPopupRowAction title:@"Open Files..." checked:NO action:kActOpenFiles tag:0]];
        [arr addObject:[self makeItemKind:kPopupRowAction title:@"Open Terminal..." checked:NO action:kActOpenTerminal tag:0]];
    } else if (idx == 1) {
        [arr addObject:[self makeItemKind:kPopupRowHeader title:@"Wi-Fi: On" checked:NO action:kActNone tag:0]];
        [arr addObject:[self makeItemKind:kPopupRowHeader title:@"Network: GhostMac Virtual Ethernet" checked:NO action:kActNone tag:0]];
        [arr addObject:[self makeItemKind:kPopupRowSeparator title:@"" checked:NO action:kActNone tag:0]];
        [arr addObject:[self makeItemKind:kPopupRowAction title:@"Open Network Preferences..." checked:NO action:kActOpenSysPrefs tag:0]];
    } else if (idx == 2) {
        [arr addObject:[self makeItemKind:kPopupRowHeader title:@"Power Source: Power Adapter" checked:NO action:kActNone tag:0]];
        [arr addObject:[self makeItemKind:kPopupRowHeader title:@"Battery Is Charged (100%)" checked:NO action:kActNone tag:0]];
        [arr addObject:[self makeItemKind:kPopupRowSeparator title:@"" checked:NO action:kActNone tag:0]];
        [arr addObject:[self makeItemKind:kPopupRowAction title:@"Open Activity Monitor..." checked:NO action:kActOpenActivityMonitor tag:0]];
    } else if (idx == 3) {
        [arr addObject:[self makeItemKind:kPopupRowHeader title:[self formattedFullDate] checked:NO action:kActNone tag:0]];
        [arr addObject:[self makeItemKind:kPopupRowSeparator title:@"" checked:NO action:kActNone tag:0]];
        [arr addObject:[self makeItemKind:kPopupRowAction title:@"Show Date in Menu Bar" checked:_showDate action:kActToggleDate tag:0]];
        [arr addObject:[self makeItemKind:kPopupRowAction title:@"Open Date & Time Preferences..." checked:NO action:kActOpenSysPrefs tag:0]];
    }
    return arr;
}

- (void)openPopupForItem:(int)idx anchorRect:(NSRect)itemRect {
    NSArray<GhostMacPopupItem*>* items = [self itemsForMenuIdx:idx];
    if (items.count == 0 || !self.window) return;

    NSDictionary* measureAttrs = @{NSFontAttributeName: [NSFont menuFontOfSize:14.0]};
    CGFloat maxW = 200.0;
    CGFloat totalH = 10.0;
    for (GhostMacPopupItem* it in items) {
        if (it.kind == kPopupRowSeparator) {
            totalH += 11.0;
        } else {
            totalH += 24.0;
            NSSize sz = [it.title sizeWithAttributes:measureAttrs];
            if (sz.width + 42.0 > maxW) maxW = sz.width + 42.0;
        }
    }
    CGFloat popupW = ceil(maxW);
    CGFloat popupH = ceil(totalH);

    // Assign row frames top-to-bottom in AppKit coords
    CGFloat curY = popupH - 5.0;
    for (GhostMacPopupItem* it in items) {
        CGFloat rh = (it.kind == kPopupRowSeparator) ? 11.0 : 24.0;
        curY -= rh;
        it.frame = NSMakeRect(0.0, curY, popupW, rh);
    }

    NSScreen* scr = self.window.screen ?: [NSScreen mainScreen];
    CGFloat sw = scr ? scr.frame.size.width : 3072.0;
    CGFloat sh = scr ? scr.frame.size.height : 1920.0;
    CGFloat itemRightScreenX = self.window.frame.origin.x + NSMaxX(itemRect);
    CGFloat px = itemRightScreenX - popupW;
    if (px < 8.0) px = 8.0;
    if (px + popupW > sw - 6.0) px = sw - popupW - 6.0;
    CGFloat py = sh - 22.0 - popupH;
    NSRect popupFrame = NSMakeRect(px, py, popupW, popupH);

    if (!g_popup_win) {
        g_popup_win = [[GhostMacPopupMenuWindow alloc]
            initWithContentRect:popupFrame
                      styleMask:NSWindowStyleMaskBorderless
                        backing:NSBackingStoreBuffered
                          defer:NO];
        g_popup_win.level = NSPopUpMenuWindowLevel;
        g_popup_win.opaque = NO;
        g_popup_win.backgroundColor = [NSColor clearColor];
        g_popup_win.hasShadow = YES;
        g_popup_win.releasedWhenClosed = NO;
        g_popup_win.hidesOnDeactivate = NO;
        g_popup_win.canHide = NO;
        g_popup_win.ignoresMouseEvents = YES;
        g_popup_view = [[GhostMacPopupMenuView alloc] initWithFrame:NSMakeRect(0, 0, popupW, popupH)];
        g_popup_win.contentView = g_popup_view;
    }

    g_popup_view.items = items;
    g_popup_view.hoverIdx = -1;
    g_popup_view.frame = NSMakeRect(0, 0, popupW, popupH);
    [g_popup_win setFrame:popupFrame display:YES];
    [g_popup_win orderFrontRegardless];
    [g_popup_view display];

    _activeItem = idx;
    [self display];

    fprintf(stderr, "[popup] opened item=%d frame=(%.0f,%.0f %.0fx%.0f)\n",
            idx, popupFrame.origin.x, popupFrame.origin.y, popupFrame.size.width, popupFrame.size.height);
    for (NSUInteger i = 0; i < items.count; i++) {
        GhostMacPopupItem* it = items[i];
        if (it.kind == kPopupRowAction) {
            CGFloat cx = (popupFrame.origin.x + NSMidX(it.frame)) / sw;
            CGFloat cy = (sh - (popupFrame.origin.y + NSMidY(it.frame))) / sh;
            fprintf(stderr, "[popup] row[%lu] '%s' center=(%.4f,%.4f)\n",
                    (unsigned long)i, it.title.UTF8String, cx, cy);
        }
    }
    fflush(stderr);
}

- (void)closePopup {
    if (g_popup_win && g_popup_win.isVisible) {
        [g_popup_win orderOut:nil];
    }
    if (_activeItem != -1) {
        _activeItem = -1;
        [self display];
    }
}

- (void)executeAction:(GhostMacPopupItem*)it {
    fprintf(stderr, "[popup] clicked '%s' action=%d tag=%ld\n",
            it.title.UTF8String, (int)it.actionId, it.tag);
    fflush(stderr);
    switch (it.actionId) {
        case kActToggleDate:
            _showDate = !_showDate;
            _clockText = ghostmac_formatted_menubar_clock(_showDate);
            [self display];
            break;
        case kActOpenSysPrefs:
            [self openOrSwitchAppName:"System Preferences" procMatch:"System Preferences"];
            break;
        case kActOpenActivityMonitor:
            [self openOrSwitchAppName:"Activity Monitor" procMatch:"Activity Monitor"];
            break;
        case kActSwitchNext:
            ghostmac_spawn_bg("/usr/local/bin/ghostmac-switch", "next", NULL);
            break;
        case kActOpenFiles:
            [self openOrSwitchAppName:"Files" procMatch:"GhostMac Files"];
            break;
        case kActOpenTerminal:
            [self openOrSwitchAppName:"Terminal" procMatch:"Terminal"];
            break;
        case kActSwitchPid: {
            char pidBuf[32];
            snprintf(pidBuf, sizeof(pidBuf), "%ld", it.tag);
            ghostmac_spawn_bg("/usr/local/bin/ghostmac-switch", pidBuf, NULL);
            break;
        }
        default:
            break;
    }
}

- (void)drawHighlightIfActive:(int)idx rect:(NSRect)r {
    if (_activeItem == idx) {
        [[NSColor colorWithCalibratedRed:0.10 green:0.45 blue:0.96 alpha:1.0] setFill];
        NSRectFill(r);
    }
}

- (void)drawSpotlightAtRightX:(CGFloat)rightX ink:(NSColor*)ink {
    CGFloat cx = rightX - 9.0, cy = 12.2, r = 4.6;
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
    [ink setFill];
    NSRect nub = NSMakeRect(rightX - 1.8, 9.0, 1.8, 4.0);
    [[NSBezierPath bezierPathWithRoundedRect:nub xRadius:0.7 yRadius:0.7] fill];
    NSRect body = NSMakeRect(rightX - 2.6 - 21.0, 6.0, 21.0, 10.0);
    NSBezierPath* outline = [NSBezierPath bezierPathWithRoundedRect:body xRadius:2.2 yRadius:2.2];
    [[ink colorWithAlphaComponent:(_activeItem == 2 ? 0.90 : 0.55)] setStroke];
    outline.lineWidth = 1.05;
    [outline stroke];
    [ink setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(body, 2.0, 2.0) xRadius:1.0 yRadius:1.0] fill];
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

- (void)drawAppSwitcherAtCenterX:(CGFloat)cx ink:(NSColor*)ink bg:(NSColor*)bg {
    NSRect backWin = NSMakeRect(cx - 4.0, 8.2, 11.0, 7.6);
    NSBezierPath* bp = [NSBezierPath bezierPathWithRoundedRect:backWin xRadius:1.4 yRadius:1.4];
    bp.lineWidth = 1.25;
    [[ink colorWithAlphaComponent:(_activeItem == 0 ? 0.85 : 0.65)] setStroke];
    [bp stroke];
    NSRect frontWin = NSMakeRect(cx - 7.0, 5.6, 11.0, 7.6);
    [bg setFill];
    NSRectFill(NSInsetRect(frontWin, -0.4, -0.4));
    [ink setStroke];
    NSBezierPath* fp = [NSBezierPath bezierPathWithRoundedRect:frontWin xRadius:1.4 yRadius:1.4];
    fp.lineWidth = 1.3;
    [fp stroke];
    [ink setFill];
    NSRectFill(NSMakeRect(frontWin.origin.x + 1.5, frontWin.origin.y + frontWin.size.height - 2.6, frontWin.size.width - 3.0, 1.3));
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    [[NSColor colorWithCalibratedRed:251.0/255.0 green:252.0/255.0 blue:251.0/255.0 alpha:1.0] setFill];
    NSRectFill(b);

    NSColor* darkInk = [NSColor colorWithCalibratedWhite:0.08 alpha:0.92];
    NSColor* whiteInk = [NSColor whiteColor];
    NSColor* selBlue = [NSColor colorWithCalibratedRed:0.10 green:0.45 blue:0.96 alpha:1.0];
    NSColor* barWhite = [NSColor colorWithCalibratedRed:0.984 green:0.988 blue:0.984 alpha:1.0];

    CGFloat rightEdge = b.size.width - 14.0;
    NSString* clk = _clockText ?: ghostmac_formatted_menubar_clock(_showDate);
    NSSize clkSize = [clk sizeWithAttributes:@{NSFontAttributeName: [NSFont menuBarFontOfSize:14.0]}];
    CGFloat spotRight = rightEdge;
    _spotlightRect = NSMakeRect(spotRight - 22.0, 0.0, 32.0, b.size.height);
    rightEdge -= 30.0;

    CGFloat clkX = rightEdge - clkSize.width;
    _clockRect = NSMakeRect(clkX - 8.0, 0.0, clkSize.width + 16.0, b.size.height);
    rightEdge = clkX - 18.0;

    NSString* pct = @"100%";
    NSSize pctSize = [pct sizeWithAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:12.0 weight:NSFontWeightRegular]}];
    CGFloat batRight = rightEdge;
    CGFloat pctX = batRight - 27.0 - pctSize.width;
    _batteryRect = NSMakeRect(pctX - 6.0, 0.0, (batRight - pctX) + 12.0, b.size.height);
    rightEdge = pctX - 20.0;

    CGFloat wifiCX = rightEdge - 9.0;
    _wifiRect = NSMakeRect(wifiCX - 14.0, 0.0, 28.0, b.size.height);
    rightEdge = wifiCX - 26.0;

    CGFloat swCX = rightEdge - 8.0;
    _switcherRect = NSMakeRect(swCX - 14.0, 0.0, 28.0, b.size.height);

    [self drawHighlightIfActive:4 rect:_spotlightRect];
    [self drawSpotlightAtRightX:spotRight ink:(_activeItem == 4 ? whiteInk : darkInk)];

    [self drawHighlightIfActive:3 rect:_clockRect];
    [clk drawAtPoint:NSMakePoint(clkX, 3.0) withAttributes:@{
        NSFontAttributeName: [NSFont menuBarFontOfSize:14.0],
        NSForegroundColorAttributeName: (_activeItem == 3 ? whiteInk : darkInk)
    }];

    [self drawHighlightIfActive:2 rect:_batteryRect];
    [self drawBatteryAtRightX:batRight ink:(_activeItem == 2 ? whiteInk : darkInk)];
    [pct drawAtPoint:NSMakePoint(pctX, 4.0) withAttributes:@{
        NSFontAttributeName: [NSFont systemFontOfSize:12.0 weight:NSFontWeightRegular],
        NSForegroundColorAttributeName: (_activeItem == 2 ? whiteInk : darkInk)
    }];

    [self drawHighlightIfActive:1 rect:_wifiRect];
    [self drawWifiAtCenterX:wifiCX ink:(_activeItem == 1 ? whiteInk : darkInk)];

    [self drawHighlightIfActive:0 rect:_switcherRect];
    [self drawAppSwitcherAtCenterX:swCX
                               ink:(_activeItem == 0 ? whiteInk : darkInk)
                                bg:(_activeItem == 0 ? selBlue : barWhite)];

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

- (void)handleHoverCG:(double)cg_x y:(double)cg_y {
    if (!g_popup_win || !g_popup_win.isVisible || !g_popup_view) return;
    NSScreen* scr = self.window.screen ?: [NSScreen mainScreen];
    double sh = scr ? scr.frame.size.height : 1920.0;
    NSRect pf = g_popup_win.frame;
    double ns_x = cg_x, ns_y = sh - cg_y;
    int newHover = -1;
    if (NSPointInRect(NSMakePoint(ns_x, ns_y), pf)) {
        NSPoint lp = NSMakePoint(ns_x - pf.origin.x, ns_y - pf.origin.y);
        for (NSUInteger i = 0; i < g_popup_view.items.count; i++) {
            GhostMacPopupItem* it = g_popup_view.items[i];
            if (it.kind == kPopupRowAction && NSPointInRect(lp, it.frame)) {
                newHover = (int)i;
                break;
            }
        }
    }
    if (newHover != g_popup_view.hoverIdx) {
        g_popup_view.hoverIdx = newHover;
        [g_popup_view display];
    }
}

- (int)hitItemForBarPoint:(NSPoint)pt outRect:(NSRect*)outRect {
    if (NSPointInRect(pt, _spotlightRect)) { if (outRect) *outRect = _spotlightRect; return 4; }
    if (NSPointInRect(pt, _clockRect))     { if (outRect) *outRect = _clockRect;     return 3; }
    if (NSPointInRect(pt, _batteryRect))   { if (outRect) *outRect = _batteryRect;   return 2; }
    if (NSPointInRect(pt, _wifiRect))      { if (outRect) *outRect = _wifiRect;      return 1; }
    if (NSPointInRect(pt, _switcherRect))  { if (outRect) *outRect = _switcherRect;  return 0; }
    return -1;
}

- (int)handleClickCG:(double)cg_x y:(double)cg_y {
    NSScreen* scr = self.window.screen ?: [NSScreen mainScreen];
    double sh = scr ? scr.frame.size.height : 1920.0;
    double ns_x = cg_x, ns_y = sh - cg_y;

    // 1. If a popup menu is open, handle row click, menu switch, or outside dismiss!
    if (g_popup_win && g_popup_win.isVisible) {
        NSRect pf = g_popup_win.frame;
        if (NSPointInRect(NSMakePoint(ns_x, ns_y), pf)) {
            NSPoint lp = NSMakePoint(ns_x - pf.origin.x, ns_y - pf.origin.y);
            GhostMacPopupItem* hit = nil;
            for (GhostMacPopupItem* it in g_popup_view.items) {
                if (it.kind == kPopupRowAction && NSPointInRect(lp, it.frame)) {
                    hit = it;
                    break;
                }
            }
            [self closePopup];
            if (hit) [self executeAction:hit];
            return 1;
        }
        if (cg_y <= 24.0 && cg_x >= self.window.frame.origin.x) {
            NSPoint barPt = NSMakePoint(cg_x - self.window.frame.origin.x, self.window.frame.size.height - cg_y);
            NSRect r = NSZeroRect;
            int idx = [self hitItemForBarPoint:barPt outRect:&r];
            int prev = _activeItem;
            [self closePopup];
            if (idx >= 0 && idx != prev) {
                if (idx == 4) goto launch_spotlight;
                [self openPopupForItem:idx anchorRect:r];
            }
            return 1;
        }
        // Outside click: dismiss cleanly
        fprintf(stderr, "[popup] dismissed by outside click (%.1f,%.1f)\n", cg_x, cg_y);
        fflush(stderr);
        [self closePopup];
        return 1;
    }

    // 2. Popup is closed: check Menu Bar item hit
    if (cg_y > 24.0 || cg_x < self.window.frame.origin.x) return 0;
    NSPoint barPt = NSMakePoint(cg_x - self.window.frame.origin.x, self.window.frame.size.height - cg_y);
    NSRect r = NSZeroRect;
    int idx = [self hitItemForBarPoint:barPt outRect:&r];
    if (idx < 0) return 0;
    if (idx == 4) {
launch_spotlight:
        _activeItem = 4;
        [self display];
        fprintf(stderr, "[menubar] click spotlight -> Files\n");
        fflush(stderr);
        [self openOrSwitchAppName:"Files" procMatch:"GhostMac Files"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
            if (self->_activeItem == 4) {
                self->_activeItem = -1;
                [self display];
            }
        });
        return 1;
    }
    [self openPopupForItem:idx anchorRect:r];
    return 1;
}

@end

void* ghostmac_menubar_window(void) {
    return (__bridge void*)g_menubar_win;
}

void* ghostmac_popup_window(void) {
    return (__bridge void*)g_popup_win;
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
        const CGFloat barW = 360.0;
        const CGFloat barH = 22.0;
        NSRect winRect = NSMakeRect(full.size.width - barW, full.size.height - barH, barW, barH);
        GhostMacMenuBarWindow* win = [[GhostMacMenuBarWindow alloc]
            initWithContentRect:winRect
                      styleMask:NSWindowStyleMaskBorderless
                        backing:NSBackingStoreBuffered
                          defer:NO];
        win.level = NSStatusWindowLevel;
        win.opaque = YES;
        win.hasShadow = NO;
        win.releasedWhenClosed = NO;
        win.hidesOnDeactivate = NO;
        win.canHide = NO;
        win.ignoresMouseEvents = YES;
        win.backgroundColor = [NSColor colorWithCalibratedRed:251.0/255.0 green:252.0/255.0 blue:251.0/255.0 alpha:1.0];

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
    @autoreleasepool {
        return [g_menubar_view handleClickCG:cg_x y:cg_y];
    }
}

// =============================================================================
// 3. Persistent Catalina Wallpaper & 10-Icon Dock + Trash Backdrop (level = -1)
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
    if (g_menubar_view) {
        @autoreleasepool {
            [g_menubar_view handleHoverCG:cg_x y:cg_y];
        }
    }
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
