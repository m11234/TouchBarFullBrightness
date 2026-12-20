// TouchBarFullBrightness.m
// Forces a stable brightness level (default 100% / ~357 nits) on the MacBook Pro OLED Touch Bar
// to prevent low-voltage OLED flickering on sleep/wake, dim rooms, and idle-dimming transitions.
// Strictly targets CBDisplayType == 3 (DFR / Touch Bar) and never modifies the main Retina display.

#import <Cocoa/Cocoa.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <notify.h>
#import <unistd.h>
#import <spawn.h>
#import <sys/wait.h>

extern char **environ;

static NSString * const kBundleID          = @"com.local.touchbarfullbrightness";
static NSString * const kLaunchAgentLabel  = @"com.local.touchbarfullbrightness";
static NSString * const kShowIconNotif     = @"com.local.touchbarfullbrightness.showMenuIcon";

static NSString * const kPrefEnabled       = @"Enabled";
static NSString * const kPrefTargetBright  = @"TargetBrightness";
static NSString * const kPrefBypassIdleDim = @"BypassIdleDim";
static NSString * const kPrefHideMenuIcon  = @"HideMenuIcon";

static BOOL LoadPrivateFrameworks(void) {
    static BOOL loaded = NO;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *cb = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW);
        void *dfr = dlopen("/System/Library/PrivateFrameworks/DFRBrightness.framework/DFRBrightness", RTLD_NOW);
        loaded = (cb != NULL && dfr != NULL &&
                  objc_getClass("BrightnessSystemClient") != Nil &&
                  objc_getClass("DFRBrightnessClient") != Nil);
    });
    return loaded;
}

#pragma mark - LaunchAgent Helpers

static NSString *LaunchAgentPlistPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/LaunchAgents/com.local.touchbarfullbrightness.plist"];
}

static NSString *InstalledExecutablePath(void) {
    NSString *selfPath = [[NSBundle mainBundle] executablePath];
    if (selfPath.length > 0 && [[NSFileManager defaultManager] isExecutableFileAtPath:selfPath]) {
        return selfPath;
    }
    NSString *defaultPath = @"/Applications/TouchBarFullBrightness.app/Contents/MacOS/TouchBarFullBrightness";
    return defaultPath;
}

static int RunLaunchctl(NSArray<NSString *> *args) {
    NSUInteger count = args.count + 2;
    char **argv = calloc(count, sizeof(char *));
    argv[0] = strdup("/bin/launchctl");
    for (NSUInteger i = 0; i < args.count; i++) {
        argv[i + 1] = strdup(args[i].UTF8String);
    }
    argv[args.count + 1] = NULL;

    pid_t pid = 0;
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);

    int status = -1;
    if (posix_spawn(&pid, "/bin/launchctl", &actions, NULL, argv, environ) == 0) {
        waitpid(pid, &status, 0);
    }
    posix_spawn_file_actions_destroy(&actions);

    for (NSUInteger i = 0; i < args.count + 1; i++) {
        free(argv[i]);
    }
    free(argv);
    return status;
}

static BOOL IsLaunchAgentInstalled(void) {
    return [[NSFileManager defaultManager] fileExistsAtPath:LaunchAgentPlistPath()];
}

static BOOL WriteLaunchAgentPlist(NSError **outError) {
    NSString *plistPath = LaunchAgentPlistPath();
    NSString *dirPath = [plistPath stringByDeletingLastPathComponent];
    if (![[NSFileManager defaultManager] createDirectoryAtPath:dirPath
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:outError]) {
        return NO;
    }

    NSDictionary *plist = @{
        @"Label": kLaunchAgentLabel,
        @"ProgramArguments": @[ InstalledExecutablePath() ],
        @"RunAtLoad": @YES,
        @"KeepAlive": @{ @"SuccessfulExit": @NO },
        @"ProcessType": @"Interactive"
    };

    NSData *data = [NSPropertyListSerialization dataWithPropertyList:plist
                                                              format:NSPropertyListXMLFormat_v1_0
                                                             options:0
                                                               error:outError];
    if (!data) return NO;
    return [data writeToFile:plistPath options:NSDataWritingAtomic error:outError];
}

