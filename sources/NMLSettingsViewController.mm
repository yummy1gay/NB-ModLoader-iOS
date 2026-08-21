#import "NMLSettingsViewController.h"
#import "NMLUIHelpers.h"
#import "NMLLocalization.h"
#import "NMLLogging.h"
#import "NMLModManager.h"

@interface NMLSettingsViewController ()
@property(nonatomic, strong) UISwitch *unsignedSwitch;
@property(nonatomic, strong) UISwitch *loggingSwitch;
@property(nonatomic, strong) UISwitch *sortSwitch;
@end

@implementation NMLSettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

static NSString *const NMLSettingsCellID = @"NMLSettingsCell";

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = NMLText(@"Settings");
    self.unsignedSwitch = [UISwitch new];
    self.unsignedSwitch.on = NMLModManager.sharedManager.allowsUnsignedZIPArchives;
    [self.unsignedSwitch addTarget:self action:@selector(unsignedSettingChanged:) forControlEvents:UIControlEventValueChanged];
    self.loggingSwitch = [UISwitch new];
    self.loggingSwitch.on = NMLLoggingEnabled();
    [self.loggingSwitch addTarget:self action:@selector(loggingSettingChanged:) forControlEvents:UIControlEventValueChanged];
    self.sortSwitch = [UISwitch new];
    self.sortSwitch.on = NMLModManager.sharedManager.sortLibraryByPopularity;
    [self.sortSwitch addTarget:self action:@selector(sortSettingChanged:) forControlEvents:UIControlEventValueChanged];
}

