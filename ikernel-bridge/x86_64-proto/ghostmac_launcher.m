// SPDX-License-Identifier: MITNC-1.0
// GhostMac Phase 4 (M4.29): Native Open-Source macOS 10.15.7 Catalina Desktop & Dock Launcher
// Zero DSMOS bypass — renders authentic Catalina wallpaper, real app .icns icons, running-app
// dot indicators, and 1-click launch/focus via ghostmac-open / ghostmac-switch.

#import <Cocoa/Cocoa.h>
#include <dirent.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

extern char** environ;

struct DockAppDef {
    const char* name;
    const char* procMatch;
    const char* bundlePath;
};

static const struct DockAppDef kDockApps[] = {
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
static const int kDockAppCount = (int)(sizeof(kDockApps) / sizeof(kDockApps[0]));

static void spawn_bg_cmd(const char* tool, const char* arg) {
    pid_t pid = 0;
    char* const argv[] = {(char*)tool, (char*)arg, NULL};
    int rc = posix_spawn(&pid, tool, NULL, NULL, argv, environ);
    fprintf(stderr, "[launcher] spawn %s \"%s\" -> rc=%d pid=%d\n", tool, arg, rc, (int)pid);
    fflush(stderr);
}

static BOOL is_app_running(const char* matchName) {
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

@interface DesktopCanvasView : NSView {
    NSImage* _wallpaper;
    NSMutableArray<NSImage*>* _icons;
    NSRect _iconRects[16];
    NSRect _badgeRect;
    BOOL _running[16];
    NSString* _clockText;
    BOOL _loggedLayout;
    NSTimer* _pollTimer;
}
@end

@implementation DesktopCanvasView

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

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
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
            [_icons addObject:[self loadAppIconForBundlePath:path]];
        }
        _clockText = [self formattedClock];
        [self updateRunningStates:nil];
        _pollTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                      target:self
                                                    selector:@selector(updateRunningStates:)
                                                    userInfo:nil
                                                     repeats:YES];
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
        BOOL now = is_app_running(kDockApps[i].procMatch);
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

    // Subtle top-right pill showing live clock + hot-corner app switcher (x >= 0.94, y <= 0.025)
    NSString* badgeStr = [NSString stringWithFormat:@"%@  |  Switch App ▸", _clockText ?: @"--:--"];
    NSDictionary* badgeAttrs = @{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:14.0 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:1.0 alpha:0.95]
    };
    NSSize bs = [badgeStr sizeWithAttributes:badgeAttrs];
    NSRect badgeRect = NSMakeRect(b.size.width - bs.width - 52.0, b.size.height - 46.0, bs.width + 32.0, 32.0);
    _badgeRect = badgeRect;
    NSBezierPath* badgePath = [NSBezierPath bezierPathWithRoundedRect:badgeRect xRadius:12.0 yRadius:12.0];
    [[NSColor colorWithCalibratedWhite:0.12 alpha:0.58] setFill];
    [badgePath fill];
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.28] setStroke];
    badgePath.lineWidth = 1.0;
    [badgePath stroke];
    [badgeStr drawAtPoint:NSMakePoint(badgeRect.origin.x + 16.0, badgeRect.origin.y + 7.0)
           withAttributes:badgeAttrs];

    // GhostMac Catalina-style translucent Dock (centered at bottom)
    CGFloat iconSize = 104.0;
    CGFloat spacing = 24.0;
    CGFloat padX = 32.0;
    CGFloat dockW = kDockAppCount * iconSize + (kDockAppCount - 1) * spacing + padX * 2.0;
    CGFloat dockH = 148.0;
    CGFloat dockX = (b.size.width - dockW) * 0.5;
    CGFloat dockY = 30.0;
    NSRect dockRect = NSMakeRect(dockX, dockY, dockW, dockH);

    // Soft ambient shadow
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

    CGFloat screenH = self.window.screen ? self.window.screen.frame.size.height : b.size.height + 22.0;
    CGFloat screenW = self.window.screen ? self.window.screen.frame.size.width : b.size.width;

    NSDictionary* labelAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:13.0 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:0.08 alpha:0.92]
    };

    for (int i = 0; i < kDockAppCount; i++) {
        CGFloat ix = dockX + padX + i * (iconSize + spacing);
        CGFloat iy = dockY + 26.0;
        NSRect ir = NSMakeRect(ix, iy, iconSize, iconSize);
        _iconRects[i] = ir;

        NSImage* icon = _icons[i];
        [icon drawInRect:ir fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];

        if (_running[i]) {
            NSRect dotRect = NSMakeRect(ix + iconSize * 0.5 - 5.0, dockY + 10.0, 10.0, 10.0);
            NSBezierPath* dot = [NSBezierPath bezierPathWithOvalInRect:dotRect];
            [[NSColor colorWithCalibratedRed:0.10 green:0.12 blue:0.16 alpha:0.88] setFill];
            [dot fill];
        }

        if (!_loggedLayout) {
            CGFloat cx = ix + iconSize * 0.5;
            CGFloat cy_ns = iy + iconSize * 0.5;
            CGFloat nx = cx / screenW;
            CGFloat ny = (screenH - cy_ns) / screenH;
            fprintf(stderr, "[launcher] dock[%d] %s center=(%.4f,%.4f)\n",
                    i, kDockApps[i].name, nx, ny);
        }
    }
    if (!_loggedLayout) {
        _loggedLayout = YES;
        fflush(stderr);
    }

    // Subtle GhostMac footer pill directly above Dock (shows title)
    NSString* titleStr = @"GhostMac Catalina 10.15.7";
    NSSize ts = [titleStr sizeWithAttributes:labelAttrs];
    NSRect pill = NSMakeRect((b.size.width - ts.width - 28.0) * 0.5, dockY + dockH + 14.0, ts.width + 28.0, 26.0);
    NSBezierPath* pillPath = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:13.0 yRadius:13.0];
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.55] setFill];
    [pillPath fill];
    [titleStr drawAtPoint:NSMakePoint(pill.origin.x + 14.0, pill.origin.y + 4.0) withAttributes:labelAttrs];
}

