#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <execinfo.h>
#import <fcntl.h>
#import <limits.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#import <signal.h>
#import <string.h>
#import <unistd.h>

@interface NSUserDefaults (LCCCLiveContainerPrivate)
+ (NSString *)lcAppGroupPath;
+ (bool)isSharedApp;
@end

static NSString *const kPrefsDomain = @"com.enderdev.lccrashcatcher";
static NSString *const kPrefsPlistPath = @"/var/mobile/Library/Preferences/com.enderdev.lccrashcatcher.plist";
static NSString *const kSavedLogsDir = @"/var/mobile/Library/Logs/LCCrashCatcher";

// Preferences state
static BOOL g_enabled = YES;
static BOOL g_catchNSException = YES;
static BOOL g_catchSignals = YES;
static BOOL g_showAlertOnNextLaunch = YES;
static NSInteger g_maxSavedLogs = 20;

// Pre-computed C buffers for async-signal-safe crash writing
static char g_pendingCrashPath[PATH_MAX] = {0};
static char g_appInfoHeader[1024] = {0};
static volatile sig_atomic_t g_handlingSignal = 0;
static BOOL g_checkedPendingOnLaunch = NO;

// Chained handlers
static NSUncaughtExceptionHandler *g_previousExceptionHandler = NULL;
static struct sigaction g_prevSigAbrt;
static struct sigaction g_prevSigSegv;
static struct sigaction g_prevSigBus;
static struct sigaction g_prevSigIll;
static struct sigaction g_prevSigFpe;
static struct sigaction g_prevSigTrap;

static const int kHandledSignals[] = {
    SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP
};

#pragma mark - Shared Logs Path (LiveContainer + Jailbreak)

static NSString *lccc_resolved_logs_dir(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    const char *lcHomeC = getenv("LC_HOME_PATH");
    NSString *privateTweaks = lcHomeC
        ? [[NSString stringWithUTF8String:lcHomeC] stringByAppendingPathComponent:@"Documents/Tweaks"]
        : nil;

    NSString *sharedTweaks = nil;
    if ([NSUserDefaults respondsToSelector:@selector(lcAppGroupPath)]) {
        NSString *groupPath = [NSUserDefaults lcAppGroupPath];
        if (groupPath.length > 0) {
            sharedTweaks = [groupPath stringByAppendingPathComponent:@"LiveContainer/Tweaks"];
        }
    }

    NSString *tweaksRoot = nil;
    if ([NSUserDefaults respondsToSelector:@selector(isSharedApp)] && [NSUserDefaults isSharedApp] && sharedTweaks) {
        tweaksRoot = sharedTweaks;
    } else if (sharedTweaks && [fm fileExistsAtPath:[sharedTweaks stringByAppendingPathComponent:@"SharedContainer"]]) {
        tweaksRoot = sharedTweaks;
    } else {
        tweaksRoot = privateTweaks ?: sharedTweaks;
    }

    if (tweaksRoot.length > 0) {
        return [tweaksRoot stringByAppendingPathComponent:@"SharedContainer/Library/Logs/LCCrashCatcher"];
    }
    return kSavedLogsDir;
}

#pragma mark - Async-Signal-Safe Helpers

static void lccc_write_str(int fd, const char *str) {
    if (!str) return;
    size_t len = 0;
    while (str[len] != '\0') len++;
    if (len > 0) {
        (void)write(fd, str, len);
    }
}

static void lccc_write_hex(int fd, uintptr_t value) {
    char buf[2 + sizeof(uintptr_t) * 2 + 1];
    buf[0] = '0';
    buf[1] = 'x';
    const char *hex = "0123456789abcdef";
    int digits = (int)(sizeof(uintptr_t) * 2);
    for (int i = 0; i < digits; i++) {
        int shift = (digits - 1 - i) * 4;
        buf[2 + i] = hex[(value >> shift) & 0xF];
    }
    buf[2 + digits] = '\0';
    lccc_write_str(fd, buf);
}

