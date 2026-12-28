// SPDX-License-Identifier: MITNC-1.0
// GhostMac Phase 4 (M4.31): In-process Catalina Wallpaper & Interactive Dock Backdrop
// Zero DSMOS bypass — injected via libghostmac_scanout.dylib so every unsandboxed Catalina app
// floats over the Catalina Island wallpaper, authentic Dock icons, live running dots, and clock pill
// even with Screen-Recording TCC (tccd) disabled.

#import <Cocoa/Cocoa.h>
#include <dirent.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

extern char** environ;

struct BackdropDockAppDef {
    const char* name;
    const char* procMatch;
    const char* bundlePath;
};

static const struct BackdropDockAppDef kBackdropApps[] = {
    {"Terminal", "Terminal", "/System/Applications/Utilities/Terminal.app"},
    {"System Preferences", "System Preferences", "/System/Applications/System Preferences.app"},
    {"Activity Monitor", "Activity Monitor", "/System/Applications/Utilities/Activity Monitor.app"},
    {"System Information", "System Information", "/System/Applications/Utilities/System Information.app"},
    {"Disk Utility", "Disk Utility", "/System/Applications/Utilities/Disk Utility.app"},
    {"Font Book", "Font Book", "/System/Applications/Font Book.app"},
    {"Console", "Console", "/System/Applications/Utilities/Console.app"},
    {"Script Editor", "Script Editor", "/System/Applications/Utilities/Script Editor.app"},
    {"Automator", "Automator", "/System/Applications/Automator.app"},
};
static const int kBackdropAppCount = (int)(sizeof(kBackdropApps) / sizeof(kBackdropApps[0]));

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

static void backdrop_spawn_bg(const char* tool, const char* arg) {
    pid_t pid = 0;
    char* const argv[] = {(char*)tool, (char*)arg, NULL};
    int rc = posix_spawn(&pid, tool, NULL, NULL, argv, environ);
    fprintf(stderr, "[backdrop] spawn %s \"%s\" -> rc=%d pid=%d\n", tool, arg, rc, (int)pid);
    fflush(stderr);
}

static BOOL backdrop_is_app_running(const char* matchName) {
    DIR* dir = opendir("/private/tmp/ghostmac_apps");
    if (!dir) return NO;
    BOOL found = NO;
    struct dirent* ent;
    while ((ent = readdir(dir)) != NULL) {
        if (ent->d_name[0] < '0' || ent->d_name[0] > '9') continue;
        long p = strtol(ent->d_name, NULL, 10);
        if (p <= 0 || kill((pid_t)p, 0) != 0) continue;
        char path[160];
        snprintf(path, sizeof(path), "/private/tmp/ghostmac_apps/%s", ent->d_name);
        FILE* f = fopen(path, "r");
        if (!f) continue;
        char buf[128] = {0};
        if (fgets(buf, sizeof(buf), f)) {
            if (strcasestr(buf, matchName) != NULL) {
                found = YES;
            }
        }
        fclose(f);
        if (found) break;
    }
    closedir(dir);
    return found;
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
    NSRect _iconRects[16];
    NSRect _badgeRect;
    BOOL _running[16];
    NSString* _clockText;
    NSTimer* _pollTimer;
}
- (int)handleClickAtWindowPoint:(NSPoint)pt;
@end

@implementation GhostMacBackdropView

- (NSImage*)loadAppIconForBundlePath:(NSString*)path {
    NSBundle* bundle = [NSBundle bundleWithPath:path];
    if (bundle) {
        NSString* iconFile = bundle.infoDictionary[@"CFBundleIconFile"];
        if (!iconFile || iconFile.length == 0) {
            iconFile = bundle.infoDictionary[@"CFBundleIconName"];
        }
        if (iconFile && iconFile.length > 0) {
            NSString* base = [iconFile hasSuffix:@".icns"] ? iconFile : [iconFile stringByAppendingString:@".icns"];
            NSString* resPath = [path stringByAppendingPathComponent:[@"Contents/Resources" stringByAppendingPathComponent:base]];
            NSImage* ic = [[NSImage alloc] initWithContentsOfFile:resPath];
            if (ic && ic.size.width > 1.0) return ic;
        }
    }
    NSImage* wsIcon = [[NSWorkspace sharedWorkspace] iconForFile:path];
    if (wsIcon) return wsIcon;
    return [NSImage imageNamed:NSImageNameApplicationIcon] ?: [[NSImage alloc] initWithSize:NSMakeSize(64, 64)];
}

- (NSString*)formattedClock {
    time_t now = time(NULL);
    struct tm lt;
    localtime_r(&now, &lt);
    return [NSString stringWithFormat:@"%02d:%02d", lt.tm_hour, lt.tm_min];
}