static BOOL RemoveLaunchAgentPlist(NSError **outError) {
    NSString *plistPath = LaunchAgentPlistPath();
    if (![[NSFileManager defaultManager] fileExistsAtPath:plistPath]) {
        return YES;
    }
    return [[NSFileManager defaultManager] removeItemAtPath:plistPath error:outError];
}

#pragma mark - TouchBarController

@interface TouchBarStatus : NSObject
@property (nonatomic, assign) int displayID;
@property (nonatomic, assign) BOOL autoBrightness;
@property (nonatomic, assign) double brightness;
@property (nonatomic, assign) double nits;
@property (nonatomic, assign) double nitsPhysical;
@property (nonatomic, assign) long long dfrDisplayState;
@property (nonatomic, assign) long long dimmingStep;
@end

@implementation TouchBarStatus
@end

@interface TouchBarController : NSObject
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) double targetBrightness;
@property (nonatomic, assign) BOOL bypassIdleDim;
@property (nonatomic, assign) BOOL isScreenAsleep;

- (BOOL)ensureClients;
- (void)resetClients;
- (int)verifiedTouchBarDisplayID;
- (TouchBarStatus *)readStatus;
- (BOOL)enforceNowWithForce:(BOOL)force;
- (BOOL)restoreNativeAutoBrightness;
@end

@implementation TouchBarController {
    id _cbClient;
    id _dfrClient;
}

- (instancetype)init {
    if ((self = [super init])) {
        LoadPrivateFrameworks();
        NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];
        [defs registerDefaults:@{
            kPrefEnabled: @YES,
            kPrefTargetBright: @(1.0),
            kPrefBypassIdleDim: @YES,
            kPrefHideMenuIcon: @NO
        }];
        _enabled = [defs boolForKey:kPrefEnabled];
        double tb = [defs doubleForKey:kPrefTargetBright];
        if (tb < 0.05 || tb > 1.0) tb = 1.0;
        _targetBrightness = tb;
        _bypassIdleDim = [defs boolForKey:kPrefBypassIdleDim];
        _isScreenAsleep = NO;
    }
    return self;
}

- (void)setEnabled:(BOOL)enabled {
    _enabled = enabled;
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kPrefEnabled];
}

- (void)setTargetBrightness:(double)targetBrightness {
    if (targetBrightness < 0.05) targetBrightness = 0.05;
    if (targetBrightness > 1.0) targetBrightness = 1.0;
    _targetBrightness = targetBrightness;
    [[NSUserDefaults standardUserDefaults] setDouble:targetBrightness forKey:kPrefTargetBright];
}

- (void)setBypassIdleDim:(BOOL)bypassIdleDim {
    _bypassIdleDim = bypassIdleDim;
    [[NSUserDefaults standardUserDefaults] setBool:bypassIdleDim forKey:kPrefBypassIdleDim];
}

- (void)resetClients {
    if (_cbClient && [_cbClient respondsToSelector:@selector(cancel)]) {
        ((void (*)(id, SEL))objc_msgSend)(_cbClient, @selector(cancel));
    }
    _cbClient = nil;
    _dfrClient = nil;
}

- (BOOL)ensureClients {
    if (!LoadPrivateFrameworks()) return NO;
    if (!_dfrClient) {
        Class dfrCls = objc_getClass("DFRBrightnessClient");
        if (dfrCls) {
            _dfrClient = [[dfrCls alloc] init];
        }
    }
    if (!_cbClient) {
        Class cbCls = objc_getClass("BrightnessSystemClient");
        if (cbCls) {
            _cbClient = [[cbCls alloc] init];
            id testList = [self cbCopyGlobalKey:@"CBDisplayList"];
            if (!testList && [_cbClient respondsToSelector:@selector(activateWithError:)]) {
                NSError *err = nil;
                ((BOOL (*)(id, SEL, NSError **))objc_msgSend)(_cbClient, @selector(activateWithError:), &err);
            }
        }
    }
    return (_cbClient != nil && _dfrClient != nil);
}