- (void)sortSettingChanged:(UISwitch *)sender {
    NMLModManager.sharedManager.sortLibraryByPopularity = sender.isOn;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 4; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 2 || section == 3) return 2;
    return 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return NMLText(@"Language");
    if (section == 1) return NMLText(@"Appearance");
    return section == 2 ? NMLText(@"Library") : NMLText(@"Development");
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) return NMLText(@"Use the system language");
    if (section == 1) return nil;
    if (section == 2) return NMLText(@"The address must point directly to an index JSON file over HTTPS. Relative archive and icon URLs are supported.");
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:NMLSettingsCellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:NMLSettingsCellID];
    }
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.detailTextLabel.numberOfLines = 1;
    if (indexPath.section == 0) {
        NSString *selected = NMLSelectedLanguageCode();
        cell.textLabel.text = NMLText(@"Language");
        cell.detailTextLabel.text = !selected.length ? NMLText(@"System")
            : ([selected isEqualToString:@"ru"] ? @"\u0420\u0443\u0441\u0441\u043A\u0438\u0439" : @"English");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 1) {
        cell.textLabel.text = NMLText(@"Interface scale");
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%.0f%%", NMLInterfaceScale() * 100.0];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 2) {
        if (indexPath.row == 0) {
            NSString *url = NMLModManager.sharedManager.libraryIndexURLString;
            cell.textLabel.text = NMLText(@"Library index URL");
            cell.detailTextLabel.text = [url isEqualToString:NMLDefaultLibraryIndexURLString]
                ? NMLFormat(@"Default \u00B7 %@", url) : url;
            cell.detailTextLabel.numberOfLines = 2;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        } else {
            cell.textLabel.text = NMLText(@"Sort by popularity");
            cell.detailTextLabel.text = NMLText(@"Sort mods in the library by download count.");
            cell.detailTextLabel.numberOfLines = 2;
            cell.accessoryView = self.sortSwitch;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
    }
    if (indexPath.row == 0) {
        cell.textLabel.text = NMLText(@"Allow unsigned ZIP files");
        cell.detailTextLabel.text = NMLText(@"Disabled by default");
        cell.accessoryView = self.unsignedSwitch;
    } else {
        cell.textLabel.text = NMLText(@"Record diagnostic logs");
        cell.detailTextLabel.text = NMLText(@"When disabled, the mod loader does not create or append diagnostic log files.");
        cell.detailTextLabel.numberOfLines = 2;
        cell.accessoryView = self.loggingSwitch;
    }
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        UIAlertController *language = [UIAlertController alertControllerWithTitle:NMLText(@"Language") message:nil
            preferredStyle:UIAlertControllerStyleActionSheet];
        NSArray<NSArray<NSString *> *> *options = @[@[@"", NMLText(@"System")], @[@"en", @"English"], @[@"ru", @"\u0420\u0443\u0441\u0441\u043A\u0438\u0439"]];
        for (NSArray<NSString *> *option in options) {
            [language addAction:[UIAlertAction actionWithTitle:option[1] style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
                NMLSetSelectedLanguageCode(option[0]);
                self.title = NMLText(@"Settings");
                [self.tableView reloadData];
            }]];
        }
        [language addAction:[UIAlertAction actionWithTitle:NMLText(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        language.popoverPresentationController.sourceView = [tableView cellForRowAtIndexPath:indexPath];
        [self presentViewController:language animated:YES completion:nil];
        return;
    }
    if (indexPath.section == 1) {
        UIAlertController *scale = [UIAlertController alertControllerWithTitle:NMLText(@"Interface scale") message:nil
            preferredStyle:UIAlertControllerStyleActionSheet];
        for (NSNumber *value in @[@0.8, @0.9, @1.0, @1.1, @1.2]) {
            NSString *title = [NSString stringWithFormat:@"%.0f%%", value.doubleValue * 100.0];
            [scale addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
                NMLSetInterfaceScale(value.doubleValue);
                [self.tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
            }]];
        }
        [scale addAction:[UIAlertAction actionWithTitle:NMLText(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
        scale.popoverPresentationController.sourceView = [tableView cellForRowAtIndexPath:indexPath];
        [self presentViewController:scale animated:YES completion:nil];
        return;
    }
    if (indexPath.section == 2) {
        if (indexPath.row != 0) return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:NMLText(@"Library index URL")
        message:NMLText(@"Enter the direct HTTPS address of index.json.")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.text = NMLModManager.sharedManager.libraryIndexURLString;
        textField.placeholder = NMLDefaultLibraryIndexURLString;
        textField.keyboardType = UIKeyboardTypeURL;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Reset") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        NMLModManager.sharedManager.libraryIndexURLString = NMLDefaultLibraryIndexURLString;
        [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:2] withRowAnimation:UITableViewRowAnimationAutomatic];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Save") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *value = [weakAlert.textFields.firstObject.text
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSURL *url = [NSURL URLWithString:value];
        if (![url.scheme.lowercaseString isEqualToString:@"https"] || !url.host.length) {
            dispatch_async(dispatch_get_main_queue(), ^{
                NMLShowMessage(self, NMLText(@"Invalid Library URL"), NMLText(@"Enter a complete HTTPS address that points to the index JSON file."));
            });
            return;
        }
        NMLModManager.sharedManager.libraryIndexURLString = url.absoluteString;
        [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:2] withRowAnimation:UITableViewRowAnimationAutomatic];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
    }
}

- (void)unsignedSettingChanged:(UISwitch *)sender {
    if (!sender.on) {
        NMLModManager.sharedManager.allowsUnsignedZIPArchives = NO;
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:NMLText(@"Allow unsigned mods?")
        message:NMLText(@"Unsigned ZIP files can replace game resources and may contain malicious or broken content. Only install archives you created or trust.")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Cancel") style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        sender.on = NO;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Allow") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        NMLModManager.sharedManager.allowsUnsignedZIPArchives = YES;
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)loggingSettingChanged:(UISwitch *)sender {
    NMLSetLoggingEnabled(sender.on);
}

@end

@interface NMLLogsViewController ()
@property(nonatomic, strong) UITextView *textView;
@end

@implementation NMLLogsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = NMLText(@"Logs");
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.textView = [UITextView new];
    self.textView.translatesAutoresizingMaskIntoConstraints = NO;
    self.textView.editable = NO;
    self.textView.selectable = YES;
    self.textView.alwaysBounceVertical = YES;
    self.textView.backgroundColor = UIColor.systemBackgroundColor;
    self.textView.textColor = UIColor.labelColor;
    self.textView.font = [UIFont monospacedSystemFontOfSize:NMLScaled(11) weight:UIFontWeightRegular];
    self.textView.textContainerInset = UIEdgeInsetsMake(NMLScaled(12), NMLScaled(12), NMLScaled(12), NMLScaled(12));
    [self.view addSubview:self.textView];
    [NSLayoutConstraint activateConstraints:@[
        [self.textView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.textView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.textView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.textView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];
    UIBarButtonItem *refresh = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
        style:UIBarButtonItemStylePlain target:self action:@selector(refreshTapped)];
    UIBarButtonItem *clear = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"trash"]
        style:UIBarButtonItemStylePlain target:self action:@selector(clearTapped)];
    UIBarButtonItem *share = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction
        target:self action:@selector(shareTapped:)];
    self.navigationItem.rightBarButtonItems = @[share, clear, refresh];
    [self reloadContentsScrollToBottom:YES];
}

- (void)reloadContentsScrollToBottom:(BOOL)scroll {
    NSString *contents = NMLReadLog();
    self.textView.text = contents.length ? contents : NMLText(@"No log entries yet.");
    if (scroll && self.textView.text.length) {
        [self.textView scrollRangeToVisible:NSMakeRange(self.textView.text.length - 1, 1)];
    }
}

- (void)refreshTapped {
    [self reloadContentsScrollToBottom:YES];
}

- (void)clearTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:NMLText(@"Clear logs?")
        message:NMLText(@"This removes the current diagnostic log. A new one will be created automatically.")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Clear") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        NSError *error = nil;
        if (!NMLClearLog(&error)) NMLShowMessage(self, NMLText(@"Could not clear logs"), error.localizedDescription);
        [self reloadContentsScrollToBottom:NO];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)shareTapped:(UIBarButtonItem *)sender {
    NSURL *url = NMLLogFileURL();
    id item = [NSFileManager.defaultManager fileExistsAtPath:url.path] ? url : NMLReadLog();
    UIActivityViewController *activity = [[UIActivityViewController alloc] initWithActivityItems:@[item]
                                                                           applicationActivities:nil];
    activity.popoverPresentationController.barButtonItem = sender;
    [self presentViewController:activity animated:YES completion:nil];
}

@end