- (void)computeLayoutForBounds:(NSRect)b {
    NSString* badgeStr = [NSString stringWithFormat:@"%@  |  Switch App ▸", _clockText ?: @"--:--"];
    NSDictionary* badgeAttrs = @{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:14.0 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:1.0 alpha:0.95]
    };
    NSSize bs = [badgeStr sizeWithAttributes:badgeAttrs];
    _badgeRect = NSMakeRect(b.size.width - bs.width - 52.0, b.size.height - 46.0, bs.width + 32.0, 32.0);

    CGFloat iconSize = 104.0;
    CGFloat spacing = 24.0;
    CGFloat padX = 32.0;
    CGFloat dockW = kBackdropAppCount * iconSize + (kBackdropAppCount - 1) * spacing + padX * 2.0;
    CGFloat dockX = (b.size.width - dockW) * 0.5;
    CGFloat dockY = 30.0;
    for (int i = 0; i < kBackdropAppCount; i++) {
        CGFloat ix = dockX + padX + i * (iconSize + spacing);
        CGFloat iy = dockY + 26.0;
        _iconRects[i] = NSMakeRect(ix, iy, iconSize, iconSize);
    }
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _wallpaper = [[NSImage alloc] initWithContentsOfFile:@"/usr/local/share/catalina-wallpaper.jpg"];
        _icons = [NSMutableArray arrayWithCapacity:kBackdropAppCount];
        for (int i = 0; i < kBackdropAppCount; i++) {
            NSString* path = [NSString stringWithUTF8String:kBackdropApps[i].bundlePath];
            [_icons addObject:[self loadAppIconForBundlePath:path]];
        }
        _clockText = [self formattedClock];
        [self computeLayoutForBounds:frameRect];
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
    for (int i = 0; i < kBackdropAppCount; i++) {
        BOOL now = backdrop_is_app_running(kBackdropApps[i].procMatch);
        if (now != _running[i]) {
            _running[i] = now;
            changed = YES;
        }
    }
    NSString* clk = [self formattedClock];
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
    [self computeLayoutForBounds:b];

    // Top-right live clock & app switcher pill
    NSString* badgeStr = [NSString stringWithFormat:@"%@  |  Switch App ▸", _clockText ?: @"--:--"];
    NSDictionary* badgeAttrs = @{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:14.0 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:1.0 alpha:0.95]
    };
    NSBezierPath* badgePath = [NSBezierPath bezierPathWithRoundedRect:_badgeRect xRadius:12.0 yRadius:12.0];
    [[NSColor colorWithCalibratedWhite:0.12 alpha:0.58] setFill];
    [badgePath fill];
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.28] setStroke];
    badgePath.lineWidth = 1.0;
    [badgePath stroke];
    [badgeStr drawAtPoint:NSMakePoint(_badgeRect.origin.x + 16.0, _badgeRect.origin.y + 7.0)
           withAttributes:badgeAttrs];

    // Translucent bottom Dock
    CGFloat iconSize = 104.0;
    CGFloat spacing = 24.0;
    CGFloat padX = 32.0;
    CGFloat dockW = kBackdropAppCount * iconSize + (kBackdropAppCount - 1) * spacing + padX * 2.0;
    CGFloat dockH = 148.0;
    CGFloat dockX = (b.size.width - dockW) * 0.5;
    CGFloat dockY = 30.0;
    NSRect dockRect = NSMakeRect(dockX, dockY, dockW, dockH);

    [NSGraphicsContext saveGraphicsState];
    NSShadow* sh = [[NSShadow alloc] init];
    sh.shadowOffset = NSMakeSize(0, -4);
    sh.shadowBlurRadius = 24.0;
    sh.shadowColor = [NSColor colorWithCalibratedWhite:0.0 alpha:0.42];
    [sh set];
    NSBezierPath* dockPath = [NSBezierPath bezierPathWithRoundedRect:dockRect xRadius:30.0 yRadius:30.0];
    [[NSColor colorWithCalibratedWhite:0.95 alpha:0.58] setFill];
    [dockPath fill];
    [NSGraphicsContext restoreGraphicsState];

    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.48] setStroke];
    dockPath.lineWidth = 1.5;
    [dockPath stroke];

    for (int i = 0; i < kBackdropAppCount; i++) {
        NSRect ir = _iconRects[i];
        NSImage* icon = _icons[i];
        [icon drawInRect:ir fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];

        if (_running[i]) {
            NSRect dotRect = NSMakeRect(ir.origin.x + iconSize * 0.5 - 5.0, dockY + 10.0, 10.0, 10.0);
            NSBezierPath* dot = [NSBezierPath bezierPathWithOvalInRect:dotRect];
            [[NSColor colorWithCalibratedRed:0.10 green:0.12 blue:0.16 alpha:0.88] setFill];
            [dot fill];
        }
    }
}

- (int)handleClickAtWindowPoint:(NSPoint)pt {
    [self computeLayoutForBounds:self.bounds];
    if (NSPointInRect(pt, NSInsetRect(_badgeRect, -8.0, -8.0))) {
        backdrop_spawn_bg("/usr/local/bin/ghostmac-switch", "next");
        return 1;
    }
    for (int i = 0; i < kBackdropAppCount; i++) {
        NSRect hit = NSInsetRect(_iconRects[i], -10.0, -24.0);
        if (NSPointInRect(pt, hit)) {
            const char* name = kBackdropApps[i].name;
            BOOL running = backdrop_is_app_running(kBackdropApps[i].procMatch);
            fprintf(stderr, "[backdrop] dock click '%s' running=%d at (%.1f,%.1f)\n",
                    name, running ? 1 : 0, pt.x, pt.y);
            fflush(stderr);
            if (running) {
                backdrop_spawn_bg("/usr/local/bin/ghostmac-switch", name);
            } else {
                backdrop_spawn_bg("/usr/local/bin/ghostmac-open", name);
            }
            return 1;
        }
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