static void lccc_write_int(int fd, long value) {
    char buf[32];
    int idx = 0;
    if (value < 0) {
        lccc_write_str(fd, "-");
        value = -value;
    }
    if (value == 0) {
        lccc_write_str(fd, "0");
        return;
    }
    while (value > 0 && idx < (int)sizeof(buf)) {
        buf[idx++] = '0' + (char)(value % 10);
        value /= 10;
    }
    while (idx > 0) {
        (void)write(fd, &buf[--idx], 1);
    }
}

static const char *lccc_signal_name(int sig) {
    switch (sig) {
        case SIGABRT: return "SIGABRT (Abort)";
        case SIGSEGV: return "SIGSEGV (Segmentation Fault)";
        case SIGBUS:  return "SIGBUS (Bus Error)";
        case SIGILL:  return "SIGILL (Illegal Instruction)";
        case SIGFPE:  return "SIGFPE (Floating Point Exception)";
        case SIGTRAP: return "SIGTRAP (Trace/Breakpoint Trap)";
        default:      return "UNKNOWN SIGNAL";
    }
}

static struct sigaction *lccc_prev_action_for_signal(int sig) {
    switch (sig) {
        case SIGABRT: return &g_prevSigAbrt;
        case SIGSEGV: return &g_prevSigSegv;
        case SIGBUS:  return &g_prevSigBus;
        case SIGILL:  return &g_prevSigIll;
        case SIGFPE:  return &g_prevSigFpe;
        case SIGTRAP: return &g_prevSigTrap;
        default:      return NULL;
    }
}

#pragma mark - Signal & Exception Handlers