- (id)cbCopyGlobalKey:(NSString *)key {
    if (!_cbClient || ![_cbClient respondsToSelector:@selector(copyPropertyForKey:)]) return nil;
    return ((id (*)(id, SEL, id))objc_msgSend)(_cbClient, @selector(copyPropertyForKey:), key);
}

- (id)cbCopyKey:(NSString *)key display:(unsigned long long)disp {
    if (!_cbClient || ![_cbClient respondsToSelector:@selector(copyPropertyForKey:andDisplay:)]) return nil;
    return ((id (*)(id, SEL, id, unsigned long long))objc_msgSend)(
        _cbClient, @selector(copyPropertyForKey:andDisplay:), key, disp);
}

- (BOOL)cbSetValue:(id)val key:(NSString *)key display:(unsigned long long)disp {
    if (!_cbClient || ![_cbClient respondsToSelector:@selector(setProperty:withKey:andDisplay:)]) return NO;
    return ((BOOL (*)(id, SEL, id, id, unsigned long long))objc_msgSend)(
        _cbClient, @selector(setProperty:withKey:andDisplay:), val, key, disp);
}

- (int)findTouchBarDisplayIDOnce {
    if (![self ensureClients]) return -1;

    int candidate = -1;
    if ([_dfrClient respondsToSelector:@selector(getDFRDisplayID)]) {
        candidate = ((int (*)(id, SEL))objc_msgSend)(_dfrClient, @selector(getDFRDisplayID));
    }

    if (candidate > 1) {
        id t = [self cbCopyKey:@"CBDisplayType" display:(unsigned long long)candidate];
        if ([t isKindOfClass:[NSNumber class]] && [t intValue] == 3) {
            return candidate;
        }
    }

    // Fallback scan of CBDisplayList strictly matching CBDisplayType == 3 (DFR)
    id listObj = [self cbCopyGlobalKey:@"CBDisplayList"];
    NSArray *devIDs = nil;
    if ([listObj isKindOfClass:[NSDictionary class]]) {
        devIDs = listObj[@"CBDisplayDeviceIDs"];
    } else if ([listObj isKindOfClass:[NSArray class]]) {
        devIDs = listObj;
    }
    if ([devIDs isKindOfClass:[NSArray class]]) {
        for (id item in devIDs) {
            if (![item isKindOfClass:[NSNumber class]]) continue;
            int disp = [item intValue];
            if (disp <= 1) continue; // Display 1 is the main screen; never touch it
            id t = [self cbCopyKey:@"CBDisplayType" display:(unsigned long long)disp];
            if ([t isKindOfClass:[NSNumber class]] && [t intValue] == 3) {
                return disp;
            }
        }
    }

    return -1;
}

- (int)verifiedTouchBarDisplayID {
    int disp = [self findTouchBarDisplayIDOnce];
    if (disp > 1) return disp;
    // Reconnect XPC handles once in case corebrightnessd / TouchBarServer restarted
    [self resetClients];
    return [self findTouchBarDisplayIDOnce];
}

- (TouchBarStatus *)readStatus {
    int disp = [self verifiedTouchBarDisplayID];
    if (disp <= 1) return nil;

    TouchBarStatus *st = [[TouchBarStatus alloc] init];
    st.displayID = disp;

    id autoObj = [self cbCopyKey:@"DisplayBrightnessAuto" display:(unsigned long long)disp];
    st.autoBrightness = [autoObj respondsToSelector:@selector(boolValue)] ? [autoObj boolValue] : NO;

    id brightObj = [self cbCopyKey:@"DisplayBrightness" display:(unsigned long long)disp];
    if ([brightObj isKindOfClass:[NSDictionary class]]) {
        st.brightness = [brightObj[@"Brightness"] doubleValue];
        st.nits = [brightObj[@"Nits"] doubleValue];
        st.nitsPhysical = [brightObj[@"NitsPhysical"] doubleValue];
    } else if ([brightObj respondsToSelector:@selector(doubleValue)]) {
        st.brightness = [brightObj doubleValue];
    }

    id dfrStateObj = [self cbCopyKey:@"DFRDisplayState" display:(unsigned long long)disp];
    if ([dfrStateObj respondsToSelector:@selector(longLongValue)]) {
        st.dfrDisplayState = [dfrStateObj longLongValue];
    } else if ([_dfrClient respondsToSelector:@selector(displayState)]) {
        st.dfrDisplayState = ((long long (*)(id, SEL))objc_msgSend)(_dfrClient, @selector(displayState));
    }

    if ([_dfrClient respondsToSelector:@selector(getDimmingStep)]) {
        st.dimmingStep = ((long long (*)(id, SEL))objc_msgSend)(_dfrClient, @selector(getDimmingStep));
    }

    return st;
}

