#import "NMLSettingsViewController.h"
#import "NMLUIHelpers.h"
#import "NMLLocalization.h"
#import "NMLLogging.h"
#import "NMLModManager.h"

#if __has_include("NMLBuildInfo.h")
#import "NMLBuildInfo.h"
#else
#define NML_BUILD_TITLE @""
#define NML_BUILD_TAG @""
#define NML_BUILD_SHA @""
#endif
#ifndef NML_BUILD_REPOSITORY_URL
#define NML_BUILD_REPOSITORY_URL @""
#endif

@interface NMLSettingsChoiceViewController : UITableViewController
@property(nonatomic, copy) NSArray<NSString *> *choices;
@property(nonatomic) NSUInteger selectedIndex;
@property(nonatomic, copy) void (^selectionHandler)(NSUInteger);
@end

@implementation NMLSettingsChoiceViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = NMLScaled(48);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(interfaceScaleChanged)
                                               name:NMLInterfaceScaleDidChangeNotification object:nil];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)interfaceScaleChanged {
    self.tableView.estimatedRowHeight = NMLScaled(48);
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.choices.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"choice"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"choice"];
    cell.textLabel.text = self.choices[indexPath.row];
    cell.textLabel.font = [UIFont systemFontOfSize:NMLScaled(16)];
    cell.textLabel.numberOfLines = 0;
    BOOL selected = (NSUInteger)indexPath.row == self.selectedIndex;
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.accessibilityTraits = selected ? UIAccessibilityTraitButton | UIAccessibilityTraitSelected : UIAccessibilityTraitButton;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    self.selectionHandler(indexPath.row);
    [self.navigationController popViewControllerAnimated:YES];
}

@end

@interface NMLLibraryURLViewController : UITableViewController <UITextFieldDelegate>
@property(nonatomic, strong) UITextField *field;
@property(nonatomic, strong) NSLayoutConstraint *fieldHeightConstraint;
@property(nonatomic, copy) NSString *validationMessage;
@end

@implementation NMLLibraryURLViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = NMLText(@"Library index URL");
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave
        target:self action:@selector(saveTapped)];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = NMLScaled(48);
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    self.field = [UITextField new];
    self.field.font = [UIFont systemFontOfSize:NMLScaled(16)];
    self.field.text = NMLModManager.sharedManager.libraryIndexURLString;
    self.field.placeholder = NMLDefaultLibraryIndexURLString;
    self.field.accessibilityLabel = self.title;
    self.field.keyboardType = UIKeyboardTypeURL;
    self.field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.field.autocorrectionType = UITextAutocorrectionTypeNo;
    self.field.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.field.returnKeyType = UIReturnKeyDone;
    self.field.delegate = self;
    self.fieldHeightConstraint = [self.field.heightAnchor constraintGreaterThanOrEqualToConstant:NMLScaled(24)];
    self.fieldHeightConstraint.active = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(interfaceScaleChanged)
                                               name:NMLInterfaceScaleDidChangeNotification object:nil];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)interfaceScaleChanged {
    self.tableView.estimatedRowHeight = NMLScaled(48);
    self.field.font = [UIFont systemFontOfSize:NMLScaled(16)];
    self.fieldHeightConstraint.constant = NMLScaled(24);
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 2; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return 1; }

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == 0 ? (self.validationMessage ?: NMLText(@"Enter the direct HTTPS address of index.json.")) : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    if (indexPath.section == 1) {
        cell.textLabel.text = NMLText(@"Reset");
        cell.textLabel.font = [UIFont systemFontOfSize:NMLScaled(16)];
        cell.textLabel.textColor = self.view.tintColor;
        cell.accessibilityTraits = UIAccessibilityTraitButton;
        return cell;
    }

    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    self.field.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:self.field];
    UILayoutGuide *margins = cell.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.field.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [self.field.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [self.field.topAnchor constraintEqualToAnchor:margins.topAnchor],
        [self.field.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor]
    ]];
    return cell;
}

- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    if (section != 0 || ![view isKindOfClass:UITableViewHeaderFooterView.class]) return;
    UITableViewHeaderFooterView *footer = (UITableViewHeaderFooterView *)view;
    footer.textLabel.textColor = self.validationMessage ? UIColor.systemRedColor : UIColor.secondaryLabelColor;
}

