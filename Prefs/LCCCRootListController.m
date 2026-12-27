#import "LCCCRootListController.h"

static NSString *const kPrefsDomain = @"com.enderdev.lccrashcatcher";
static NSString *const kPrefsPlistPath = @"/var/mobile/Library/Preferences/com.enderdev.lccrashcatcher.plist";
static NSString *const kSavedLogsDir = @"/var/mobile/Library/Logs/LCCrashCatcher";

static NSString *const kKeyEnabled = @"enabled";
static NSString *const kKeyShowAlert = @"showAlertOnNextLaunch";
static NSString *const kKeyCatchNSException = @"catchNSException";
static NSString *const kKeyCatchSignals = @"catchSignals";
static NSString *const kKeyMaxSavedLogs = @"maxSavedLogs";

@protocol LCCC_PSSpecifierProtocol <NSObject>
@optional
- (id)propertyForKey:(NSString *)key;
@end

@interface PSListController (LCCCPrivateLoading)
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target bundle:(NSBundle *)bundle;
@end

static NSUserDefaults *lccc_prefs_defaults(void) {
    return [[NSUserDefaults alloc] initWithSuiteName:kPrefsDomain];
}

static id lccc_get_pref(NSString *key, id defaultValue) {
    if (!key) return defaultValue;
    NSUserDefaults *defaults = lccc_prefs_defaults();
    id val = [defaults objectForKey:key];
    if (!val) {
        NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:kPrefsPlistPath];
        val = dict[key];
    }
    return val ?: defaultValue;
}

static void lccc_set_pref(NSString *key, id value) {
    if (!key) return;
    NSUserDefaults *defaults = lccc_prefs_defaults();
    if (value) {
        [defaults setObject:value forKey:key];
    } else {
        [defaults removeObjectForKey:key];
    }
    [defaults synchronize];

    NSMutableDictionary *dict = [[NSDictionary dictionaryWithContentsOfFile:kPrefsPlistPath] mutableCopy];
    if (!dict) {
        dict = [NSMutableDictionary dictionary];
    }
    if (value) {
        dict[key] = value;
    } else {
        [dict removeObjectForKey:key];
    }
    NSString *dir = [kPrefsPlistPath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [dict writeToFile:kPrefsPlistPath atomically:YES];
}

static NSArray<NSString *> *lccc_sorted_log_files(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:kSavedLogsDir error:nil] ?: @[];
    return [files sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSDictionary *attrA = [fm attributesOfItemAtPath:[kSavedLogsDir stringByAppendingPathComponent:a] error:nil];
        NSDictionary *attrB = [fm attributesOfItemAtPath:[kSavedLogsDir stringByAppendingPathComponent:b] error:nil];
        NSDate *dateA = attrA[NSFileModificationDate] ?: [NSDate distantPast];
        NSDate *dateB = attrB[NSFileModificationDate] ?: [NSDate distantPast];
        return [dateB compare:dateA];
    }];
}


static void lccc_debug_log(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);

    NSLog(@"[LCCrashCatcherPrefs] %@", msg);

    NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [NSDate date], msg];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return;

    NSString *docsDir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSArray<NSString *> *paths = @[
        [kSavedLogsDir stringByAppendingPathComponent:@"prefs_debug.log"],
        docsDir ? [docsDir stringByAppendingPathComponent:@"lccc_prefs_debug.log"] : @""
    ];

    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in paths) {
        if (path.length == 0) continue;
        NSString *dir = [path stringByDeletingLastPathComponent];
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        if (![fm fileExistsAtPath:path]) {
            [data writeToFile:path atomically:YES];
        } else {
            NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
            [fh seekToEndOfFile];
            [fh writeData:data];
            [fh closeFile];
        }
    }
}

#pragma mark - Crash Log Detail Controller

@interface LCCCLogDetailController : UIViewController
@property (nonatomic, copy) NSString *filePath;
@property (nonatomic, copy) NSString *logContent;
@end

