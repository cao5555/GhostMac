// SPDX-License-Identifier: MITNC-1.0
// GhostMac Phase 4 (M4.32): Native Open-Source macOS 10.15.7 Catalina File Browser (GhostMac Files.app)
// Zero DSMOS bypass — replaces Finder browsing with a fast AppKit file manager featuring
// Favorites sidebar, sortable/searchable file list, cached Catalina icons, Preview pane,
// and 1-click launch of .app bundles via ghostmac-open / ghostmac-switch.

#import <Cocoa/Cocoa.h>
#include <dirent.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

extern char** environ;

struct SidebarFavorite {
    const char* title;
    const char* path;
    const char* iconFile;
};

static const struct SidebarFavorite kFavorites[] = {
    {"Applications", "/System/Applications", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/SidebarApplicationsFolder.icns"},
    {"Utilities", "/System/Applications/Utilities", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/SidebarUtilitiesFolder.icns"},
    {"Desktop", "/var/root/Desktop", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/SidebarDesktopFolder.icns"},
    {"Home", "/var/root", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/SidebarHomeFolder.icns"},
    {"Macintosh HD", "/", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/SidebarInternalDisk.icns"},
    {"System", "/System", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/SystemFolderIcon.icns"},
    {"Trash", "/var/root/.Trash", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/TrashIcon.icns"},
};
static const int kFavoriteCount = (int)(sizeof(kFavorites) / sizeof(kFavorites[0]));

static void files_spawn_bg(const char* tool, const char* arg) {
    pid_t pid = 0;
    char* const argv[] = {(char*)tool, (char*)arg, NULL};
    int rc = posix_spawn(&pid, tool, NULL, NULL, argv, environ);
    fprintf(stderr, "[files] spawn %s \"%s\" -> rc=%d pid=%d\n", tool, arg ?: "", rc, (int)pid);
    fflush(stderr);
}

static BOOL files_is_app_running(NSString* appName) {
    const char* match = appName.UTF8String;
    if (!match || !match[0]) return NO;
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
            if (strcasestr(buf, match) != NULL) found = YES;
        }
        fclose(f);
        if (found) break;
    }
    closedir(dir);
    return found;
}

static NSString* files_format_size(unsigned long long bytes) {
    if (bytes < 1024ULL) return [NSString stringWithFormat:@"%llu B", bytes];
    if (bytes < 1024ULL * 1024ULL) return [NSString stringWithFormat:@"%.1f KB", bytes / 1024.0];
    if (bytes < 1024ULL * 1024ULL * 1024ULL) return [NSString stringWithFormat:@"%.1f MB", bytes / (1024.0 * 1024.0)];
    return [NSString stringWithFormat:@"%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0)];
}

@interface FileEntry : NSObject
@property (nonatomic, copy) NSString* name;
@property (nonatomic, copy) NSString* fullPath;
@property (nonatomic, copy) NSString* kind;
@property (nonatomic, copy) NSString* sizeText;
@property (nonatomic, copy) NSString* modText;
@property (nonatomic, assign) BOOL isDir;
@property (nonatomic, assign) BOOL isApp;
@property (nonatomic, assign) unsigned long long sizeBytes;
@end

@implementation FileEntry
@end

@interface FilesAppController : NSObject <NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate> {
    NSWindow* _window;
    NSTableView* _tableView;
    NSMutableArray<NSButton*>* _sidebarButtons;
    NSTextField* _titleLabel;
    NSSearchField* _searchField;
    NSButton* _backBtn;
    NSButton* _fwdBtn;
    NSButton* _upBtn;
    NSButton* _toolbarOpenBtn;
    NSTextField* _statusPathLabel;
    NSTextField* _statusCountLabel;

    NSImageView* _previewImage;
    NSTextField* _previewName;
    NSTextField* _previewKind;
    NSTextField* _previewSize;
    NSTextField* _previewPath;
    NSScrollView* _previewTextScroll;
    NSTextView* _previewTextView;
    NSButton* _previewOpenBtn;

    NSMutableDictionary<NSString*, NSImage*>* _iconCache;
    NSImage* _folderIcon;
    NSImage* _docIcon;

    NSString* _currentPath;
    NSMutableArray<NSString*>* _backStack;
    NSMutableArray<NSString*>* _fwdStack;
    NSMutableArray<FileEntry*>* _allEntries;
    NSMutableArray<FileEntry*>* _filteredEntries;
}
@property (nonatomic, copy) NSString* initialPath;
@end

@implementation FilesAppController

- (instancetype)init {
    self = [super init];
    if (self) {
        _iconCache = [NSMutableDictionary dictionary];
        _backStack = [NSMutableArray array];
        _fwdStack = [NSMutableArray array];
        _allEntries = [NSMutableArray array];
        _filteredEntries = [NSMutableArray array];
        _sidebarButtons = [NSMutableArray array];
        _folderIcon = [[NSImage alloc] initWithContentsOfFile:@"/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericFolderIcon.icns"];
        _docIcon = [[NSImage alloc] initWithContentsOfFile:@"/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericDocumentIcon.icns"];
        if (!_folderIcon) _folderIcon = [NSImage imageNamed:NSImageNameFolder];
        if (!_docIcon) _docIcon = [NSImage imageNamed:NSImageNameMultipleDocuments];
    }
    return self;
}

- (NSImage*)iconForEntry:(FileEntry*)entry {
    NSString* key = entry.isApp ? entry.fullPath : (entry.isDir ? @"__DIR__" : [@"__EXT__" stringByAppendingString:(entry.name.pathExtension.lowercaseString ?: @"")]);
    NSImage* cached = _iconCache[key];
    if (cached) return cached;

    NSImage* ic = nil;
    if (entry.isApp) {
        NSBundle* b = [NSBundle bundleWithPath:entry.fullPath];
        NSString* iconFile = b.infoDictionary[@"CFBundleIconFile"];
        if (!iconFile || iconFile.length == 0) iconFile = b.infoDictionary[@"CFBundleIconName"];
        if (iconFile && iconFile.length > 0) {
            NSString* base = [iconFile hasSuffix:@".icns"] ? iconFile : [iconFile stringByAppendingString:@".icns"];
            NSString* rp = [entry.fullPath stringByAppendingPathComponent:[@"Contents/Resources" stringByAppendingPathComponent:base]];
            ic = [[NSImage alloc] initWithContentsOfFile:rp];
        }
        if (!ic) ic = [[NSWorkspace sharedWorkspace] iconForFile:entry.fullPath];
    } else if (entry.isDir) {
        ic = _folderIcon;
    } else {
        NSString* ext = entry.name.pathExtension.lowercaseString;
        if ([ext isEqualToString:@"icns"]) {
            ic = [[NSImage alloc] initWithContentsOfFile:entry.fullPath];
        }
        if (!ic) ic = _docIcon;
    }
    if (!ic) ic = [NSImage imageNamed:NSImageNameApplicationIcon] ?: [[NSImage alloc] initWithSize:NSMakeSize(20, 20)];
    _iconCache[key] = ic;
    return ic;
}

- (NSString*)formatModTime:(time_t)t {
    struct tm lt;
    localtime_r(&t, &lt);
    return [NSString stringWithFormat:@"%04d-%02d-%02d %02d:%02d",
            lt.tm_year + 1900, lt.tm_mon + 1, lt.tm_mday, lt.tm_hour, lt.tm_min];
}

- (void)buildMenu {
    NSMenu* bar = [[NSMenu alloc] init];

    NSMenuItem* appItem = [[NSMenuItem alloc] init];
    [bar addItem:appItem];
    NSMenu* appMenu = [[NSMenu alloc] initWithTitle:@"Files"];
    [appMenu addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Quit Files" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;

    NSMenuItem* goItem = [[NSMenuItem alloc] init];
    [bar addItem:goItem];
    NSMenu* goMenu = [[NSMenu alloc] initWithTitle:@"Go"];
    for (int i = 0; i < kFavoriteCount; i++) {
        NSString* title = [NSString stringWithUTF8String:kFavorites[i].title];
        NSMenuItem* mi = [goMenu addItemWithTitle:title action:@selector(goFavoriteFromMenu:) keyEquivalent:@""];
        mi.tag = i;
    }
    goItem.submenu = goMenu;

    [NSApp setMainMenu:bar];
}

- (void)buildUI {
    NSScreen* scr = [NSScreen mainScreen];
    NSRect full = scr ? scr.frame : NSMakeRect(0, 0, 3072, 1920);
    CGFloat W = 1020.0;
    CGFloat H = 640.0;
    CGFloat x = (full.size.width - W) * 0.5;
    CGFloat y = MAX(200.0, (full.size.height - H) * 0.5 + 40.0);

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(x, y, W, H)
                                          styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                     NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable)
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.title = @"Files";
    _window.minSize = NSMakeSize(780, 480);
    _window.releasedWhenClosed = NO;

    NSView* root = _window.contentView;
    root.wantsLayer = YES;

    const CGFloat toolbarH = 48.0;
    const CGFloat statusH = 26.0;
    const CGFloat sidebarW = 190.0;
    const CGFloat previewW = 270.0;
    const CGFloat midH = H - toolbarH - statusH;
    const CGFloat tableW = W - sidebarW - previewW;

    // Toolbar
    NSView* toolbar = [[NSView alloc] initWithFrame:NSMakeRect(0, H - toolbarH, W, toolbarH)];
    toolbar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    toolbar.wantsLayer = YES;
    toolbar.layer.backgroundColor = [NSColor colorWithCalibratedWhite:0.94 alpha:1.0].CGColor;
    [root addSubview:toolbar];

    NSView* tbLine = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, W, 1)];
    tbLine.autoresizingMask = NSViewWidthSizable;
    tbLine.wantsLayer = YES;
    tbLine.layer.backgroundColor = [NSColor colorWithCalibratedWhite:0.80 alpha:1.0].CGColor;
    [toolbar addSubview:tbLine];

    _backBtn = [NSButton buttonWithTitle:@"◀" target:self action:@selector(goBack:)];
    _backBtn.frame = NSMakeRect(12, 11, 32, 26);
    _backBtn.bezelStyle = NSBezelStyleRounded;
    [toolbar addSubview:_backBtn];

    _fwdBtn = [NSButton buttonWithTitle:@"▶" target:self action:@selector(goForward:)];
    _fwdBtn.frame = NSMakeRect(46, 11, 32, 26);
    _fwdBtn.bezelStyle = NSBezelStyleRounded;
    [toolbar addSubview:_fwdBtn];

    _upBtn = [NSButton buttonWithTitle:@"▲" target:self action:@selector(goUp:)];
    _upBtn.frame = NSMakeRect(82, 11, 32, 26);
    _upBtn.bezelStyle = NSBezelStyleRounded;
    [toolbar addSubview:_upBtn];

    _titleLabel = [NSTextField labelWithString:@"Applications"];
    _titleLabel.frame = NSMakeRect(126, 13, 440, 22);
    _titleLabel.font = [NSFont systemFontOfSize:15.0 weight:NSFontWeightSemibold];
    _titleLabel.textColor = [NSColor colorWithCalibratedWhite:0.12 alpha:1.0];
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _titleLabel.autoresizingMask = NSViewWidthSizable;
    [toolbar addSubview:_titleLabel];

    _searchField = [[NSSearchField alloc] initWithFrame:NSMakeRect(W - 290, 12, 196, 24)];
    _searchField.placeholderString = @"Search";
    _searchField.delegate = self;
    _searchField.autoresizingMask = NSViewMinXMargin;
    [toolbar addSubview:_searchField];

    _toolbarOpenBtn = [NSButton buttonWithTitle:@"Open" target:self action:@selector(openSelectedItem:)];
    _toolbarOpenBtn.frame = NSMakeRect(W - 84, 11, 70, 26);
    _toolbarOpenBtn.bezelStyle = NSBezelStyleRounded;
    _toolbarOpenBtn.autoresizingMask = NSViewMinXMargin;
    [toolbar addSubview:_toolbarOpenBtn];

    // Left Favorites Sidebar
    NSView* sidebar = [[NSView alloc] initWithFrame:NSMakeRect(0, statusH, sidebarW, midH)];
    sidebar.autoresizingMask = NSViewHeightSizable;
    sidebar.wantsLayer = YES;
    sidebar.layer.backgroundColor = [NSColor colorWithCalibratedRed:0.92 green:0.92 blue:0.94 alpha:1.0].CGColor;
    [root addSubview:sidebar];

    NSView* sbLine = [[NSView alloc] initWithFrame:NSMakeRect(sidebarW - 1, 0, 1, midH)];
    sbLine.autoresizingMask = NSViewHeightSizable;
    sbLine.wantsLayer = YES;
    sbLine.layer.backgroundColor = [NSColor colorWithCalibratedWhite:0.80 alpha:1.0].CGColor;
    [sidebar addSubview:sbLine];

    NSTextField* favHdr = [NSTextField labelWithString:@"FAVORITES"];
    favHdr.frame = NSMakeRect(14, midH - 28, sidebarW - 24, 16);
    favHdr.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightBold];
    favHdr.textColor = [NSColor colorWithCalibratedWhite:0.45 alpha:1.0];
    favHdr.autoresizingMask = NSViewMinYMargin;
    [sidebar addSubview:favHdr];

    for (int i = 0; i < kFavoriteCount; i++) {
        NSString* title = [NSString stringWithUTF8String:kFavorites[i].title];
        NSString* iconPath = [NSString stringWithUTF8String:kFavorites[i].iconFile];
        NSButton* btn = [[NSButton alloc] initWithFrame:NSMakeRect(8, midH - 60 - i * 32, sidebarW - 16, 28)];
        btn.title = [NSString stringWithFormat:@"  %@", title];
        btn.tag = i;
        btn.bordered = NO;
        btn.alignment = NSTextAlignmentLeft;
        btn.font = [NSFont systemFontOfSize:13.0 weight:NSFontWeightRegular];
        btn.imagePosition = NSImageLeft;
        btn.imageScaling = NSImageScaleProportionallyUpOrDown;
        NSImage* ic = [[NSImage alloc] initWithContentsOfFile:iconPath];
        if (ic) {
            ic.size = NSMakeSize(18, 18);
            btn.image = ic;
        }
        btn.wantsLayer = YES;
        btn.layer.cornerRadius = 6.0;
        btn.target = self;
        btn.action = @selector(sidebarButtonClicked:);
        btn.autoresizingMask = NSViewMinYMargin;
        [sidebar addSubview:btn];
        [_sidebarButtons addObject:btn];
    }

    // Center TableView
    NSScrollView* tableScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(sidebarW, statusH, tableW, midH)];
    tableScroll.hasVerticalScroller = YES;
    tableScroll.hasHorizontalScroller = YES;
    tableScroll.autohidesScrollers = YES;
    tableScroll.borderType = NSNoBorder;
    tableScroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [root addSubview:tableScroll];

    _tableView = [[NSTableView alloc] initWithFrame:tableScroll.bounds];
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.rowHeight = 24.0;
    _tableView.usesAlternatingRowBackgroundColors = YES;
    _tableView.allowsEmptySelection = YES;
    _tableView.target = self;
    _tableView.doubleAction = @selector(tableDoubleClicked:);

    NSTableColumn* colName = [[NSTableColumn alloc] initWithIdentifier:@"name"];
    colName.title = @"Name";
    colName.width = 270;
    [_tableView addTableColumn:colName];

    NSTableColumn* colKind = [[NSTableColumn alloc] initWithIdentifier:@"kind"];
    colKind.title = @"Kind";
    colKind.width = 96;
    [_tableView addTableColumn:colKind];

    NSTableColumn* colSize = [[NSTableColumn alloc] initWithIdentifier:@"size"];
    colSize.title = @"Size";
    colSize.width = 74;
    [_tableView addTableColumn:colSize];

    NSTableColumn* colDate = [[NSTableColumn alloc] initWithIdentifier:@"date"];
    colDate.title = @"Date Modified";
    colDate.width = 114;
    [_tableView addTableColumn:colDate];

    tableScroll.documentView = _tableView;

    // Right Preview Pane
    NSView* preview = [[NSView alloc] initWithFrame:NSMakeRect(sidebarW + tableW, statusH, previewW, midH)];
    preview.autoresizingMask = NSViewMinXMargin | NSViewHeightSizable;
    preview.wantsLayer = YES;
    preview.layer.backgroundColor = [NSColor colorWithCalibratedWhite:0.97 alpha:1.0].CGColor;
    [root addSubview:preview];

    NSView* pvLine = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1, midH)];
    pvLine.autoresizingMask = NSViewHeightSizable;
    pvLine.wantsLayer = YES;
    pvLine.layer.backgroundColor = [NSColor colorWithCalibratedWhite:0.82 alpha:1.0].CGColor;
    [preview addSubview:pvLine];

    _previewImage = [[NSImageView alloc] initWithFrame:NSMakeRect((previewW - 96) * 0.5, midH - 122, 96, 96)];
    _previewImage.imageScaling = NSImageScaleProportionallyUpOrDown;
    _previewImage.autoresizingMask = NSViewMinYMargin;
    [preview addSubview:_previewImage];

    _previewName = [NSTextField labelWithString:@"Select an item"];
    _previewName.frame = NSMakeRect(16, midH - 154, previewW - 32, 22);
    _previewName.alignment = NSTextAlignmentCenter;
    _previewName.font = [NSFont systemFontOfSize:14.0 weight:NSFontWeightSemibold];
    _previewName.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _previewName.autoresizingMask = NSViewMinYMargin;
    [preview addSubview:_previewName];

    _previewKind = [NSTextField labelWithString:@""];
    _previewKind.frame = NSMakeRect(16, midH - 174, previewW - 32, 18);
    _previewKind.alignment = NSTextAlignmentCenter;
    _previewKind.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular];
    _previewKind.textColor = [NSColor colorWithCalibratedWhite:0.42 alpha:1.0];
    _previewKind.autoresizingMask = NSViewMinYMargin;
    [preview addSubview:_previewKind];

    _previewSize = [NSTextField labelWithString:@""];
    _previewSize.frame = NSMakeRect(16, midH - 192, previewW - 32, 18);
    _previewSize.alignment = NSTextAlignmentCenter;
    _previewSize.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular];
    _previewSize.textColor = [NSColor colorWithCalibratedWhite:0.42 alpha:1.0];
    _previewSize.autoresizingMask = NSViewMinYMargin;
    [preview addSubview:_previewSize];

    _previewPath = [NSTextField labelWithString:@""];
    _previewPath.frame = NSMakeRect(16, midH - 226, previewW - 32, 30);
    _previewPath.alignment = NSTextAlignmentCenter;
    _previewPath.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightRegular];
    _previewPath.textColor = [NSColor colorWithCalibratedWhite:0.50 alpha:1.0];
    _previewPath.lineBreakMode = NSLineBreakByTruncatingHead;
    _previewPath.maximumNumberOfLines = 2;
    _previewPath.autoresizingMask = NSViewMinYMargin;
    [preview addSubview:_previewPath];

    _previewTextScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(14, 58, previewW - 28, midH - 294)];
    _previewTextScroll.hasVerticalScroller = YES;
    _previewTextScroll.borderType = NSBezelBorder;
    _previewTextScroll.autoresizingMask = NSViewHeightSizable;
    _previewTextScroll.hidden = YES;
    _previewTextView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, previewW - 44, midH - 298)];
    _previewTextView.editable = NO;
    _previewTextView.font = [NSFont monospacedSystemFontOfSize:10.5 weight:NSFontWeightRegular];
    _previewTextScroll.documentView = _previewTextView;
    [preview addSubview:_previewTextScroll];

    _previewOpenBtn = [NSButton buttonWithTitle:@"Open" target:self action:@selector(openSelectedItem:)];
    _previewOpenBtn.frame = NSMakeRect((previewW - 140) * 0.5, 16, 140, 30);
    _previewOpenBtn.bezelStyle = NSBezelStyleRounded;
    _previewOpenBtn.keyEquivalent = @"\r";
    _previewOpenBtn.enabled = NO;
    [preview addSubview:_previewOpenBtn];

    // Status bar
    NSView* statusBar = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, W, statusH)];
    statusBar.autoresizingMask = NSViewWidthSizable;
    statusBar.wantsLayer = YES;
    statusBar.layer.backgroundColor = [NSColor colorWithCalibratedWhite:0.93 alpha:1.0].CGColor;
    [root addSubview:statusBar];

    NSView* stLine = [[NSView alloc] initWithFrame:NSMakeRect(0, statusH - 1, W, 1)];
    stLine.autoresizingMask = NSViewWidthSizable;
    stLine.wantsLayer = YES;
    stLine.layer.backgroundColor = [NSColor colorWithCalibratedWhite:0.80 alpha:1.0].CGColor;
    [statusBar addSubview:stLine];

    _statusPathLabel = [NSTextField labelWithString:@"/"];
    _statusPathLabel.frame = NSMakeRect(12, 4, W - 160, 18);
    _statusPathLabel.font = [NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular];
    _statusPathLabel.textColor = [NSColor colorWithCalibratedWhite:0.35 alpha:1.0];
    _statusPathLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _statusPathLabel.autoresizingMask = NSViewWidthSizable;
    [statusBar addSubview:_statusPathLabel];

    _statusCountLabel = [NSTextField labelWithString:@"0 items"];
    _statusCountLabel.frame = NSMakeRect(W - 140, 4, 128, 18);
    _statusCountLabel.alignment = NSTextAlignmentRight;
    _statusCountLabel.font = [NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular];
    _statusCountLabel.textColor = [NSColor colorWithCalibratedWhite:0.35 alpha:1.0];
    _statusCountLabel.autoresizingMask = NSViewMinXMargin;
    [statusBar addSubview:_statusCountLabel];
}