- (void)updateValidationMessage:(NSString *)message {
    if (self.validationMessage == message || [self.validationMessage isEqualToString:message]) return;
    self.validationMessage = message;
    UITableViewHeaderFooterView *footer = [self.tableView footerViewForSection:0];
    if (!footer) return;
    NMLCrossfadeView(footer, ^{
        footer.textLabel.text = [self tableView:self.tableView titleForFooterInSection:0];
        footer.textLabel.textColor = message ? UIColor.systemRedColor : UIColor.secondaryLabelColor;
    });
    [self.tableView beginUpdates];
    [self.tableView endUpdates];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1) return;
    [self.field resignFirstResponder];
    if (![self.field.text isEqualToString:NMLDefaultLibraryIndexURLString]) {
        NMLCrossfadeView(self.field, ^{ self.field.text = NMLDefaultLibraryIndexURLString; });
    }
    [self updateValidationMessage:nil];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [self saveTapped];
    return NO;
}

- (void)saveTapped {
    NSString *value = [self.field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSURL *url = [NSURL URLWithString:value];
    if (![url.scheme.lowercaseString isEqualToString:@"https"] || !url.host.length) {
        NSString *message = NMLText(@"Enter a complete HTTPS address that points to the index JSON file.");
        [self updateValidationMessage:message];
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, message);
        return;
    }
    [self.field resignFirstResponder];
    NMLModManager.sharedManager.libraryIndexURLString = url.absoluteString;
    [self.navigationController popViewControllerAnimated:YES];
}

@end

typedef NS_ENUM(NSInteger, NMLSettingsSection) {
    NMLSettingsAppearance,
    NMLSettingsLibrary,
    NMLSettingsDevelopment,
    NMLSettingsLaunch,
    NMLSettingsSectionCount
};

@interface NMLSettingsViewController ()
@property(nonatomic, strong) UISwitch *unsignedSwitch;
@property(nonatomic, strong) UISwitch *loggingSwitch;
@property(nonatomic, strong) UISwitch *sortSwitch;
@property(nonatomic, strong) UISwitch *safeLaunchSwitch;
@end

@implementation NMLSettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

static NSString *const NMLSettingsCellID = @"NMLSettingsCell";

static UIFont *NMLSettingsScaledFont(UIFontTextStyle style) {
    if ([style isEqualToString:UIFontTextStyleHeadline]) {
        return [UIFont systemFontOfSize:NMLScaled(17) weight:UIFontWeightSemibold];
    }
    if ([style isEqualToString:UIFontTextStyleFootnote]) {
        return [UIFont systemFontOfSize:NMLScaled(13)];
    }
    return [UIFont systemFontOfSize:NMLScaled(16)];
}

static UILabel *NMLSettingsFooterLabel(NSString *text, UIFontTextStyle style, UIColor *color) {
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = NMLSettingsScaledFont(style);
    label.textColor = color;
    label.numberOfLines = 0;
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    return label;
}

static UITextView *NMLSettingsFooterLinks(NSMutableAttributedString *text, UIFontTextStyle style, UIColor *color) {
    NSRange range = NSMakeRange(0, text.length);
    UIFont *font = NMLSettingsScaledFont(style);
    [text addAttributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: color } range:range];
    UITextView *view = [UITextView new];
    view.backgroundColor = UIColor.clearColor;
    view.editable = NO;
    view.selectable = YES;
    view.scrollEnabled = NO;
    view.textContainerInset = UIEdgeInsetsZero;
    view.textContainer.lineFragmentPadding = 0;
    view.font = font;
    view.linkTextAttributes = @{ NSForegroundColorAttributeName: UIColor.systemBlueColor };
    view.attributedText = text;
    [view setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    return view;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = NMLText(@"Settings");
    self.navigationItem.backButtonDisplayMode = UINavigationItemBackButtonDisplayModeMinimal;
    if (@available(iOS 26.0, *)) {
    } else {
        self.navigationItem.backButtonTitle = @"";
    }
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = NMLScaled(52);
    self.tableView.sectionFooterHeight = UITableViewAutomaticDimension;
    self.unsignedSwitch = [UISwitch new];
    self.unsignedSwitch.on = NMLModManager.sharedManager.allowsUnsignedZIPArchives;
    [self.unsignedSwitch addTarget:self action:@selector(unsignedSettingChanged:) forControlEvents:UIControlEventValueChanged];
    self.loggingSwitch = [UISwitch new];
    self.loggingSwitch.on = NMLLoggingEnabled();
    [self.loggingSwitch addTarget:self action:@selector(loggingSettingChanged:) forControlEvents:UIControlEventValueChanged];
    self.sortSwitch = [UISwitch new];
    self.sortSwitch.on = NMLModManager.sharedManager.sortLibraryByPopularity;
    [self.sortSwitch addTarget:self action:@selector(sortSettingChanged:) forControlEvents:UIControlEventValueChanged];
    self.safeLaunchSwitch = [UISwitch new];
    self.safeLaunchSwitch.on = NMLModManager.sharedManager.launchWithoutMods;
    [self.safeLaunchSwitch addTarget:self action:@selector(safeLaunchChanged:) forControlEvents:UIControlEventValueChanged];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(interfaceScaleChanged)
                                               name:NMLInterfaceScaleDidChangeNotification object:nil];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)interfaceScaleChanged {
    self.tableView.estimatedRowHeight = NMLScaled(52);
    [self.tableView reloadData];
}