@implementation LCCCLogDetailController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.filePath.lastPathComponent ?: @"Crash Log";
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    self.logContent = [NSString stringWithContentsOfFile:self.filePath
                                                encoding:NSUTF8StringEncoding
                                                   error:nil] ?: @"Unable to read log file.";

    UIBarButtonItem *copyItem = [[UIBarButtonItem alloc]
        initWithTitle:@"Copy"
        style:UIBarButtonItemStylePlain
        target:self
        action:@selector(copyLog)];

    UIBarButtonItem *shareItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemAction
        target:self
        action:@selector(shareLog:)];

    self.navigationItem.rightBarButtonItems = @[shareItem, copyItem];

    UITextView *textView = [[UITextView alloc] initWithFrame:CGRectZero];
    textView.translatesAutoresizingMaskIntoConstraints = NO;
    textView.editable = NO;
    textView.font = [UIFont monospacedSystemFontOfSize:12.0 weight:UIFontWeightRegular];
    textView.textColor = [UIColor labelColor];
    textView.backgroundColor = [UIColor secondarySystemBackgroundColor];
    textView.layer.cornerRadius = 10.0;
    textView.textContainerInset = UIEdgeInsetsMake(12.0, 10.0, 12.0, 10.0);
    textView.text = self.logContent;

    [self.view addSubview:textView];
    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [textView.topAnchor constraintEqualToAnchor:guide.topAnchor constant:12.0],
        [textView.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:12.0],
        [textView.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-12.0],
        [textView.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-12.0]
    ]];
}

- (void)copyLog {
    [UIPasteboard generalPasteboard].string = self.logContent ?: @"";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Copied"
                                                                   message:@"Crash log copied to clipboard."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)shareLog:(UIBarButtonItem *)sender {
    NSMutableArray *items = [NSMutableArray array];
    if (self.filePath && [[NSFileManager defaultManager] fileExistsAtPath:self.filePath]) {
        [items addObject:[NSURL fileURLWithPath:self.filePath]];
    } else if (self.logContent) {
        [items addObject:self.logContent];
    }
    UIActivityViewController *vc = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    vc.popoverPresentationController.barButtonItem = sender;
    [self presentViewController:vc animated:YES completion:nil];
}

@end

#pragma mark - Saved Logs List Controller

@interface LCCCLogsListController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *logsTableView;
@property (nonatomic, strong) NSMutableArray<NSString *> *logFiles;
@end

@implementation LCCCLogsListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Saved Crash Logs";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"Clear"
        style:UIBarButtonItemStylePlain
        target:self
        action:@selector(confirmClearAll)];

    self.logsTableView = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    self.logsTableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.logsTableView.dataSource = self;
    self.logsTableView.delegate = self;
    [self.view addSubview:self.logsTableView];

    [self reloadLogs];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadLogs];
}

- (void)reloadLogs {
    self.logFiles = [lccc_sorted_log_files() mutableCopy];
    [self.logsTableView reloadData];
}

- (void)confirmClearAll {
    if (self.logFiles.count == 0) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Clear All Logs?"
                                                                   message:@"This removes all saved crash reports."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Clear" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSString *file in self.logFiles) {
            [fm removeItemAtPath:[kSavedLogsDir stringByAppendingPathComponent:file] error:nil];
        }
        [self reloadLogs];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return MAX(1, (NSInteger)self.logFiles.count);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.logFiles.count == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"EmptyCell"];
        cell.textLabel.text = @"No crash logs saved yet.";
        cell.textLabel.textColor = [UIColor secondaryLabelColor];
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    static NSString *cellID = @"LogCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellID];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    NSString *name = self.logFiles[indexPath.row];
    NSString *fullPath = [kSavedLogsDir stringByAppendingPathComponent:name];
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:fullPath error:nil];
    NSDate *modDate = attrs[NSFileModificationDate];
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateStyle = NSDateFormatterMediumStyle;
    fmt.timeStyle = NSDateFormatterShortStyle;

    cell.textLabel.text = name;
    cell.textLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    cell.textLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    cell.detailTextLabel.text = modDate ? [fmt stringFromDate:modDate] : @"";
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.logFiles.count == 0) return;
    LCCCLogDetailController *detail = [[LCCCLogDetailController alloc] init];
    detail.filePath = [kSavedLogsDir stringByAppendingPathComponent:self.logFiles[indexPath.row]];
    [self.navigationController pushViewController:detail animated:YES];
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return self.logFiles.count > 0;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle == UITableViewCellEditingStyleDelete && indexPath.row < (NSInteger)self.logFiles.count) {
        NSString *name = self.logFiles[indexPath.row];
        [[NSFileManager defaultManager] removeItemAtPath:[kSavedLogsDir stringByAppendingPathComponent:name] error:nil];
        [self.logFiles removeObjectAtIndex:indexPath.row];
        [self.logsTableView reloadData];
    }
}