- (void)updateSidebarSelection {
    for (int i = 0; i < kFavoriteCount && i < (int)_sidebarButtons.count; i++) {
        NSString* fp = [NSString stringWithUTF8String:kFavorites[i].path];
        BOOL sel = [_currentPath isEqualToString:fp];
        _sidebarButtons[i].layer.backgroundColor = sel
            ? [NSColor colorWithCalibratedRed:0.15 green:0.46 blue:0.96 alpha:0.20].CGColor
            : [NSColor clearColor].CGColor;
    }
}

- (void)applyFilter {
    NSString* q = _searchField.stringValue.lowercaseString;
    [_filteredEntries removeAllObjects];
    for (FileEntry* e in _allEntries) {
        if (!q || q.length == 0 || [e.name.lowercaseString containsString:q]) {
            [_filteredEntries addObject:e];
        }
    }
    [_tableView reloadData];
    _statusCountLabel.stringValue = [NSString stringWithFormat:@"%lu item%s",
        (unsigned long)_filteredEntries.count, _filteredEntries.count == 1 ? "" : "s"];
}

- (void)navigateToPath:(NSString*)path recordHistory:(BOOL)record {
    if (!path || path.length == 0) return;
    NSString* std = [path stringByStandardizingPath];
    struct stat st;
    if (stat(std.UTF8String, &st) != 0 || !S_ISDIR(st.st_mode)) {
        return;
    }
    if (record && _currentPath && ![_currentPath isEqualToString:std]) {
        [_backStack addObject:_currentPath];
        [_fwdStack removeAllObjects];
    }
    _currentPath = std;
    NSString* last = std.lastPathComponent;
    NSString* title = ([std isEqualToString:@"/"]) ? @"Macintosh HD" : (last.length > 0 ? last : std);
    _titleLabel.stringValue = title;
    _window.title = title;
    _statusPathLabel.stringValue = std;
    _backBtn.enabled = (_backStack.count > 0);
    _fwdBtn.enabled = (_fwdStack.count > 0);
    _upBtn.enabled = ![std isEqualToString:@"/"];
    [self updateSidebarSelection];

    [_allEntries removeAllObjects];
    DIR* dir = opendir(std.UTF8String);
    if (dir) {
        struct dirent* ent;
        while ((ent = readdir(dir)) != NULL) {
            if (ent->d_name[0] == '.') continue;
            NSString* name = [NSString stringWithUTF8String:ent->d_name];
            if (!name) continue;
            NSString* full = [std stringByAppendingPathComponent:name];
            struct stat est;
            if (lstat(full.UTF8String, &est) != 0) continue;
            BOOL isDir = S_ISDIR(est.st_mode);
            if (S_ISLNK(est.st_mode)) {
                struct stat tst;
                if (stat(full.UTF8String, &tst) == 0 && S_ISDIR(tst.st_mode)) isDir = YES;
            }
            BOOL isApp = isDir && [name.lowercaseString hasSuffix:@".app"];
            FileEntry* e = [[FileEntry alloc] init];
            e.name = name;
            e.fullPath = full;
            e.isDir = isDir;
            e.isApp = isApp;
            e.sizeBytes = (unsigned long long)(est.st_size > 0 ? est.st_size : 0);
            if (isApp) {
                e.kind = @"Application";
                e.sizeText = @"--";
            } else if (isDir) {
                e.kind = @"Folder";
                e.sizeText = @"--";
            } else {
                NSString* ext = name.pathExtension.uppercaseString;
                e.kind = (ext.length > 0) ? [NSString stringWithFormat:@"%@ File", ext] : @"Document";
                e.sizeText = files_format_size(e.sizeBytes);
            }
            e.modText = [self formatModTime:est.st_mtime];
            [_allEntries addObject:e];
        }
        closedir(dir);
    }

    [_allEntries sortUsingComparator:^NSComparisonResult(FileEntry* a, FileEntry* b) {
        if (a.isDir != b.isDir) return a.isDir ? NSOrderedAscending : NSOrderedDescending;
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];

    [self applyFilter];
    [self updatePreviewForEntry:nil];
}

- (void)updatePreviewForEntry:(FileEntry*)entry {
    if (!entry) {
        _previewImage.image = _folderIcon;
        _previewName.stringValue = _titleLabel.stringValue ?: @"";
        _previewKind.stringValue = @"Folder";
        _previewSize.stringValue = [NSString stringWithFormat:@"%lu items", (unsigned long)_filteredEntries.count];
        _previewPath.stringValue = _currentPath ?: @"";
        _previewTextScroll.hidden = YES;
        _previewOpenBtn.enabled = NO;
        _previewOpenBtn.title = @"Open";
        return;
    }

    NSString* ext = entry.name.pathExtension.lowercaseString;
    BOOL isImg = ([ext isEqualToString:@"png"] || [ext isEqualToString:@"jpg"] ||
                  [ext isEqualToString:@"jpeg"] || [ext isEqualToString:@"icns"]);
    NSImage* img = nil;
    if (isImg) {
        img = [[NSImage alloc] initWithContentsOfFile:entry.fullPath];
    }
    _previewImage.image = img ?: [self iconForEntry:entry];
    _previewName.stringValue = entry.name;
    _previewKind.stringValue = entry.kind;
    _previewSize.stringValue = entry.sizeText;
    _previewPath.stringValue = entry.fullPath;
    _previewOpenBtn.enabled = YES;
    _previewOpenBtn.title = entry.isApp ? @"Launch App" : @"Open";

    BOOL isText = !entry.isDir && (
        [ext isEqualToString:@"txt"] || [ext isEqualToString:@"sh"] || [ext isEqualToString:@"plist"] ||
        [ext isEqualToString:@"md"] || [ext isEqualToString:@"log"] || [ext isEqualToString:@"c"] ||
        [ext isEqualToString:@"m"] || [ext isEqualToString:@"h"] || [ext isEqualToString:@"json"] ||
        [ext isEqualToString:@"toml"] || [ext isEqualToString:@"xml"] || [ext isEqualToString:@"conf"]);
    if (isText) {
        FILE* f = fopen(entry.fullPath.UTF8String, "r");
        if (f) {
            char buf[4097];
            size_t nr = fread(buf, 1, 4096, f);
            fclose(f);
            buf[nr] = '\0';
            NSString* txt = [[NSString alloc] initWithBytes:buf length:nr encoding:NSUTF8StringEncoding];
            if (!txt) txt = [[NSString alloc] initWithBytes:buf length:nr encoding:NSISOLatin1StringEncoding];
            _previewTextView.string = txt ?: @"";
            _previewTextScroll.hidden = NO;
            return;
        }
    }
    _previewTextScroll.hidden = YES;
}

- (void)activateEntry:(FileEntry*)entry {
    if (!entry) return;
    if (entry.isApp) {
        NSString* appBase = [entry.name stringByDeletingPathExtension];
        if (files_is_app_running(appBase)) {
            files_spawn_bg("/usr/local/bin/ghostmac-switch", appBase.UTF8String);
        } else {
            files_spawn_bg("/usr/local/bin/ghostmac-open", entry.fullPath.UTF8String);
        }
        return;
    }
    if (entry.isDir) {
        [self navigateToPath:entry.fullPath recordHistory:YES];
        return;
    }
    [self updatePreviewForEntry:entry];
}

- (void)goBack:(id)sender {
    (void)sender;
    if (_backStack.count == 0) return;
    NSString* prev = _backStack.lastObject;
    [_backStack removeLastObject];
    if (_currentPath) [_fwdStack addObject:_currentPath];
    [self navigateToPath:prev recordHistory:NO];
}

- (void)goForward:(id)sender {
    (void)sender;
    if (_fwdStack.count == 0) return;
    NSString* next = _fwdStack.lastObject;
    [_fwdStack removeLastObject];
    if (_currentPath) [_backStack addObject:_currentPath];
    [self navigateToPath:next recordHistory:NO];
}

- (void)goUp:(id)sender {
    (void)sender;
    if (!_currentPath || [_currentPath isEqualToString:@"/"]) return;
    [self navigateToPath:[_currentPath stringByDeletingLastPathComponent] recordHistory:YES];
}

- (void)sidebarButtonClicked:(NSButton*)sender {
    long idx = sender.tag;
    if (idx < 0 || idx >= kFavoriteCount) return;
    [self navigateToPath:[NSString stringWithUTF8String:kFavorites[idx].path] recordHistory:YES];
}

- (void)goFavoriteFromMenu:(NSMenuItem*)sender {
    long idx = sender.tag;
    if (idx < 0 || idx >= kFavoriteCount) return;
    [self navigateToPath:[NSString stringWithUTF8String:kFavorites[idx].path] recordHistory:YES];
}

- (void)openSelectedItem:(id)sender {
    (void)sender;
    NSInteger row = _tableView.selectedRow;
    if (row >= 0 && row < (NSInteger)_filteredEntries.count) {
        [self activateEntry:_filteredEntries[row]];
    }
}

- (void)tableDoubleClicked:(id)sender {
    (void)sender;
    NSInteger row = _tableView.clickedRow;
    if (row < 0) row = _tableView.selectedRow;
    if (row >= 0 && row < (NSInteger)_filteredEntries.count) {
        [self activateEntry:_filteredEntries[row]];
    }
}

- (void)controlTextDidChange:(NSNotification*)obj {
    if (obj.object == _searchField) {
        [self applyFilter];
    }
}

- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView {
    (void)tableView;
    return (NSInteger)_filteredEntries.count;
}

- (NSView*)tableView:(NSTableView*)tableView viewForTableColumn:(NSTableColumn*)tableColumn row:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)_filteredEntries.count) return nil;
    FileEntry* entry = _filteredEntries[row];
    NSString* cid = tableColumn.identifier;

    if ([cid isEqualToString:@"name"]) {
        NSTableCellView* cell = [tableView makeViewWithIdentifier:@"nameCell" owner:self];
        if (!cell) {
            cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
            cell.identifier = @"nameCell";
            NSImageView* iv = [[NSImageView alloc] initWithFrame:NSMakeRect(4, 2, 20, 20)];
            iv.imageScaling = NSImageScaleProportionallyUpOrDown;
            [cell addSubview:iv];
            cell.imageView = iv;
            NSTextField* tf = [NSTextField labelWithString:@""];
            tf.frame = NSMakeRect(28, 3, 228, 18);
            tf.font = [NSFont systemFontOfSize:13.0 weight:NSFontWeightRegular];
            tf.lineBreakMode = NSLineBreakByTruncatingMiddle;
            tf.autoresizingMask = NSViewWidthSizable;
            [cell addSubview:tf];
            cell.textField = tf;
        }
        cell.imageView.image = [self iconForEntry:entry];
        cell.textField.stringValue = entry.name;
        return cell;
    }

    NSTableCellView* cell = [tableView makeViewWithIdentifier:@"textCell" owner:self];
    if (!cell) {
        cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 120, 24)];
        cell.identifier = @"textCell";
        NSTextField* tf = [NSTextField labelWithString:@""];
        tf.frame = NSMakeRect(4, 3, 112, 18);
        tf.font = [NSFont systemFontOfSize:12.0 weight:NSFontWeightRegular];
        tf.textColor = [NSColor colorWithCalibratedWhite:0.35 alpha:1.0];
        tf.lineBreakMode = NSLineBreakByTruncatingTail;
        tf.autoresizingMask = NSViewWidthSizable;
        [cell addSubview:tf];
        cell.textField = tf;
    }
    if ([cid isEqualToString:@"kind"]) cell.textField.stringValue = entry.kind;
    else if ([cid isEqualToString:@"size"]) cell.textField.stringValue = entry.sizeText;
    else if ([cid isEqualToString:@"date"]) cell.textField.stringValue = entry.modText;
    return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification*)notification {
    (void)notification;
    NSInteger row = _tableView.selectedRow;
    if (row >= 0 && row < (NSInteger)_filteredEntries.count) {
        [self updatePreviewForEntry:_filteredEntries[row]];
    } else {
        [self updatePreviewForEntry:nil];
    }
}

- (void)applicationDidFinishLaunching:(NSNotification*)note {
    (void)note;
    [self buildMenu];
    [self buildUI];
    NSString* start = _initialPath ?: @"/System/Applications";
    struct stat st;
    if (stat(start.UTF8String, &st) != 0 || !S_ISDIR(st.st_mode)) {
        start = @"/System/Applications";
    }
    [self navigateToPath:start recordHistory:NO];
    [_window makeKeyAndOrderFront:nil];
    [_window display];
    [NSApp activateIgnoringOtherApps:YES];
    fprintf(stderr, "[files] ready path=%s items=%lu\n",
            _currentPath.UTF8String, (unsigned long)_allEntries.count);
    fflush(stderr);
}

@end

int main(int argc, const char* argv[]) {
    @autoreleasepool {
        NSApplication* app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        FilesAppController* ctrl = [[FilesAppController alloc] init];
        if (argc > 1 && argv[1] && argv[1][0] != '\0') {
            ctrl.initialPath = [NSString stringWithUTF8String:argv[1]];
        }
        app.delegate = ctrl;
        [app run];
    }
    return 0;
}