- (void)sortSettingChanged:(UISwitch *)sender {
    NMLModManager.sharedManager.sortLibraryByPopularity = sender.isOn;
}

- (void)safeLaunchChanged:(UISwitch *)sender {
    NMLModManager.sharedManager.launchWithoutMods = sender.isOn;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return NMLSettingsSectionCount; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case NMLSettingsAppearance:
        case NMLSettingsLibrary:
        case NMLSettingsDevelopment: return 2;
        default: return 1;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case NMLSettingsAppearance: return NMLText(@"Appearance");
        case NMLSettingsLibrary: return NMLText(@"Library");
        case NMLSettingsDevelopment: return NMLText(@"Development");
        case NMLSettingsLaunch: return NMLText(@"Launch");
        default: return nil;
    }
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    if (section != NMLSettingsLaunch) return nil;

    NSString *buildTitle = NML_BUILD_TITLE;
    if (!buildTitle.length) {
        buildTitle = [NSString stringWithFormat:@"NB-ModLoader-iOS · NB %@", NMLGameVersionString()];
    }
    NSString *tag = NML_BUILD_TAG;
    NSString *sha = NML_BUILD_SHA;
    NSString *shortSHA = [sha substringToIndex:MIN(sha.length, 7)];
    NSString *version = tag.length ? tag : NMLText(@"Local build");
    NSString *details = shortSHA.length ? [NSString stringWithFormat:@"%@  ·  %@", version, shortSHA] : version;
    NSURL *repository = [NSURL URLWithString:NML_BUILD_REPOSITORY_URL];

    UIView *title;
    UIView *metadata;
    if (repository.host.length) {
        NSMutableAttributedString *titleText = [[NSMutableAttributedString alloc] initWithString:buildTitle];
        [titleText addAttribute:NSLinkAttributeName value:repository range:NSMakeRange(0, titleText.length)];
        title = NMLSettingsFooterLinks(titleText, UIFontTextStyleHeadline, UIColor.labelColor);
        NSMutableAttributedString *links = [[NSMutableAttributedString alloc] initWithString:details];
        if (tag.length) {
            NSURL *release = [[[repository URLByAppendingPathComponent:@"releases"]
                URLByAppendingPathComponent:@"tag"] URLByAppendingPathComponent:tag];
            [links addAttribute:NSLinkAttributeName value:release range:NSMakeRange(0, tag.length)];
        }
        if (shortSHA.length) {
            NSURL *commit = [[repository URLByAppendingPathComponent:@"commit"] URLByAppendingPathComponent:sha];
            [links addAttribute:NSLinkAttributeName value:commit
                range:NSMakeRange(details.length - shortSHA.length, shortSHA.length)];
        }
        metadata = NMLSettingsFooterLinks(links, UIFontTextStyleFootnote, UIColor.secondaryLabelColor);
    } else {
        title = NMLSettingsFooterLabel(buildTitle, UIFontTextStyleHeadline, UIColor.labelColor);
        metadata = NMLSettingsFooterLabel(details, UIFontTextStyleFootnote, UIColor.secondaryLabelColor);
    }
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[title, metadata]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = NMLScaled(4);
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    UITableViewHeaderFooterView *footer = [[UITableViewHeaderFooterView alloc] initWithReuseIdentifier:nil];
    [footer.contentView addSubview:stack];
    UILayoutGuide *margins = footer.contentView.layoutMarginsGuide;
    NSLayoutConstraint *trailing = [stack.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor];
    NSLayoutConstraint *bottom = [stack.bottomAnchor constraintEqualToAnchor:footer.contentView.bottomAnchor
                                                                    constant:-NMLScaled(20)];
    trailing.priority = UILayoutPriorityRequired - 1;
    bottom.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        trailing,
        [stack.topAnchor constraintEqualToAnchor:footer.contentView.topAnchor constant:NMLScaled(28)],
        bottom
    ]];
    return footer;
}

- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(__unused NSInteger)section {
    if (![view isKindOfClass:UITableViewHeaderFooterView.class]) return;
    UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
    header.textLabel.font = [UIFont systemFontOfSize:NMLScaled(13) weight:UIFontWeightSemibold];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:NMLSettingsCellID];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:NMLSettingsCellID];
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.textLabel.font = [UIFont systemFontOfSize:NMLScaled(16)];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:NMLScaled(13)];
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.text = nil;
    cell.imageView.tintColor = UIColor.systemBlueColor;
    NSString *symbol = nil;

    switch (indexPath.section) {
        case NMLSettingsAppearance:
            if (indexPath.row == 0) {
                NSString *selected = NMLSelectedLanguageCode();
                cell.textLabel.text = NMLText(@"Language");
                cell.detailTextLabel.text = !selected.length ? NMLText(@"System")
                    : ([selected isEqualToString:@"ru"] ? @"Русский" : @"English");
                symbol = @"character.bubble";
            } else {
                cell.textLabel.text = NMLText(@"Interface scale");
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%.0f%%", NMLInterfaceScale() * 100.0];
                symbol = @"textformat.size";
            }
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            break;
        case NMLSettingsLibrary:
            if (indexPath.row == 0) {
                NSString *url = NMLModManager.sharedManager.libraryIndexURLString;
                cell.textLabel.text = NMLText(@"Library index URL");
                cell.detailTextLabel.text = [url isEqualToString:NMLDefaultLibraryIndexURLString] ? NMLText(@"Default") : url;
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                symbol = @"link";
            } else {
                cell.textLabel.text = NMLText(@"Sort by popularity");
                cell.accessoryView = self.sortSwitch;
                symbol = @"arrow.up.arrow.down";
            }
            break;
        case NMLSettingsDevelopment:
            if (indexPath.row == 0) {
                cell.textLabel.text = NMLText(@"Allow unsigned ZIP files");
                cell.accessoryView = self.unsignedSwitch;
                symbol = @"archivebox";
            } else {
                cell.textLabel.text = NMLText(@"Record diagnostic logs");
                cell.accessoryView = self.loggingSwitch;
                symbol = @"doc.text";
            }
            break;
        case NMLSettingsLaunch:
            cell.textLabel.text = NMLText(@"Launch without mods");
            cell.accessoryView = self.safeLaunchSwitch;
            symbol = @"shield";
            break;
    }
    cell.imageView.image = symbol ? [UIImage systemImageNamed:symbol withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:NMLScaled(17) weight:UIImageSymbolWeightRegular]] : nil;
    if (cell.accessoryView) cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    NSString *settingsTitle = NMLText(@"Settings");
    if (![self.title isEqualToString:settingsTitle]) self.title = settingsTitle;
    [self.tableView reloadData];
}