@end

#pragma mark - Root Settings Controller

@interface LCCCRootListController ()
@property (nonatomic, strong) UITableView *lcccTableView;
@property (nonatomic, assign) NSUInteger savedLogCount;
@property (nonatomic, strong) NSArray *loadedSpecifiers;
@end

@implementation LCCCRootListController

+ (void)load {
    lccc_debug_log(@"+load called; superclass=%@; bundle=%@", NSStringFromClass([self superclass]), [NSBundle bundleForClass:self].bundlePath);
}

- (instancetype)init {
    self = [super init];
    lccc_debug_log(@"-init called; self=%@ superclass=%@", self, NSStringFromClass([self superclass]));
    return self;
}

- (NSArray *)specifiers {
    if (!self.loadedSpecifiers) {
        NSBundle *bundle = [NSBundle bundleForClass:[self class]];
        NSArray *loaded = nil;
        if ([self respondsToSelector:@selector(loadSpecifiersFromPlistName:target:bundle:)]) {
            loaded = [self loadSpecifiersFromPlistName:@"Root" target:self bundle:bundle];
        }
        if ((!loaded || loaded.count == 0) && [self respondsToSelector:@selector(loadSpecifiersFromPlistName:target:)]) {
            loaded = [self loadSpecifiersFromPlistName:@"Root" target:self];
        }
        self.loadedSpecifiers = loaded ?: @[];
        lccc_debug_log(@"-specifiers count=%lu bundle=%@", (unsigned long)self.loadedSpecifiers.count, bundle.bundlePath);
    }
    return self.loadedSpecifiers;
}

- (id)readPreferenceValue:(id)specifier {
    if (!specifier || ![specifier respondsToSelector:@selector(propertyForKey:)]) {
        return nil;
    }
    id<LCCC_PSSpecifierProtocol> spec = (id<LCCC_PSSpecifierProtocol>)specifier;
    NSString *key = [spec propertyForKey:@"key"];
    id defaultVal = [spec propertyForKey:@"default"];
    return lccc_get_pref(key, defaultVal);
}

- (void)setPreferenceValue:(id)value specifier:(id)specifier {
    if (!specifier || ![specifier respondsToSelector:@selector(propertyForKey:)]) {
        return;
    }
    id<LCCC_PSSpecifierProtocol> spec = (id<LCCC_PSSpecifierProtocol>)specifier;
    NSString *key = [spec propertyForKey:@"key"];
    lccc_set_pref(key, value);
}

- (void)viewLogsAction {
    LCCCLogsListController *logsVC = [[LCCCLogsListController alloc] init];
    [self.navigationController pushViewController:logsVC animated:YES];
}