- (BOOL)enforceNowWithForce:(BOOL)force {
    if (!self.enabled || self.isScreenAsleep) return NO;

    TouchBarStatus *st = [self readStatus];
    if (!st || st.displayID <= 1) return NO;

    unsigned long long disp = (unsigned long long)st.displayID;
    BOOL ok = YES;

    // 1. Keep Touch Bar auto-brightness disabled so ambient light sensor never drops it to ~20 nits
    if (force || st.autoBrightness) {
        if (![self cbSetValue:@NO key:@"DisplayBrightnessAuto" display:disp]) {
            ok = NO;
        }
    }

    // 2. Keep Touch Bar brightness locked at target (default 1.0 = 100% / ~357 nits)
    if (force || fabs(st.brightness - self.targetBrightness) > 0.025) {
        NSDictionary *payload = @{ @"Brightness": @(self.targetBrightness) };
        if (![self cbSetValue:payload key:@"DisplayBrightness" display:disp]) {
            ok = [self cbSetValue:@(self.targetBrightness) key:@"DisplayBrightness" display:disp];
        }
    }

    // 3. Cancel low-voltage fade/dimming step (step 2 = ~15% pre-off dim) while Touch Bar is ON (state == 2)
    // When macOS turns the Touch Bar completely OFF after ~75s idle (dfrDisplayState != 2), we leave it OFF
    // so the OLED panel saves power and avoids burn-in.
    if (st.dfrDisplayState == 2) {
        BOOL shouldSnapStep1 = force || (self.bypassIdleDim && st.dimmingStep > 1 && st.dimmingStep < 4);
        if (shouldSnapStep1 && [_dfrClient respondsToSelector:@selector(dimToStep:withPeriod:)]) {
            ((BOOL (*)(id, SEL, long long, float))objc_msgSend)(_dfrClient, @selector(dimToStep:withPeriod:), 1, 0.0f);
        }
    }

    return ok;
}

- (BOOL)restoreNativeAutoBrightness {
    int disp = [self verifiedTouchBarDisplayID];
    if (disp <= 1) return NO;
    return [self cbSetValue:@YES key:@"DisplayBrightnessAuto" display:(unsigned long long)disp];
}

@end

#pragma mark - AppDelegate (Menu Bar & Sleep/Wake Daemon)

@interface AppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
@end

@implementation AppDelegate {
    TouchBarController *_controller;
    NSStatusItem *_statusItem;
    NSMenu *_menu;
    NSMenuItem *_statusLineItem;
    NSMenuItem *_enableItem;
    NSMenuItem *_bypassDimItem;
    NSMenuItem *_loginItem;
    NSMutableArray<NSMenuItem *> *_presetItems;

    NSTimer *_pollTimer;
    NSTimer *_wakeBurstTimer;
    int _wakeBurstRemaining;
    int _dfrNotifyToken;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    _controller = [[TouchBarController alloc] init];
    _dfrNotifyToken = -1;

    [self setupStatusItemIfVisible];
    [self setupNotifications];

    [self triggerWakeBurst];
    [self startPollingTimer];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:kPrefHideMenuIcon];
    [self setupStatusItemIfVisible];
    return YES;
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    if (_dfrNotifyToken != -1) {
        notify_cancel(_dfrNotifyToken);
        _dfrNotifyToken = -1;
    }
    [_pollTimer invalidate];
    [_wakeBurstTimer invalidate];
}

