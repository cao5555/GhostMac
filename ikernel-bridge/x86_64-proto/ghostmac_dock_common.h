// SPDX-License-Identifier: MITNC-1.0
// GhostMac Phase 4 (M4.32): Shared Dock Definition, Layout, Rendering & Hit-Testing
// Used by both GhostMac Desktop.app (ghostmac_launcher.m) and in-process backdrop (libghostmac_backdrop.m).

#ifndef GHOSTMAC_DOCK_COMMON_H
#define GHOSTMAC_DOCK_COMMON_H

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

struct GhostMacDockAppDef {
    const char* name;
    const char* procMatch;
    const char* bundlePath;
    const char* fallbackIcns;
};

static const struct GhostMacDockAppDef kDockApps[] = {
    {"Files", "GhostMac Files", "/System/Library/CoreServices/GhostMac Files.app", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/FinderIcon.icns"},
    {"Terminal", "Terminal", "/System/Applications/Utilities/Terminal.app", NULL},
    {"System Preferences", "System Preferences", "/System/Applications/System Preferences.app", NULL},
    {"Activity Monitor", "Activity Monitor", "/System/Applications/Utilities/Activity Monitor.app", NULL},
    {"System Information", "System Information", "/System/Applications/Utilities/System Information.app", NULL},
    {"Disk Utility", "Disk Utility", "/System/Applications/Utilities/Disk Utility.app", NULL},
    {"Font Book", "Font Book", "/System/Applications/Font Book.app", NULL},
    {"Console", "Console", "/System/Applications/Utilities/Console.app", NULL},
    {"Script Editor", "Script Editor", "/System/Applications/Utilities/Script Editor.app", NULL},
    {"Automator", "Automator", "/System/Applications/Automator.app", NULL},
};
static const int kDockAppCount = (int)(sizeof(kDockApps) / sizeof(kDockApps[0]));
static const char* kDockTrashIcns = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/TrashIcon.icns";

static inline void ghostmac_spawn_bg(const char* tool, const char* arg1, const char* arg2) {
    pid_t pid = 0;
    char* const argv[] = {(char*)tool, (char*)arg1, (char*)arg2, NULL};
    int rc = posix_spawn(&pid, tool, NULL, NULL, argv, environ);
    fprintf(stderr, "[dock] spawn %s \"%s\" %s%s%s -> rc=%d pid=%d\n",
            tool, arg1 ?: "", arg2 ? "\"" : "", arg2 ?: "", arg2 ? "\"" : "", rc, (int)pid);
    fflush(stderr);
}

static inline BOOL ghostmac_is_app_running(const char* matchName) {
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

static inline NSImage* ghostmac_load_icon(NSString* bundlePath, NSString* fallbackIcns) {
    if (bundlePath && bundlePath.length > 0) {
        NSBundle* bundle = [NSBundle bundleWithPath:bundlePath];
        if (bundle) {
            NSString* iconFile = bundle.infoDictionary[@"CFBundleIconFile"];
            if (!iconFile || iconFile.length == 0) {
                iconFile = bundle.infoDictionary[@"CFBundleIconName"];
            }
            if (iconFile && iconFile.length > 0) {
                NSString* base = [iconFile hasSuffix:@".icns"] ? iconFile : [iconFile stringByAppendingString:@".icns"];
                NSString* resPath = [bundlePath stringByAppendingPathComponent:[@"Contents/Resources" stringByAppendingPathComponent:base]];
                NSImage* ic = [[NSImage alloc] initWithContentsOfFile:resPath];
                if (ic && ic.size.width > 1.0) return ic;
            }
        }
    }
    if (fallbackIcns && fallbackIcns.length > 0) {
        NSImage* fb = [[NSImage alloc] initWithContentsOfFile:fallbackIcns];
        if (fb && fb.size.width > 1.0) return fb;
    }
    if (bundlePath && bundlePath.length > 0) {
        NSImage* wsIcon = [[NSWorkspace sharedWorkspace] iconForFile:bundlePath];
        if (wsIcon && wsIcon.size.width > 1.0) return wsIcon;
    }
    return [NSImage imageNamed:NSImageNameApplicationIcon] ?: [[NSImage alloc] initWithSize:NSMakeSize(64, 64)];
}

static inline NSString* ghostmac_formatted_clock(void) {
    time_t now = time(NULL);
    struct tm lt;
    localtime_r(&now, &lt);
    return [NSString stringWithFormat:@"%02d:%02d", lt.tm_hour, lt.tm_min];
}

struct GhostMacDockLayout {
    NSRect badgeRect;
    NSRect dockRect;
    NSRect iconRects[16];
    CGFloat sepX;
    NSRect trashRect;
};

static inline void ghostmac_compute_dock_layout(NSRect b, NSString* clockText, struct GhostMacDockLayout* out) {
    NSString* badgeStr = [NSString stringWithFormat:@"%@  |  Switch App ▸", clockText ?: @"--:--"];
    NSDictionary* badgeAttrs = @{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:14.0 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:1.0 alpha:0.95]
    };
    NSSize bs = [badgeStr sizeWithAttributes:badgeAttrs];
    out->badgeRect = NSMakeRect(b.size.width - bs.width - 52.0, b.size.height - 46.0, bs.width + 32.0, 32.0);

    const CGFloat iconSize = 96.0;
    const CGFloat spacing = 22.0;
    const CGFloat padX = 30.0;
    const CGFloat sepWidth = 24.0;
    const CGFloat dockH = 140.0;
    const CGFloat dockY = 28.0;

    CGFloat appsW = kDockAppCount * iconSize + (kDockAppCount - 1) * spacing;
    CGFloat dockW = padX + appsW + sepWidth + iconSize + padX;
    CGFloat dockX = (b.size.width - dockW) * 0.5;
    out->dockRect = NSMakeRect(dockX, dockY, dockW, dockH);

    for (int i = 0; i < kDockAppCount; i++) {
        CGFloat ix = dockX + padX + i * (iconSize + spacing);
        CGFloat iy = dockY + 26.0;
        out->iconRects[i] = NSMakeRect(ix, iy, iconSize, iconSize);
    }
    out->sepX = dockX + padX + appsW + sepWidth * 0.5;
    out->trashRect = NSMakeRect(dockX + padX + appsW + sepWidth, dockY + 26.0, iconSize, iconSize);
}

static inline void ghostmac_draw_dock_chrome(
    NSRect bounds,
    NSString* clockText,
    NSArray<NSImage*>* icons,
    NSImage* trashIcon,
    const BOOL* running,
    int hoverSlot,
    const struct GhostMacDockLayout* layout
) {
    (void)bounds;
    // Top-right live clock & app switcher pill
    NSString* badgeStr = [NSString stringWithFormat:@"%@  |  Switch App ▸", clockText ?: @"--:--"];
    NSDictionary* badgeAttrs = @{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:14.0 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:1.0 alpha:0.95]
    };
    NSBezierPath* badgePath = [NSBezierPath bezierPathWithRoundedRect:layout->badgeRect xRadius:12.0 yRadius:12.0];
    [[NSColor colorWithCalibratedWhite:0.12 alpha:0.58] setFill];
    [badgePath fill];
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.28] setStroke];
    badgePath.lineWidth = 1.0;
    [badgePath stroke];
    [badgeStr drawAtPoint:NSMakePoint(layout->badgeRect.origin.x + 16.0, layout->badgeRect.origin.y + 7.0)
           withAttributes:badgeAttrs];

    // Translucent rounded Dock with ambient shadow
    [NSGraphicsContext saveGraphicsState];
    NSShadow* sh = [[NSShadow alloc] init];
    sh.shadowOffset = NSMakeSize(0, -4);
    sh.shadowBlurRadius = 24.0;
    sh.shadowColor = [NSColor colorWithCalibratedWhite:0.0 alpha:0.42];
    [sh set];
    NSBezierPath* dockPath = [NSBezierPath bezierPathWithRoundedRect:layout->dockRect xRadius:28.0 yRadius:28.0];
    [[NSColor colorWithCalibratedWhite:0.95 alpha:0.58] setFill];
    [dockPath fill];
    [NSGraphicsContext restoreGraphicsState];

    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.48] setStroke];
    dockPath.lineWidth = 1.5;
    [dockPath stroke];

    // App icons + running indicator dots
    for (int i = 0; i < kDockAppCount; i++) {
        NSRect ir = layout->iconRects[i];
        if (i < (int)icons.count) {
            NSImage* icon = icons[i];
            NSRect drawIr = (hoverSlot == i) ? NSInsetRect(ir, -4.0, -4.0) : ir;
            if (hoverSlot == i) drawIr.origin.y += 4.0;
            [icon drawInRect:drawIr fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
        }
        if (running && running[i]) {
            NSRect dotRect = NSMakeRect(ir.origin.x + ir.size.width * 0.5 - 4.5, layout->dockRect.origin.y + 9.0, 9.0, 9.0);
            NSBezierPath* dot = [NSBezierPath bezierPathWithOvalInRect:dotRect];
            [[NSColor colorWithCalibratedRed:0.10 green:0.12 blue:0.16 alpha:0.90] setFill];
            [dot fill];
        }
    }

    // Subtle frosted divider before Trash
    NSRect sepRect = NSMakeRect(layout->sepX - 0.75, layout->dockRect.origin.y + 22.0, 1.5, layout->dockRect.size.height - 44.0);
    [[NSColor colorWithCalibratedWhite:0.15 alpha:0.28] setFill];
    NSRectFillUsingOperation(sepRect, NSCompositingOperationSourceOver);

    // Trash icon
    if (trashIcon) {
        NSRect tr = layout->trashRect;
        NSRect drawTr = (hoverSlot == kDockAppCount) ? NSInsetRect(tr, -4.0, -4.0) : tr;
        if (hoverSlot == kDockAppCount) drawTr.origin.y += 4.0;
        [trashIcon drawInRect:drawTr fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
    }

    // Hover tooltip pill directly above hovered slot
    if (hoverSlot >= 0 && hoverSlot <= kDockAppCount) {
        const char* labelC = (hoverSlot == kDockAppCount) ? "Trash" : kDockApps[hoverSlot].name;
        NSRect targetRect = (hoverSlot == kDockAppCount) ? layout->trashRect : layout->iconRects[hoverSlot];
        NSString* tip = [NSString stringWithUTF8String:labelC];
        NSDictionary* tipAttrs = @{
            NSFontAttributeName: [NSFont systemFontOfSize:13.0 weight:NSFontWeightMedium],
            NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:1.0 alpha:0.96]
        };
        NSSize ts = [tip sizeWithAttributes:tipAttrs];
        CGFloat pw = ts.width + 26.0;
        CGFloat ph = 28.0;
        CGFloat px = NSMidX(targetRect) - pw * 0.5;
        CGFloat py = NSMaxY(layout->dockRect) + 12.0;
        NSRect tipRect = NSMakeRect(px, py, pw, ph);
        NSBezierPath* tipPath = [NSBezierPath bezierPathWithRoundedRect:tipRect xRadius:10.0 yRadius:10.0];
        [[NSColor colorWithCalibratedWhite:0.10 alpha:0.78] setFill];
        [tipPath fill];
        [[NSColor colorWithCalibratedWhite:1.0 alpha:0.22] setStroke];
        tipPath.lineWidth = 1.0;
        [tipPath stroke];
        [tip drawAtPoint:NSMakePoint(px + 13.0, py + 5.0) withAttributes:tipAttrs];
    }
}

static inline int ghostmac_dock_hit_slot(NSPoint pt, const struct GhostMacDockLayout* layout) {
    for (int i = 0; i < kDockAppCount; i++) {
        NSRect hit = NSInsetRect(layout->iconRects[i], -10.0, -24.0);
        if (NSPointInRect(pt, hit)) return i;
    }
    NSRect trashHit = NSInsetRect(layout->trashRect, -10.0, -24.0);
    if (NSPointInRect(pt, trashHit)) return kDockAppCount;
    return -1;
}

static inline void ghostmac_dock_activate_slot(int slot) {
    if (slot < 0 || slot > kDockAppCount) return;
    if (slot == kDockAppCount) {
        ghostmac_spawn_bg("/usr/local/bin/ghostmac-open", "/System/Library/CoreServices/GhostMac Files.app", "/var/root/.Trash");
        return;
    }
    const char* name = kDockApps[slot].name;
    BOOL running = ghostmac_is_app_running(kDockApps[slot].procMatch);
    if (running) {
        ghostmac_spawn_bg("/usr/local/bin/ghostmac-switch", name, NULL);
    } else {
        ghostmac_spawn_bg("/usr/local/bin/ghostmac-open", name, NULL);
    }
}

#endif