static void lccc_signal_handler(int sig, siginfo_t *info, void *uap) {
    if (g_handlingSignal) {
        _exit(128 + sig);
    }
    g_handlingSignal = 1;

    if (g_enabled && g_catchSignals && g_pendingCrashPath[0] != '\0') {
        int fd = open(g_pendingCrashPath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (fd >= 0) {
            lccc_write_str(fd, "=== LCCrashCatcher Crash Report ===\n");
            lccc_write_str(fd, "Type: Fatal POSIX Signal\n");
            lccc_write_str(fd, "Signal: ");
            lccc_write_str(fd, lccc_signal_name(sig));
            lccc_write_str(fd, " (");
            lccc_write_int(fd, sig);
            lccc_write_str(fd, ")\n");

            if (info) {
                lccc_write_str(fd, "Signal Code: ");
                lccc_write_int(fd, info->si_code);
                lccc_write_str(fd, "\nFault Address: ");
                lccc_write_hex(fd, (uintptr_t)info->si_addr);
                lccc_write_str(fd, "\n");
            }

            if (g_appInfoHeader[0] != '\0') {
                lccc_write_str(fd, g_appInfoHeader);
            }

            lccc_write_str(fd, "\n--- Backtrace ---\n");
            void *frames[64];
            int frameCount = backtrace(frames, 64);
            backtrace_symbols_fd(frames, frameCount, fd);
            close(fd);
        }
    }

    struct sigaction *prev = lccc_prev_action_for_signal(sig);
    if (prev && (prev->sa_flags & SA_SIGINFO) && prev->sa_sigaction) {
        sigaction(sig, prev, NULL);
        prev->sa_sigaction(sig, info, uap);
    } else if (prev && prev->sa_handler != SIG_DFL && prev->sa_handler != SIG_IGN && prev->sa_handler != NULL) {
        sigaction(sig, prev, NULL);
        prev->sa_handler(sig);
    } else {
        struct sigaction dfl;
        memset(&dfl, 0, sizeof(dfl));
        dfl.sa_handler = SIG_DFL;
        sigemptyset(&dfl.sa_mask);
        sigaction(sig, &dfl, NULL);
        raise(sig);
    }
}

static void lccc_exception_handler(NSException *exception) {
    if (g_enabled && g_catchNSException) {
        NSMutableString *report = [NSMutableString string];
        [report appendString:@"=== LCCrashCatcher Crash Report ===\n"];
        [report appendString:@"Type: Uncaught NSException\n"];
        [report appendFormat:@"Exception Name: %@\n", exception.name ?: @"(null)"];
        [report appendFormat:@"Reason: %@\n", exception.reason ?: @"(null)"];

        if (g_appInfoHeader[0] != '\0') {
            [report appendFormat:@"%s", g_appInfoHeader];
        }

        if (exception.userInfo.count > 0) {
            [report appendFormat:@"\nUserInfo: %@\n", exception.userInfo];
        }

        [report appendString:@"\n--- Objective-C Call Stack ---\n"];
        for (NSString *symbol in exception.callStackSymbols) {
            [report appendFormat:@"%@\n", symbol];
        }

        if (g_pendingCrashPath[0] != '\0') {
            NSString *pendingPath = [NSString stringWithUTF8String:g_pendingCrashPath];
            [report writeToFile:pendingPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
    }

    if (g_previousExceptionHandler && g_previousExceptionHandler != lccc_exception_handler) {
        g_previousExceptionHandler(exception);
    }
}

static void lccc_install_handlers(void) {
    if (NSGetUncaughtExceptionHandler() != lccc_exception_handler) {
        g_previousExceptionHandler = NSGetUncaughtExceptionHandler();
        NSSetUncaughtExceptionHandler(lccc_exception_handler);
    }

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = lccc_signal_handler;
    sa.sa_flags = SA_SIGINFO | SA_RESETHAND;
    sigemptyset(&sa.sa_mask);

    for (size_t i = 0; i < sizeof(kHandledSignals) / sizeof(kHandledSignals[0]); i++) {
        int sig = kHandledSignals[i];
        struct sigaction current;
        if (sigaction(sig, NULL, &current) == 0) {
            if ((current.sa_flags & SA_SIGINFO) && current.sa_sigaction == lccc_signal_handler) {
                continue;
            }
            struct sigaction *prev = lccc_prev_action_for_signal(sig);
            if (prev) {
                *prev = current;
            }
            sigaction(sig, &sa, NULL);
        }
    }
}

#pragma mark - Preferences & Metadata

static id lccc_read_pref(NSUserDefaults *defaults, NSDictionary *fallbackDict, NSString *key, id defaultValue) {
    id val = [defaults objectForKey:key];
    if (!val && fallbackDict) {
        val = fallbackDict[key];
    }
    return val ?: defaultValue;
}

static void lccc_reload_preferences(void) {
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsDomain];
    NSDictionary *fallback = [NSDictionary dictionaryWithContentsOfFile:kPrefsPlistPath];

    g_enabled = [lccc_read_pref(defaults, fallback, @"enabled", @YES) boolValue];
    g_catchNSException = [lccc_read_pref(defaults, fallback, @"catchNSException", @YES) boolValue];
    g_catchSignals = [lccc_read_pref(defaults, fallback, @"catchSignals", @YES) boolValue];
    g_showAlertOnNextLaunch = [lccc_read_pref(defaults, fallback, @"showAlertOnNextLaunch", @YES) boolValue];
    g_maxSavedLogs = MAX(1, [lccc_read_pref(defaults, fallback, @"maxSavedLogs", @20) integerValue]);
}

static void lccc_prepare_metadata(void) {
    NSBundle *mainBundle = [NSBundle mainBundle];
    NSString *appName = mainBundle.infoDictionary[@"CFBundleDisplayName"]
        ?: mainBundle.infoDictionary[@"CFBundleName"]
        ?: @"Unknown";
    NSString *bundleID = mainBundle.bundleIdentifier ?: @"unknown.bundle";
    NSString *version = mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"?";
    NSString *build = mainBundle.infoDictionary[@"CFBundleVersion"] ?: @"?";
    NSString *osVersion = [NSProcessInfo processInfo].operatingSystemVersionString ?: @"?";

    NSString *safeBundleID = [[bundleID componentsSeparatedByCharactersInSet:
        [[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"] invertedSet]]
        componentsJoinedByString:@"_"];
    if (safeBundleID.length == 0) safeBundleID = @"app";

    // Write directly into SharedContainer/Library/Logs/LCCrashCatcher/ so crash logs are
    // immediately visible in LCToolsAddOn even if the crashed app can never relaunch.
    NSString *logsDir = lccc_resolved_logs_dir();
    [[NSFileManager defaultManager] createDirectoryAtPath:logsDir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *pendingFile = [logsDir stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%@_pending.log", safeBundleID]];
    const char *pendingUTF8 = pendingFile.fileSystemRepresentation;
    if (pendingUTF8) {
        strncpy(g_pendingCrashPath, pendingUTF8, sizeof(g_pendingCrashPath) - 1);
    }

    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    const struct mach_header *header = _dyld_get_image_header(0);

    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"yyyy-MM-dd HH:mm:ss Z";
    NSString *launchTime = [fmt stringFromDate:[NSDate date]];

    NSString *meta = [NSString stringWithFormat:
        @"App: %@ (%@)\n"
        @"Version: %@ (%@)\n"
        @"iOS: %@\n"
        @"Launch Time: %@\n"
        @"Main Binary Load Address: 0x%lx (ASLR Slide: 0x%lx)\n",
        appName, bundleID, version, build, osVersion, launchTime,
        (unsigned long)(uintptr_t)header, (unsigned long)slide];

    const char *metaUTF8 = meta.UTF8String;
    if (metaUTF8) {
        strncpy(g_appInfoHeader, metaUTF8, sizeof(g_appInfoHeader) - 1);
    }
}

#pragma mark - Crash Log Archiving & UI

@interface LCCrashViewerController : UIViewController
@property (nonatomic, copy) NSString *logContent;
@property (nonatomic, copy) NSString *savedFilePath;
@end

@implementation LCCrashViewerController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Crash Caught";
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"Dismiss"
        style:UIBarButtonItemStyleDone
        target:self
        action:@selector(dismissTapped)];

    UIBarButtonItem *copyItem = [[UIBarButtonItem alloc]
        initWithTitle:@"Copy"
        style:UIBarButtonItemStylePlain
        target:self
        action:@selector(copyTapped)];

    UIBarButtonItem *shareItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemAction
        target:self
        action:@selector(shareTapped:)];

    self.navigationItem.rightBarButtonItems = @[shareItem, copyItem];

    UITextView *textView = [[UITextView alloc] initWithFrame:CGRectZero];
    textView.translatesAutoresizingMaskIntoConstraints = NO;
    textView.editable = NO;
    textView.font = [UIFont monospacedSystemFontOfSize:12.0 weight:UIFontWeightRegular];
    textView.textColor = [UIColor labelColor];
    textView.backgroundColor = [UIColor secondarySystemBackgroundColor];
    textView.layer.cornerRadius = 10.0;
    textView.textContainerInset = UIEdgeInsetsMake(12, 10, 12, 10);
    textView.text = self.logContent ?: @"No crash log content.";

    [self.view addSubview:textView];

    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [textView.topAnchor constraintEqualToAnchor:guide.topAnchor constant:12.0],
        [textView.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:12.0],
        [textView.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-12.0],
        [textView.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-12.0]
    ]];
}

- (void)dismissTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)copyTapped {
    [UIPasteboard generalPasteboard].string = self.logContent ?: @"";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Copied"
                                                                   message:@"Crash log copied to clipboard."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)shareTapped:(UIBarButtonItem *)sender {
    NSMutableArray *items = [NSMutableArray array];
    if (self.savedFilePath && [[NSFileManager defaultManager] fileExistsAtPath:self.savedFilePath]) {
        [items addObject:[NSURL fileURLWithPath:self.savedFilePath]];
    } else if (self.logContent) {
        [items addObject:self.logContent];
    }

    UIActivityViewController *activityVC = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    activityVC.popoverPresentationController.barButtonItem = sender;
    [self presentViewController:activityVC animated:YES completion:nil];
}

@end

static UIWindow *lccc_find_key_window(void) {
    UIApplication *app = [UIApplication sharedApplication];
    for (UIScene *scene in app.connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive && [scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *windowScene = (UIWindowScene *)scene;
            for (UIWindow *window in windowScene.windows) {
                if (window.isKeyWindow) {
                    return window;
                }
            }
            if (windowScene.windows.firstObject) {
                return windowScene.windows.firstObject;
            }
        }
    }
    return nil;
}

static UIViewController *lccc_top_view_controller(UIViewController *root) {
    while (root.presentedViewController) {
        root = root.presentedViewController;
    }
    return root;
}

static void lccc_prune_old_logs(NSString *logsDir) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:logsDir error:nil];
    if ((NSInteger)files.count <= g_maxSavedLogs) return;

    NSArray<NSString *> *sorted = [files sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSDictionary *attrA = [fm attributesOfItemAtPath:[logsDir stringByAppendingPathComponent:a] error:nil];
        NSDictionary *attrB = [fm attributesOfItemAtPath:[logsDir stringByAppendingPathComponent:b] error:nil];
        NSDate *dateA = attrA[NSFileModificationDate] ?: [NSDate distantPast];
        NSDate *dateB = attrB[NSFileModificationDate] ?: [NSDate distantPast];
        return [dateB compare:dateA];
    }];

    for (NSInteger i = g_maxSavedLogs; i < (NSInteger)sorted.count; i++) {
        [fm removeItemAtPath:[logsDir stringByAppendingPathComponent:sorted[i]] error:nil];
    }
}

