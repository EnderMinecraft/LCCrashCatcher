#import "LCCCRootListController.h"

static NSString *const kPrefsDomain = @"com.enderdev.lccrashcatcher";
static NSString *const kSavedLogsDir = @"/var/mobile/Library/Logs/LCCrashCatcher";

@interface LCCCLogDetailController : UIViewController
@property (nonatomic, copy) NSString *filePath;
@end

@implementation LCCCLogDetailController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.filePath.lastPathComponent ?: @"Crash Log";
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"Copy"
        style:UIBarButtonItemStylePlain
        target:self
        action:@selector(copyLog)];

    UITextView *textView = [[UITextView alloc] initWithFrame:CGRectZero];
    textView.translatesAutoresizingMaskIntoConstraints = NO;
    textView.editable = NO;
    textView.font = [UIFont monospacedSystemFontOfSize:12.0 weight:UIFontWeightRegular];
    textView.textColor = [UIColor labelColor];
    textView.backgroundColor = [UIColor secondarySystemBackgroundColor];
    textView.text = [NSString stringWithContentsOfFile:self.filePath encoding:NSUTF8StringEncoding error:nil] ?: @"Unable to read log file.";

    [self.view addSubview:textView];
    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [textView.topAnchor constraintEqualToAnchor:guide.topAnchor],
        [textView.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor],
        [textView.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor],
        [textView.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor]
    ]];
}

- (void)copyLog {
    NSString *text = [NSString stringWithContentsOfFile:self.filePath encoding:NSUTF8StringEncoding error:nil] ?: @"";
    [UIPasteboard generalPasteboard].string = text;
}

@end

@interface LCCCLogsListController : UITableViewController
@property (nonatomic, strong) NSArray<NSString *> *logFiles;
@end

@implementation LCCCLogsListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Saved Crash Logs";
    [self reloadLogs];
}

- (void)reloadLogs {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:kSavedLogsDir error:nil] ?: @[];
    self.logFiles = [files sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [b compare:a];
    }];
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.logFiles.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellID = @"LogCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellID];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    cell.textLabel.text = self.logFiles[indexPath.row];
    cell.textLabel.font = [UIFont systemFontOfSize:14.0];
    cell.textLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    LCCCLogDetailController *detail = [[LCCCLogDetailController alloc] init];
    detail.filePath = [kSavedLogsDir stringByAppendingPathComponent:self.logFiles[indexPath.row]];
    [self.navigationController pushViewController:detail animated:YES];
}

@end

@interface LCCCRootListController ()
@property (nonatomic, strong) NSArray *cachedSpecifiers;
@end

@implementation LCCCRootListController

- (NSArray *)specifiers {
    if (!self.cachedSpecifiers) {
        self.cachedSpecifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return self.cachedSpecifiers;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsDomain];
    id value = [defaults objectForKey:key];
    return value ?: [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key) return;
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsDomain];
    [defaults setObject:value forKey:key];
    [defaults synchronize];
}

- (void)viewLogsAction {
    LCCCLogsListController *logsVC = [[LCCCLogsListController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    [self.navigationController pushViewController:logsVC animated:YES];
}

- (void)clearLogsAction {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:kSavedLogsDir error:nil];
    for (NSString *file in files) {
        [fm removeItemAtPath:[kSavedLogsDir stringByAppendingPathComponent:file] error:nil];
    }

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Logs Cleared"
                                                                   message:@"All saved crash logs have been removed."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