#pragma mark - Notifications & Timers

- (void)setupNotifications {
    NSNotificationCenter *wsnc = [[NSWorkspace sharedWorkspace] notificationCenter];
    [wsnc addObserver:self selector:@selector(handleSystemSleep:) name:NSWorkspaceWillSleepNotification object:nil];
    [wsnc addObserver:self selector:@selector(handleSystemSleep:) name:NSWorkspaceScreensDidSleepNotification object:nil];
    [wsnc addObserver:self selector:@selector(handleSystemWake:)  name:NSWorkspaceDidWakeNotification object:nil];
    [wsnc addObserver:self selector:@selector(handleSystemWake:)  name:NSWorkspaceScreensDidWakeNotification object:nil];
    [wsnc addObserver:self selector:@selector(handleSystemWake:)  name:NSWorkspaceSessionDidBecomeActiveNotification object:nil];

    [[NSDistributedNotificationCenter defaultCenter] addObserver:self
                                                        selector:@selector(handleShowMenuIconNotification:)
                                                            name:kShowIconNotif
                                                          object:nil];

    __weak typeof(self) weakSelf = self;
    notify_register_dispatch("com.apple.DFRBrightness.displayStateUpdate",
                             &_dfrNotifyToken,
                             dispatch_get_main_queue(),
                             ^(int token) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_controller.isScreenAsleep) return;
        [strongSelf->_controller enforceNowWithForce:YES];
    });
}

- (void)handleShowMenuIconNotification:(NSNotification *)note {
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:kPrefHideMenuIcon];
    [self setupStatusItemIfVisible];
}

- (void)handleSystemSleep:(NSNotification *)note {
    _controller.isScreenAsleep = YES;
    [_wakeBurstTimer invalidate];
    _wakeBurstTimer = nil;
    [_pollTimer invalidate];
    _pollTimer = nil;
}

- (void)handleSystemWake:(NSNotification *)note {
    _controller.isScreenAsleep = NO;
    [_controller resetClients];
    [self triggerWakeBurst];
    [self startPollingTimer];
}

- (void)startPollingTimer {
    [_pollTimer invalidate];
    _pollTimer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                  target:self
                                                selector:@selector(onPollTick:)
                                                userInfo:nil
                                                 repeats:YES];
    _pollTimer.tolerance = 0.15;
}

- (void)onPollTick:(NSTimer *)timer {
    if (CGDisplayIsAsleep(CGMainDisplayID())) {
        return;
    }
    _controller.isScreenAsleep = NO;
    [_controller enforceNowWithForce:NO];
}

- (void)triggerWakeBurst {
    _controller.isScreenAsleep = NO;
    [_controller enforceNowWithForce:YES];

    [_wakeBurstTimer invalidate];
    _wakeBurstRemaining = 25; // ~3.0 seconds @ 120ms intervals to override post-wake brightness ramps
    _wakeBurstTimer = [NSTimer scheduledTimerWithTimeInterval:0.12
                                                       target:self
                                                     selector:@selector(onWakeBurstTick:)
                                                     userInfo:nil
                                                      repeats:YES];
}

- (void)onWakeBurstTick:(NSTimer *)timer {
    if (_controller.isScreenAsleep || _wakeBurstRemaining <= 0) {
        [timer invalidate];
        if (_wakeBurstTimer == timer) _wakeBurstTimer = nil;
        return;
    }
    _wakeBurstRemaining--;
    [_controller enforceNowWithForce:YES];
}

#pragma mark - Menu Bar UI