- (void)showLanguageChoices {
    NSArray<NSString *> *codes = @[@"", @"en", @"ru"];
    NMLSettingsChoiceViewController *screen = [[NMLSettingsChoiceViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    screen.title = NMLText(@"Language");
    screen.choices = @[NMLText(@"System"), @"English", @"Русский"];
    screen.selectedIndex = [codes indexOfObject:NMLSelectedLanguageCode()];
    screen.selectionHandler = ^(NSUInteger index) {
        NMLSetSelectedLanguageCode(codes[index]);
    };
    [self.navigationController pushViewController:screen animated:YES];
}

- (void)showScaleChoices {
    NSArray<NSNumber *> *scales = @[@0.8, @0.9, @1.0, @1.1, @1.2];
    NSMutableArray<NSString *> *labels = [NSMutableArray arrayWithCapacity:scales.count];
    CGFloat currentScale = NMLInterfaceScale();
    NSUInteger selected = NSNotFound;
    for (NSNumber *scale in scales) {
        if (fabs(currentScale - scale.doubleValue) < 0.001) selected = labels.count;
        [labels addObject:[NSString stringWithFormat:@"%.0f%%", scale.doubleValue * 100.0]];
    }
    NMLSettingsChoiceViewController *screen = [[NMLSettingsChoiceViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    screen.title = NMLText(@"Interface scale");
    screen.choices = labels;
    screen.selectedIndex = selected;
    screen.selectionHandler = ^(NSUInteger index) {
        NMLSetInterfaceScale(scales[index].doubleValue);
    };
    [self.navigationController pushViewController:screen animated:YES];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.navigationController.topViewController != self || self.navigationController.transitionCoordinator != nil) return;
    if (indexPath.section == NMLSettingsAppearance) {
        if (indexPath.row == 0) [self showLanguageChoices];
        else [self showScaleChoices];
    } else if (indexPath.section == NMLSettingsLibrary && indexPath.row == 0) {
        NMLLibraryURLViewController *screen = [[NMLLibraryURLViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:screen animated:YES];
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
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Cancel") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action) {
        [sender setOn:NO animated:NMLShouldAnimateView(sender)];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Allow") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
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
@property(nonatomic, copy, nullable) NSString *pendingText;
@property(nonatomic) BOOL hasPendingText;
@property(nonatomic) BOOL pendingScrollToBottom;
@property(nonatomic) NSUInteger loadGeneration;
@end

@implementation NMLLogsViewController

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)interfaceScaleChanged {
    self.textView.font = [UIFont monospacedSystemFontOfSize:NMLScaled(11) weight:UIFontWeightRegular];
    self.textView.textContainerInset = UIEdgeInsetsMake(NMLScaled(12), NMLScaled(12), NMLScaled(12), NMLScaled(12));
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = NMLText(@"Logs");
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    if (@available(iOS 16.0, *)) {
        self.textView = [UITextView textViewUsingTextLayoutManager:NO];
    } else {
        self.textView = [UITextView new];
    }
    self.textView.frame = self.view.bounds;
    self.textView.layoutManager.allowsNonContiguousLayout = YES;
    self.textView.translatesAutoresizingMaskIntoConstraints = NO;
    self.textView.editable = NO;
    self.textView.selectable = YES;
    self.textView.alwaysBounceVertical = YES;
    self.textView.backgroundColor = UIColor.systemBackgroundColor;
    self.textView.textColor = UIColor.labelColor;
    self.textView.font = [UIFont monospacedSystemFontOfSize:NMLScaled(11) weight:UIFontWeightRegular];
    self.textView.textContainerInset = UIEdgeInsetsMake(NMLScaled(12), NMLScaled(12), NMLScaled(12), NMLScaled(12));
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(interfaceScaleChanged)
                                               name:NMLInterfaceScaleDidChangeNotification object:nil];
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

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self applyPendingLogContentIfPossible];
}

- (void)applyPendingLogContentIfPossible {
    if (!self.textView || CGRectGetWidth(self.textView.bounds) <= 0.0) return;
    if (self.hasPendingText) {
        NSString *text = self.pendingText ?: @"";
        self.hasPendingText = NO;
        self.pendingText = nil;
        self.textView.text = text;
    }
    if (self.pendingScrollToBottom) {
        self.pendingScrollToBottom = NO;
        NSUInteger length = self.textView.text.length;
        if (length > 0) {
            [self.textView scrollRangeToVisible:NSMakeRange(length - 1, 1)];
        }
    }
}

- (void)reloadContentsScrollToBottom:(BOOL)scroll {
    NSUInteger generation = ++self.loadGeneration;
    __weak NMLLogsViewController *weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *contents = NMLReadLog();
        NSString *resolved = contents.length ? contents : NMLText(@"No log entries yet.");
        dispatch_async(dispatch_get_main_queue(), ^{
            NMLLogsViewController *strongSelf = weakSelf;
            if (!strongSelf || generation != strongSelf.loadGeneration) return;
            strongSelf.pendingText = resolved;
            strongSelf.hasPendingText = YES;
            strongSelf.pendingScrollToBottom = scroll;
            [strongSelf applyPendingLogContentIfPossible];
        });
    });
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