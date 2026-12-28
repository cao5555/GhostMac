// SPDX-License-Identifier: MITNC-1.0
// GhostMac Phase 4 (M4.32): Native Open-Source macOS 10.15.7 Catalina Desktop & Dock Launcher
// Zero DSMOS bypass — renders authentic Catalina wallpaper, Desktop Icons (Macintosh HD & Applications),
// 10-icon translucent Dock + Trash + hover tooltips, live clock, right-click menu, and About This Mac.

#import "ghostmac_dock_common.h"
#include <sys/sysctl.h>

struct DesktopIconDef {
    const char* title;
    const char* targetPath;
    const char* icnsPath;
};

static const struct DesktopIconDef kDesktopIcons[] = {
    {"Macintosh HD", "/", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/SidebarInternalDisk.icns"},
    {"Applications", "/System/Applications", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/ApplicationsFolderIcon.icns"},
};
static const int kDesktopIconCount = (int)(sizeof(kDesktopIcons) / sizeof(kDesktopIcons[0]));

@interface DesktopCanvasView : NSView {
    NSImage* _wallpaper;
    NSMutableArray<NSImage*>* _icons;
    NSImage* _trashIcon;
    NSMutableArray<NSImage*>* _desktopIcons;
    struct GhostMacDockLayout _layout;
    NSRect _desktopRects[4];
    BOOL _running[16];
    int _hoverSlot;
    int _selectedDesktopIdx;
    int _lastDesktopClickIdx;
    double _lastDesktopClickTime;
    NSString* _clockText;
    BOOL _loggedLayout;
    NSTimer* _pollTimer;
}
@property (nonatomic, weak) id launcherTarget;
@end

@implementation DesktopCanvasView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _hoverSlot = -1;
        _selectedDesktopIdx = -1;
        _lastDesktopClickIdx = -1;
        _wallpaper = [[NSImage alloc] initWithContentsOfFile:@"/usr/local/share/catalina-wallpaper.jpg"];
        if (_wallpaper) {
            fprintf(stderr, "[launcher] wallpaper loaded: %.0fx%.0f\n", _wallpaper.size.width, _wallpaper.size.height);
        } else {
            fprintf(stderr, "[launcher] wallpaper missing; using gradient fallback\n");
        }
        fflush(stderr);

        _icons = [NSMutableArray arrayWithCapacity:kDockAppCount];
        for (int i = 0; i < kDockAppCount; i++) {
            NSString* path = [NSString stringWithUTF8String:kDockApps[i].bundlePath];
            NSString* fb = kDockApps[i].fallbackIcns ? [NSString stringWithUTF8String:kDockApps[i].fallbackIcns] : nil;
            [_icons addObject:ghostmac_load_icon(path, fb)];
        }
        _trashIcon = ghostmac_load_icon(nil, [NSString stringWithUTF8String:kDockTrashIcns]);

        _desktopIcons = [NSMutableArray arrayWithCapacity:kDesktopIconCount];
        for (int i = 0; i < kDesktopIconCount; i++) {
            NSString* ip = [NSString stringWithUTF8String:kDesktopIcons[i].icnsPath];
            [_desktopIcons addObject:ghostmac_load_icon(nil, ip)];
        }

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

- (void)drawDesktopIconsInBounds:(NSRect)b {
    NSShadow* textShadow = [[NSShadow alloc] init];
    textShadow.shadowOffset = NSMakeSize(0, -1);
    textShadow.shadowBlurRadius = 3.0;
    textShadow.shadowColor = [NSColor colorWithCalibratedWhite:0.0 alpha:0.85];

    NSDictionary* titleAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:13.0 weight:NSFontWeightBold],
        NSForegroundColorAttributeName: [NSColor whiteColor],
        NSShadowAttributeName: textShadow
    };

    CGFloat screenH = self.window.screen ? self.window.screen.frame.size.height : b.size.height + 22.0;
    CGFloat screenW = self.window.screen ? self.window.screen.frame.size.width : b.size.width;

    for (int i = 0; i < kDesktopIconCount; i++) {
        CGFloat x = b.size.width - 136.0;
        CGFloat y = b.size.height - 196.0 - i * 136.0;
        NSRect slot = NSMakeRect(x, y, 108.0, 108.0);
        _desktopRects[i] = slot;

        if (_selectedDesktopIdx == i) {
            NSBezierPath* sel = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x + 12.0, y + 28.0, 84.0, 80.0) xRadius:8.0 yRadius:8.0];
            [[NSColor colorWithCalibratedWhite:0.0 alpha:0.30] setFill];
            [sel fill];
            [[NSColor colorWithCalibratedWhite:1.0 alpha:0.45] setStroke];
            sel.lineWidth = 1.0;
            [sel stroke];
        }

        NSRect ir = NSMakeRect(x + 18.0, y + 32.0, 72.0, 72.0);
        [_desktopIcons[i] drawInRect:ir fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];

        NSString* title = [NSString stringWithUTF8String:kDesktopIcons[i].title];
        NSSize ts = [title sizeWithAttributes:titleAttrs];
        CGFloat lx = x + (108.0 - ts.width) * 0.5;
        CGFloat ly = y + 6.0;
        if (_selectedDesktopIdx == i) {
            NSRect pill = NSMakeRect(lx - 7.0, ly - 2.0, ts.width + 14.0, ts.height + 4.0);
            NSBezierPath* pp = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:6.0 yRadius:6.0];
            [[NSColor colorWithCalibratedRed:0.10 green:0.42 blue:0.95 alpha:0.88] setFill];
            [pp fill];
        }
        [title drawAtPoint:NSMakePoint(lx, ly) withAttributes:titleAttrs];

        if (!_loggedLayout) {
            CGFloat cx = NSMidX(slot);
            CGFloat cy_ns = NSMidY(slot);
            fprintf(stderr, "[launcher] desktop[%d] %s center=(%.4f,%.4f)\n",
                    i, kDesktopIcons[i].title, cx / screenW, (screenH - cy_ns) / screenH);
        }
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    [self drawWallpaperInRect:b];
    ghostmac_compute_dock_layout(b, _clockText, &_layout);
    [self drawDesktopIconsInBounds:b];
    ghostmac_draw_dock_chrome(b, _clockText, _icons, _trashIcon, _running, _hoverSlot, &_layout);

    if (!_loggedLayout) {
        CGFloat screenH = self.window.screen ? self.window.screen.frame.size.height : b.size.height + 22.0;
        CGFloat screenW = self.window.screen ? self.window.screen.frame.size.width : b.size.width;
        for (int i = 0; i < kDockAppCount; i++) {
            NSRect ir = _layout.iconRects[i];
            fprintf(stderr, "[launcher] dock[%d] %s center=(%.4f,%.4f)\n",
                    i, kDockApps[i].name, NSMidX(ir) / screenW, (screenH - NSMidY(ir)) / screenH);
        }
        fprintf(stderr, "[launcher] dock[%d] Trash center=(%.4f,%.4f)\n",
                kDockAppCount, NSMidX(_layout.trashRect) / screenW, (screenH - NSMidY(_layout.trashRect)) / screenH);
        _loggedLayout = YES;
        fflush(stderr);
    }
}