- (void)setupStatusItemIfVisible {
    BOOL hide = [[NSUserDefaults standardUserDefaults] boolForKey:kPrefHideMenuIcon];
    if (hide) {
        if (_statusItem) {
            [[NSStatusBar systemStatusBar] removeStatusItem:_statusItem];
            _statusItem = nil;
        }
        return;
    }
    if (_statusItem) {
        [self updateStatusIcon];
        return;
    }

    _statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    [self updateStatusIcon];

    _menu = [[NSMenu alloc] initWithTitle:@"Touch Bar Brightness"];
    _menu.delegate = self;

    _statusLineItem = [[NSMenuItem alloc] initWithTitle:@"Touch Bar: Checking…" action:nil keyEquivalent:@""];
    _statusLineItem.enabled = NO;
    [_menu addItem:_statusLineItem];

    [_menu addItem:[NSMenuItem separatorItem]];

    _enableItem = [[NSMenuItem alloc] initWithTitle:@"Force Touch Bar Brightness"
                                             action:@selector(toggleEnabled:)
                                      keyEquivalent:@""];
    _enableItem.target = self;
    [_menu addItem:_enableItem];

    [_menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *levelHeader = [[NSMenuItem alloc] initWithTitle:@"Brightness Level" action:nil keyEquivalent:@""];
    levelHeader.enabled = NO;
    [_menu addItem:levelHeader];

    _presetItems = [NSMutableArray array];
    NSArray<NSDictionary *> *presets = @[
        @{ @"title": @"100% — Full Brightness (Recommended)", @"val": @(1.00) },
        @{ @"title": @"85% — High",                           @"val": @(0.85) },
        @{ @"title": @"70% — Medium-High",                    @"val": @(0.70) },
        @{ @"title": @"60% — Low-Wear Anti-Flicker Floor",    @"val": @(0.60) }
    ];
    for (NSDictionary *p in presets) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:p[@"title"]
                                                      action:@selector(selectPreset:)
                                               keyEquivalent:@""];
        item.target = self;
        item.representedObject = p[@"val"];
        [_menu addItem:item];
        [_presetItems addObject:item];
    }

    [_menu addItem:[NSMenuItem separatorItem]];

    _bypassDimItem = [[NSMenuItem alloc] initWithTitle:@"Skip 15% Pre-Idle Dimming Stage"
                                                action:@selector(toggleBypassIdleDim:)
                                         keyEquivalent:@""];
    _bypassDimItem.target = self;
    [_menu addItem:_bypassDimItem];

    _loginItem = [[NSMenuItem alloc] initWithTitle:@"Start Automatically at Login"
                                            action:@selector(toggleLoginItem:)
                                     keyEquivalent:@""];
    _loginItem.target = self;
    [_menu addItem:_loginItem];

    NSMenuItem *hideIconItem = [[NSMenuItem alloc] initWithTitle:@"Hide Menu Bar Icon (Re-open App to Show)"
                                                          action:@selector(hideMenuIcon:)
                                                   keyEquivalent:@""];
    hideIconItem.target = self;
    [_menu addItem:hideIconItem];

    [_menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *restoreQuitItem = [[NSMenuItem alloc] initWithTitle:@"Restore Auto-Brightness & Quit"
                                                             action:@selector(restoreAndQuit:)
                                                      keyEquivalent:@"q"];
    restoreQuitItem.target = self;
    [_menu addItem:restoreQuitItem];

    _statusItem.menu = _menu;
}

- (void)updateStatusIcon {
    if (!_statusItem) return;
    NSString *sym = _controller.enabled ? @"sun.max.fill" : @"sun.min";
    NSImage *img = nil;
    if ([NSImage respondsToSelector:@selector(imageWithSystemSymbolName:accessibilityDescription:)]) {
        img = [NSImage imageWithSystemSymbolName:sym accessibilityDescription:@"Touch Bar Brightness"];
    }
    if (img) {
        [img setTemplate:YES];
        _statusItem.button.image = img;
        _statusItem.button.title = @"";
    } else {
        _statusItem.button.title = _controller.enabled ? @"TB☀︎" : @"TB○";
    }
}