- (void)mouseDown:(NSEvent*)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    if (NSPointInRect(pt, NSInsetRect(_badgeRect, -8.0, -8.0))) {
        spawn_bg_cmd("/usr/local/bin/ghostmac-switch", "next");
        return;
    }
    for (int i = 0; i < kDockAppCount; i++) {
        // Expand hit target vertically slightly to cover running dot & Dock padding
        NSRect hit = NSInsetRect(_iconRects[i], -10.0, -24.0);
        if (NSPointInRect(pt, hit)) {
            const char* name = kDockApps[i].name;
            BOOL running = is_app_running(kDockApps[i].procMatch);
            fprintf(stderr, "[launcher] clicked '%s' running=%d at (%.1f,%.1f)\n",
                    name, running ? 1 : 0, pt.x, pt.y);
            fflush(stderr);
            if (running) {
                spawn_bg_cmd("/usr/local/bin/ghostmac-switch", name);
            } else {
                spawn_bg_cmd("/usr/local/bin/ghostmac-open", name);
            }
            return;
        }
    }
}

@end

@interface LauncherDelegate : NSObject <NSApplicationDelegate> {
    NSWindow* _window;
}
@end

@implementation LauncherDelegate

- (void)switchNextApp:(id)sender {
    (void)sender;
    spawn_bg_cmd("/usr/local/bin/ghostmac-switch", "next");
}

- (void)buildMenu {
    NSMenu* menubar = [[NSMenu alloc] init];
    NSMenuItem* appItem = [[NSMenuItem alloc] init];
    [menubar addItem:appItem];
    NSMenu* appMenu = [[NSMenu alloc] initWithTitle:@"Desktop"];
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

    DesktopCanvasView* view = [[DesktopCanvasView alloc] initWithFrame:NSMakeRect(0, 0, winRect.size.width, winRect.size.height)];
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