static void lccc_process_pending_crash(void) {
    if (g_checkedPendingOnLaunch || g_pendingCrashPath[0] == '\0') return;
    g_checkedPendingOnLaunch = YES;

    NSString *pendingPath = [NSString stringWithUTF8String:g_pendingCrashPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:pendingPath]) return;

    NSString *logText = [NSString stringWithContentsOfFile:pendingPath encoding:NSUTF8StringEncoding error:nil];
    [fm removeItemAtPath:pendingPath error:nil];

    if (logText.length == 0) return;

    NSString *logsDir = lccc_resolved_logs_dir();
    [fm createDirectoryAtPath:logsDir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier ?: @"app";
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"yyyyMMdd_HHmmss";
    NSString *timestamp = [fmt stringFromDate:[NSDate date]];
    NSString *fileName = [NSString stringWithFormat:@"%@_%@.log", bundleID, timestamp];
    NSString *destPath = [logsDir stringByAppendingPathComponent:fileName];

    [logText writeToFile:destPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    lccc_prune_old_logs(logsDir);

    NSString *lowerBundle = bundleID.lowercaseString ?: @"";
    if (!g_showAlertOnNextLaunch || [lowerBundle containsString:@"tweaksettings"]) return;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIWindow *window = lccc_find_key_window();
        UIViewController *topVC = lccc_top_view_controller(window.rootViewController);
        if (!topVC) return;

        LCCrashViewerController *viewer = [[LCCrashViewerController alloc] init];
        viewer.logContent = logText;
        viewer.savedFilePath = destPath;

        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:viewer];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [topVC presentViewController:nav animated:YES completion:nil];
    });
}

#pragma mark - Constructor

%ctor {
    @autoreleasepool {
        if (!objc_getClass("UIApplication")) {
            return;
        }

        lccc_reload_preferences();
        lccc_prepare_metadata();
        lccc_install_handlers();

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
            lccc_install_handlers();
        }];

        [nc addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
            lccc_reload_preferences();
            lccc_process_pending_crash();
        }];
    }
}