- (void)menuWillOpen:(NSMenu *)menu {
    TouchBarStatus *st = [_controller readStatus];
    if (st) {
        int pct = (int)round(st.brightness * 100.0);
        if (pct > 98) pct = 100;
        NSString *powerStr = (st.dfrDisplayState == 2) ? @"Active" : @"Idle-Off";
        NSString *modeStr = _controller.enabled ? @"Locked" : (st.autoBrightness ? @"Auto" : @"Manual");
        _statusLineItem.title = [NSString stringWithFormat:@"Touch Bar: %d%% (%.0f nits) • %@ • %@",
                                 pct, st.nits, modeStr, powerStr];
    } else {
        _statusLineItem.title = @"Touch Bar: Display Not Detected";
    }

    _enableItem.state = _controller.enabled ? NSControlStateValueOn : NSControlStateValueOff;
    _bypassDimItem.state = _controller.bypassIdleDim ? NSControlStateValueOn : NSControlStateValueOff;
    _loginItem.state = IsLaunchAgentInstalled() ? NSControlStateValueOn : NSControlStateValueOff;

    for (NSMenuItem *item in _presetItems) {
        double val = [item.representedObject doubleValue];
        BOOL match = (fabs(_controller.targetBrightness - val) < 0.03);
        item.state = match ? NSControlStateValueOn : NSControlStateValueOff;
    }
}

- (void)toggleEnabled:(id)sender {
    _controller.enabled = !_controller.enabled;
    if (_controller.enabled) {
        [_controller enforceNowWithForce:YES];
    } else {
        [_controller restoreNativeAutoBrightness];
    }
    [self updateStatusIcon];
}

- (void)selectPreset:(NSMenuItem *)sender {
    double val = [sender.representedObject doubleValue];
    _controller.targetBrightness = val;
    _controller.enabled = YES;
    [_controller enforceNowWithForce:YES];
    [self updateStatusIcon];
}

- (void)toggleBypassIdleDim:(id)sender {
    _controller.bypassIdleDim = !_controller.bypassIdleDim;
    if (_controller.enabled) {
        [_controller enforceNowWithForce:YES];
    }
}

- (void)toggleLoginItem:(id)sender {
    NSError *err = nil;
    if (IsLaunchAgentInstalled()) {
        RemoveLaunchAgentPlist(&err);
    } else {
        WriteLaunchAgentPlist(&err);
    }
}

- (void)hideMenuIcon:(id)sender {
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kPrefHideMenuIcon];
    [self setupStatusItemIfVisible];
}

- (void)restoreAndQuit:(id)sender {
    [_controller restoreNativeAutoBrightness];
    [NSApp terminate:nil];
}

@end

#pragma mark - CLI Entry Point

static void PrintUsage(void) {
    printf("TouchBarFullBrightness — Prevent OLED Touch Bar low-brightness flicker\n\n");
    printf("Usage:\n");
    printf("  TouchBarFullBrightness                  Run background/menu-bar daemon\n");
    printf("  TouchBarFullBrightness --status         Show current Touch Bar brightness & state\n");
    printf("  TouchBarFullBrightness --set <5-100>    Lock Touch Bar brightness to %% (default 100)\n");
    printf("  TouchBarFullBrightness --restore        Re-enable macOS Touch Bar auto-brightness\n");
    printf("  TouchBarFullBrightness --install-login  Install & start LaunchAgent at login\n");
    printf("  TouchBarFullBrightness --uninstall-login Stop & remove LaunchAgent and restore auto-brightness\n");
}