- (void)mouseMoved:(NSEvent*)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    int slot = ghostmac_dock_hit_slot(pt, &_layout);
    if (slot != _hoverSlot) {
        _hoverSlot = slot;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDown:(NSEvent*)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    if (NSPointInRect(pt, NSInsetRect(_layout.badgeRect, -8.0, -8.0))) {
        ghostmac_spawn_bg("/usr/local/bin/ghostmac-switch", "next", NULL);
        return;
    }

    int slot = ghostmac_dock_hit_slot(pt, &_layout);
    if (slot >= 0) {
        const char* label = (slot == kDockAppCount) ? "Trash" : kDockApps[slot].name;
        fprintf(stderr, "[launcher] dock click '%s' slot=%d at (%.1f,%.1f)\n", label, slot, pt.x, pt.y);
        fflush(stderr);
        ghostmac_dock_activate_slot(slot);
        return;
    }

    double now = [NSProcessInfo processInfo].systemUptime;
    for (int i = 0; i < kDesktopIconCount; i++) {
        if (NSPointInRect(pt, NSInsetRect(_desktopRects[i], -6.0, -6.0))) {
            BOOL isDouble = (event.clickCount >= 2) ||
                            (_lastDesktopClickIdx == i && (now - _lastDesktopClickTime) < 0.65);
            _selectedDesktopIdx = i;
            _lastDesktopClickIdx = i;
            _lastDesktopClickTime = now;
            [self setNeedsDisplay:YES];
            if (isDouble) {
                fprintf(stderr, "[launcher] desktop double-click '%s' -> %s\n",
                        kDesktopIcons[i].title, kDesktopIcons[i].targetPath);
                fflush(stderr);
                ghostmac_spawn_bg("/usr/local/bin/ghostmac-open",
                                  "/System/Library/CoreServices/GhostMac Files.app",
                                  kDesktopIcons[i].targetPath);
            }
            return;
        }
    }

    if (_selectedDesktopIdx != -1) {
        _selectedDesktopIdx = -1;
        [self setNeedsDisplay:YES];
    }
}