- (void)clearLogsAction {
    [self clearAllLogs];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"LCCrashCatcher";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.savedLogCount = lccc_sorted_log_files().count;

    if (!self.lcccTableView) {
        self.lcccTableView = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
        self.lcccTableView.translatesAutoresizingMaskIntoConstraints = NO;
        self.lcccTableView.dataSource = self;
        self.lcccTableView.delegate = self;
        [self.view addSubview:self.lcccTableView];

        [NSLayoutConstraint activateConstraints:@[
            [self.lcccTableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
            [self.lcccTableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [self.lcccTableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
            [self.lcccTableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
        ]];
    }

    [self.lcccTableView reloadData];
    lccc_debug_log(@"-viewDidLoad view=%@ frame=%@ table=%@ logs=%lu", self.view, NSStringFromCGRect(self.view.bounds), self.lcccTableView, (unsigned long)self.savedLogCount);
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.savedLogCount = lccc_sorted_log_files().count;
    [self.lcccTableView reloadData];
    lccc_debug_log(@"-viewWillAppear frame=%@ nav=%@ logs=%lu", NSStringFromCGRect(self.view.bounds), self.navigationController, (unsigned long)self.savedLogCount);
}

- (UISwitch *)makeSwitchWithTag:(NSInteger)tag key:(NSString *)key defaultOn:(BOOL)defaultOn {
    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
    sw.tag = tag;
    sw.on = [lccc_get_pref(key, @(defaultOn)) boolValue];
    [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    return sw;
}

- (void)switchChanged:(UISwitch *)sender {
    NSString *key = nil;
    switch (sender.tag) {
        case 1: key = kKeyEnabled; break;
        case 2: key = kKeyShowAlert; break;
        case 3: key = kKeyCatchNSException; break;
        case 4: key = kKeyCatchSignals; break;
        default: break;
    }
    if (key) {
        lccc_set_pref(key, @(sender.on));
    }
}

- (void)presentMaxLogsPicker {
    NSArray<NSNumber *> *choices = @[@5, @10, @20, @50];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Max Saved Logs"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSNumber *num in choices) {
        NSString *title = [NSString stringWithFormat:@"%@ Logs", num];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            lccc_set_pref(kKeyMaxSavedLogs, num);
            [self.lcccTableView reloadData];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)clearAllLogs {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:kSavedLogsDir error:nil];
    for (NSString *file in files) {
        [fm removeItemAtPath:[kSavedLogsDir stringByAppendingPathComponent:file] error:nil];
    }
    self.savedLogCount = 0;
    [self.lcccTableView reloadData];

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Logs Cleared"
                                                                   message:@"All saved crash logs have been removed."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return 2;
        case 1: return 3;
        case 2: return 2;
        default: return 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case 0: return @"General";
        case 1: return @"Capture Scope";
        case 2: return @"Crash Logs";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return @"Preferences reload automatically when a guest app becomes active.";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];

    if (indexPath.section == 0) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        if (indexPath.row == 0) {
            cell.textLabel.text = @"Enable Crash Catching";
            cell.accessoryView = [self makeSwitchWithTag:1 key:kKeyEnabled defaultOn:YES];
        } else {
            cell.textLabel.text = @"Show Viewer on Next Launch";
            cell.accessoryView = [self makeSwitchWithTag:2 key:kKeyShowAlert defaultOn:YES];
        }
    } else if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = @"Catch NSException";
            cell.accessoryView = [self makeSwitchWithTag:3 key:kKeyCatchNSException defaultOn:YES];
        } else if (indexPath.row == 1) {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = @"Catch Fatal Signals";
            cell.accessoryView = [self makeSwitchWithTag:4 key:kKeyCatchSignals defaultOn:YES];
        } else {
            NSInteger maxLogs = [lccc_get_pref(kKeyMaxSavedLogs, @20) integerValue];
            cell.textLabel.text = @"Max Saved Logs";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld", (long)maxLogs];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
    } else if (indexPath.section == 2) {
        if (indexPath.row == 0) {
            cell.textLabel.text = @"View Saved Crash Logs";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)self.savedLogCount];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else {
            cell.textLabel.text = @"Clear Saved Crash Logs";
            cell.textLabel.textColor = [UIColor systemRedColor];
        }
    }

    return cell;
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    if (indexPath.section == 1 && indexPath.row == 2) {
        [self presentMaxLogsPicker];
    } else if (indexPath.section == 2 && indexPath.row == 0) {
        LCCCLogsListController *logsVC = [[LCCCLogsListController alloc] init];
        [self.navigationController pushViewController:logsVC animated:YES];
    } else if (indexPath.section == 2 && indexPath.row == 1) {
        [self clearAllLogs];
    }
}

@end