int main(int argc, const char * argv[]) {
    @autoreleasepool {
        if (argc > 1) {
            NSString *cmd = [NSString stringWithUTF8String:argv[1]];

            if ([cmd isEqualToString:@"--help"] || [cmd isEqualToString:@"-h"]) {
                PrintUsage();
                return 0;
            }

            TouchBarController *ctrl = [[TouchBarController alloc] init];

            if ([cmd isEqualToString:@"--status"]) {
                TouchBarStatus *st = [ctrl readStatus];
                if (!st) {
                    fprintf(stderr, "Error: Touch Bar display not detected (ensure not running sandboxed).\n");
                    return 1;
                }
                printf("Display ID         : %d (DFR / Touch Bar)\n", st.displayID);
                printf("Auto-Brightness    : %s\n", st.autoBrightness ? "ON (macOS default)" : "OFF (Locked)");
                printf("Target Brightness  : %.1f%% (%.1f nits)\n", st.brightness * 100.0, st.nits);
                printf("Physical Nits Now  : %.1f nits (%s)\n",
                       st.nitsPhysical, (st.dfrDisplayState == 2) ? "Active" : "Idle-Off");
                printf("DFR Display State  : %lld\n", st.dfrDisplayState);
                printf("Dimming Step       : %lld\n", st.dimmingStep);
                printf("Start at Login     : %s\n", IsLaunchAgentInstalled() ? "Installed" : "Not installed");
                return 0;
            }

            if ([cmd isEqualToString:@"--set"]) {
                double pct = 100.0;
                if (argc > 2) {
                    pct = atof(argv[2]);
                }
                if (pct < 5.0) pct = 5.0;
                if (pct > 100.0) pct = 100.0;
                ctrl.enabled = YES;
                ctrl.targetBrightness = pct / 100.0;
                if (![ctrl enforceNowWithForce:YES]) {
                    fprintf(stderr, "Error: Failed to set Touch Bar brightness.\n");
                    return 1;
                }
                usleep(120000);
                TouchBarStatus *st = [ctrl readStatus];
                printf("Touch Bar locked to %.0f%% (%.1f nits), Auto-Brightness: %s\n",
                       pct, st ? st.nits : 0.0, (st && !st.autoBrightness) ? "OFF" : "ON");
                return 0;
            }

            if ([cmd isEqualToString:@"--restore"]) {
                if (![ctrl restoreNativeAutoBrightness]) {
                    fprintf(stderr, "Error: Failed to restore Touch Bar auto-brightness.\n");
                    return 1;
                }
                printf("Restored native macOS Touch Bar auto-brightness.\n");
                return 0;
            }

            if ([cmd isEqualToString:@"--install-login"]) {
                NSError *err = nil;
                if (!WriteLaunchAgentPlist(&err)) {
                    fprintf(stderr, "Error writing LaunchAgent plist: %s\n",
                            err.localizedDescription.UTF8String);
                    return 1;
                }
                NSString *guiDomain = [NSString stringWithFormat:@"gui/%d", getuid()];
                NSString *serviceTarget = [NSString stringWithFormat:@"%@/%@", guiDomain, kLaunchAgentLabel];
                RunLaunchctl(@[@"bootout", serviceTarget]);
                RunLaunchctl(@[@"bootstrap", guiDomain, LaunchAgentPlistPath()]);
                RunLaunchctl(@[@"kickstart", @"-k", serviceTarget]);
                printf("Installed and started LaunchAgent: %s\n", LaunchAgentPlistPath().UTF8String);
                return 0;
            }

            if ([cmd isEqualToString:@"--uninstall-login"]) {
                NSString *guiDomain = [NSString stringWithFormat:@"gui/%d", getuid()];
                NSString *serviceTarget = [NSString stringWithFormat:@"%@/%@", guiDomain, kLaunchAgentLabel];
                RunLaunchctl(@[@"bootout", serviceTarget]);
                NSError *err = nil;
                RemoveLaunchAgentPlist(&err);
                [ctrl restoreNativeAutoBrightness];
                printf("Removed LaunchAgent and restored macOS Touch Bar auto-brightness.\n");
                return 0;
            }

            fprintf(stderr, "Unknown option: %s\n\n", argv[1]);
            PrintUsage();
            return 1;
        }

        NSArray<NSRunningApplication *> *running =
            [NSRunningApplication runningApplicationsWithBundleIdentifier:kBundleID];
        pid_t myPid = getpid();
        for (NSRunningApplication *app in running) {
            if (app.processIdentifier != myPid) {
                [[NSDistributedNotificationCenter defaultCenter] postNotificationName:kShowIconNotif
                                                                               object:nil
                                                                             userInfo:nil
                                                                   deliverImmediately:YES];
                return 0;
            }
        }

        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        AppDelegate *delegate = [[AppDelegate alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