- (NSMenu*)menuForEvent:(NSEvent*)event {
    (void)event;
    NSMenu* m = [[NSMenu alloc] initWithTitle:@"Desktop"];
    id tgt = _launcherTarget;
    NSMenuItem* about = [m addItemWithTitle:@"About This Mac" action:@selector(showAboutThisMac:) keyEquivalent:@""];
    about.target = tgt;
    [m addItem:[NSMenuItem separatorItem]];
    NSMenuItem* files = [m addItemWithTitle:@"Open Files" action:@selector(openFilesApp:) keyEquivalent:@""];
    files.target = tgt;
    NSMenuItem* term = [m addItemWithTitle:@"Open Terminal" action:@selector(openTerminalApp:) keyEquivalent:@""];
    term.target = tgt;
    NSMenuItem* sp = [m addItemWithTitle:@"System Preferences..." action:@selector(openSysPrefApp:) keyEquivalent:@""];
    sp.target = tgt;
    [m addItem:[NSMenuItem separatorItem]];
    NSMenuItem* sw = [m addItemWithTitle:@"Switch to Next App" action:@selector(switchNextApp:) keyEquivalent:@""];
    sw.target = tgt;
    return m;
}

@end

@interface LauncherDelegate : NSObject <NSApplicationDelegate> {
    NSWindow* _window;
    NSWindow* _aboutWindow;
}
@end

@implementation LauncherDelegate

- (NSString*)sysctlString:(const char*)name fallback:(NSString*)fb {
    size_t len = 0;
    if (sysctlbyname(name, NULL, &len, NULL, 0) != 0 || len == 0 || len > 256) return fb;
    char buf[260] = {0};
    if (sysctlbyname(name, buf, &len, NULL, 0) != 0) return fb;
    return [NSString stringWithUTF8String:buf] ?: fb;
}

- (void)openSystemReport:(id)sender {
    (void)sender;
    ghostmac_spawn_bg("/usr/local/bin/ghostmac-open", "System Information", NULL);
}

- (void)showAboutThisMac:(id)sender {
    (void)sender;
    if (!_aboutWindow) {
        _aboutWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 520, 300)
                                                   styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable)
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
        _aboutWindow.title = @"About This Mac";
        _aboutWindow.releasedWhenClosed = NO;

        NSView* cv = _aboutWindow.contentView;
        cv.wantsLayer = YES;
        cv.layer.backgroundColor = [NSColor colorWithCalibratedWhite:0.96 alpha:1.0].CGColor;

        NSImage* macIc = [[NSImage alloc] initWithContentsOfFile:@"/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/com.apple.macbookpro-15-retina-touchid-space-gray.icns"];
        NSImageView* iv = [[NSImageView alloc] initWithFrame:NSMakeRect(28, 72, 160, 160)];
        iv.image = macIc;
        iv.imageScaling = NSImageScaleProportionallyUpOrDown;
        [cv addSubview:iv];

        NSTextField* title = [NSTextField labelWithString:@"macOS Catalina"];
        title.frame = NSMakeRect(212, 212, 280, 34);
        title.font = [NSFont systemFontOfSize:26.0 weight:NSFontWeightLight];
        [cv addSubview:title];

        NSTextField* ver = [NSTextField labelWithString:@"Version 10.15.7 (Build 19H15)"];
        ver.frame = NSMakeRect(214, 190, 280, 18);
        ver.font = [NSFont systemFontOfSize:12.0 weight:NSFontWeightSemibold];
        [cv addSubview:ver];

        NSString* model = [self sysctlString:"hw.model" fallback:@"MacBookPro16,1"];
        NSString* cpu = [self sysctlString:"machdep.cpu.brand_string" fallback:@"Intel Core i9"];
        uint64_t memBytes = 0;
        size_t memLen = sizeof(memBytes);
        sysctlbyname("hw.memsize", &memBytes, &memLen, NULL, 0);
        double memGB = memBytes > 0 ? (double)memBytes / (1024.0 * 1024.0 * 1024.0) : 6.0;

        NSArray<NSArray<NSString*>*>* specs = @[
            @[@"Model", model],
            @[@"Processor", cpu],
            @[@"Memory", [NSString stringWithFormat:@"%.0f GB DDR4", memGB]],
            @[@"Graphics", @"GhostMac Metal Host"],
            @[@"Display", @"3072 × 1920 Retina"],
        ];
        for (NSUInteger i = 0; i < specs.count; i++) {
            CGFloat ry = 152.0 - i * 20.0;
            NSTextField* k = [NSTextField labelWithString:specs[i][0]];
            k.frame = NSMakeRect(214, ry, 72, 16);
            k.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightSemibold];
            k.textColor = [NSColor colorWithCalibratedWhite:0.20 alpha:1.0];
            [cv addSubview:k];

            NSTextField* v = [NSTextField labelWithString:specs[i][1]];
            v.frame = NSMakeRect(290, ry, 214, 16);
            v.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular];
            v.textColor = [NSColor colorWithCalibratedWhite:0.35 alpha:1.0];
            v.lineBreakMode = NSLineBreakByTruncatingTail;
            [cv addSubview:v];
        }

        NSButton* reportBtn = [NSButton buttonWithTitle:@"System Report..." target:self action:@selector(openSystemReport:)];
        reportBtn.frame = NSMakeRect(212, 24, 136, 28);
        reportBtn.bezelStyle = NSBezelStyleRounded;
        [cv addSubview:reportBtn];
    }
    [_aboutWindow center];
    [_aboutWindow makeKeyAndOrderFront:nil];
}

- (void)openFilesApp:(id)sender {
    (void)sender;
    ghostmac_dock_activate_slot(0);
}

- (void)openTerminalApp:(id)sender {
    (void)sender;
    ghostmac_dock_activate_slot(1);
}

- (void)openSysPrefApp:(id)sender {
    (void)sender;
    ghostmac_dock_activate_slot(2);
}

- (void)switchNextApp:(id)sender {
    (void)sender;
    ghostmac_spawn_bg("/usr/local/bin/ghostmac-switch", "next", NULL);
}

- (void)buildMenu {
    NSMenu* menubar = [[NSMenu alloc] init];
    NSMenuItem* appItem = [[NSMenuItem alloc] init];
    [menubar addItem:appItem];
    NSMenu* appMenu = [[NSMenu alloc] initWithTitle:@"Desktop"];
    [appMenu addItemWithTitle:@"About This Mac" action:@selector(showAboutThisMac:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Open Files" action:@selector(openFilesApp:) keyEquivalent:@"f"];
    [appMenu addItemWithTitle:@"Switch to Next App" action:@selector(switchNextApp:) keyEquivalent:@"\t"];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Quit Desktop" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;
    [NSApp setMainMenu:menubar];
}

- (void)applicationDidFinishLaunching:(NSNotification*)note {
    (void)note;
    [self buildMenu];
    NSScreen* scr = [NSScreen mainScreen];
    NSRect full = scr ? scr.frame : NSMakeRect(0, 0, 3072, 1920);
    CGFloat menuH = 22.0;
    NSRect winRect = NSMakeRect(0, 0, full.size.width, full.size.height - menuH);

    _window = [[NSWindow alloc] initWithContentRect:winRect
                                          styleMask:NSWindowStyleMaskBorderless
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.title = @"GhostMac Desktop";
    _window.backgroundColor = [NSColor blackColor];
    _window.opaque = YES;
    _window.releasedWhenClosed = NO;
    _window.acceptsMouseMovedEvents = YES;

    DesktopCanvasView* view = [[DesktopCanvasView alloc] initWithFrame:NSMakeRect(0, 0, winRect.size.width, winRect.size.height)];
    view.launcherTarget = self;
    _window.contentView = view;
    [_window makeKeyAndOrderFront:nil];
    [_window display];
    [NSApp activateIgnoringOtherApps:YES];
    fprintf(stderr, "[launcher] GhostMac Desktop ready %.0fx%.0f\n", winRect.size.width, winRect.size.height);
    fflush(stderr);
}

@end

int main(int argc, const char* argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        NSApplication* app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        LauncherDelegate* del = [[LauncherDelegate alloc] init];
        app.delegate = del;
        [app run];
    }
    return 0;
}
