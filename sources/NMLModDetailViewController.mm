#import "NMLModDetailViewController.h"
#import "NMLUIHelpers.h"
#import "NMLModCell.h"
#import "NMLLocalization.h"
#import "NMLModels.h"
#import "NMLModManager.h"

@interface NMLModDetailViewController ()
@property(nonatomic, strong) UITableView *tableView;
@property(nonatomic, strong) NMLModHeaderView *headerView;
@property(nonatomic, strong) UIButton *primaryButton;
@property(nonatomic, strong) UIButton *secondaryButton;
@property(nonatomic, strong) NSArray<NSArray<NMLFeature *> *> *sectionFeatures;
@property(nonatomic, strong) NSArray<NSString *> *sectionTitles;
@property(nonatomic, strong) NSArray<NSString *> *sectionTitleHTML;
@property(nonatomic, strong) NSArray<NSString *> *sectionFooters;
@property(nonatomic, strong) NSArray<NSString *> *sectionFooterHTML;
@property(nonatomic) BOOL installing;
- (void)refreshVisibleFeatureControlsExcluding:(NMLFeatureToggle *)excludedToggle;
@end

@implementation NMLModDetailViewController

- (instancetype)initWithModification:(NMLModification *)modification
                                mode:(NMLModDetailMode)mode
                          archiveURL:(NSURL *)archiveURL {
    self = [super init];
    if (!self) return nil;
    _modification = modification;
    _mode = mode;
    _archiveURL = archiveURL;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.modification.title;
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = NMLScaled(58);
    self.headerView = [[NMLModHeaderView alloc] initWithFrame:CGRectMake(0, 0, 1, NMLScaled(220))];
    [self.headerView configureWithModification:self.modification];
    self.tableView.tableHeaderView = self.headerView;

    self.primaryButton = NMLActionButton(NMLText(@"Install"));
    self.secondaryButton = NMLActionButton(NMLText(@"Cancel"));
    [self.primaryButton addTarget:self action:@selector(primaryTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.secondaryButton addTarget:self action:@selector(secondaryTapped) forControlEvents:UIControlEventTouchUpInside];
    UIView *separator = [UIView new];
    separator.translatesAutoresizingMaskIntoConstraints = NO;
    separator.backgroundColor = UIColor.separatorColor;
    [separator.widthAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale].active = YES;
    [separator.heightAnchor constraintEqualToConstant:NMLScaled(22)].active = YES;
    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[self.secondaryButton, separator, self.primaryButton]];
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.distribution = UIStackViewDistributionFillProportionally;
    buttons.alignment = UIStackViewAlignmentCenter;
    buttons.spacing = 6;
    UIEdgeInsets contentInset = self.tableView.contentInset;
    contentInset.bottom += NMLScaled(58);
    self.tableView.contentInset = contentInset;
    UIEdgeInsets indicatorInset = self.tableView.verticalScrollIndicatorInsets;
    indicatorInset.bottom += NMLScaled(58);
    self.tableView.verticalScrollIndicatorInsets = indicatorInset;
    [self.view addSubview:self.tableView];
    [self.view addSubview:buttons];
    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [buttons.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [buttons.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.view.leadingAnchor constant:18],
        [buttons.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.trailingAnchor constant:-18],
        [buttons.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-8]
    ]];
    [self rebuildFeatureSections];
    [self updateButtons];
    [self loadRemoteIconIfNeeded];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = self.tableView.bounds.size.width;
    if (width <= 0) return;
    CGRect frame = self.headerView.frame;
    frame.size.width = width;
    self.headerView.frame = frame;
    CGSize size = [self.headerView systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                                withHorizontalFittingPriority:UILayoutPriorityRequired
                                      verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (fabs(frame.size.height - size.height) > 0.5) {
        frame.size.height = size.height;
        self.headerView.frame = frame;
        self.tableView.tableHeaderView = self.headerView;
    }
}

- (void)rebuildFeatureSections {
    NSMutableDictionary<NSString *, NMLFeature *> *featuresByKey = [NSMutableDictionary dictionary];
    for (NMLFeature *feature in self.modification.features) featuresByKey[feature.key] = feature;
    NSMutableSet<NSString *> *groupedKeys = [NSMutableSet set];
    NSMutableArray *sections = [NSMutableArray array];
    NSMutableArray *titles = [NSMutableArray array];
    NSMutableArray *titleHTML = [NSMutableArray array];
    NSMutableArray *footers = [NSMutableArray array];
    NSMutableArray *footerHTML = [NSMutableArray array];
    for (NMLFeatureGroup *group in self.modification.featureGroups) {
        NSMutableArray *features = [NSMutableArray array];
        for (NSString *key in group.featureKeys) {
            NMLFeature *feature = featuresByKey[key];
            if (feature) { [features addObject:feature]; [groupedKeys addObject:key]; }
        }
        if (!features.count) continue;
        [sections addObject:features];
        [titles addObject:group.name ?: @""];
        [titleHTML addObject:group.nameHTML ?: group.name ?: @""];
        [footers addObject:group.groupDescription ?: @""];
        [footerHTML addObject:group.groupDescriptionHTML ?: @""];
    }
    NSMutableArray *ungrouped = [NSMutableArray array];
    for (NMLFeature *feature in self.modification.features) {
        if (![groupedKeys containsObject:feature.key]) [ungrouped addObject:feature];
    }
    if (ungrouped.count) {
        [sections addObject:ungrouped];
        NSString *otherTitle = sections.count > 1 ? NMLText(@"Other features") : NMLText(@"Features");
        [titles addObject:otherTitle];
        [titleHTML addObject:otherTitle];
        [footers addObject:@""];
        [footerHTML addObject:@""];
    }
    self.sectionFeatures = sections;
    self.sectionTitles = titles;
    self.sectionTitleHTML = titleHTML;
    self.sectionFooters = footers;
    self.sectionFooterHTML = footerHTML;
}

- (BOOL)isRadioFeature:(NMLFeature *)feature {
    for (NMLFeatureGroup *group in self.modification.featureGroups) {
        if (group.radioGroup && [group.featureKeys containsObject:feature.key]) return YES;
    }
    return NO;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return self.sectionFeatures.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return self.sectionFeatures[section].count; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return self.sectionTitles[section].length ? self.sectionTitles[section] : nil;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return self.sectionFooters[section].length ? self.sectionFooters[section] : nil;
}

- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    if (section >= (NSInteger)self.sectionTitleHTML.count ||
        ![view isKindOfClass:UITableViewHeaderFooterView.class]) return;
    NSString *html = self.sectionTitleHTML[section];
    if (!html.length) return;
    UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
    header.textLabel.attributedText = NMLAttributedHTMLString(html,
        [UIFont systemFontOfSize:NMLScaled(13) weight:UIFontWeightSemibold], UIColor.secondaryLabelColor);
}

- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    if (section >= (NSInteger)self.sectionFooterHTML.count || ![view isKindOfClass:UITableViewHeaderFooterView.class]) return;
    NSString *html = self.sectionFooterHTML[section];
    if (!html.length) return;
    UITableViewHeaderFooterView *footer = (UITableViewHeaderFooterView *)view;
    footer.textLabel.numberOfLines = 0;
    footer.textLabel.attributedText = NMLAttributedHTMLString(html, [UIFont systemFontOfSize:NMLScaled(13)], UIColor.secondaryLabelColor);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *identifier = @"feature";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:identifier];
    NMLFeature *feature = self.sectionFeatures[indexPath.section][indexPath.row];
    cell.textLabel.attributedText = NMLAttributedHTMLString(feature.nameHTML.length ? feature.nameHTML : feature.name,
        [UIFont systemFontOfSize:NMLScaled(16) weight:UIFontWeightMedium], UIColor.labelColor);
    cell.detailTextLabel.attributedText = NMLAttributedHTMLString(feature.featureDescriptionHTML ?: @"",
        [UIFont systemFontOfSize:NMLScaled(13)], UIColor.secondaryLabelColor);
    cell.detailTextLabel.numberOfLines = 0;
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    BOOL installed = self.mode == NMLModDetailModeInstalled;
    cell.selectionStyle = installed ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    if (installed) {
        BOOL enabled = [[NMLModManager sharedManager] isFeatureEnabled:feature inModification:self.modification];
        if ([self isRadioFeature:feature]) {
            cell.accessoryType = enabled ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        } else {
            NMLFeatureToggle *toggle = [NMLFeatureToggle new];
            toggle.feature = feature;
            toggle.on = enabled;
            [toggle addTarget:self action:@selector(featureChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.mode != NMLModDetailModeInstalled) return;
    NMLFeature *feature = self.sectionFeatures[indexPath.section][indexPath.row];
    BOOL enabled = [[NMLModManager sharedManager] isFeatureEnabled:feature inModification:self.modification];
    NMLFeatureToggle *toggle = nil;
    if (![self isRadioFeature:feature]) {
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        if ([cell.accessoryView isKindOfClass:NMLFeatureToggle.class]) {
            toggle = (NMLFeatureToggle *)cell.accessoryView;
            [toggle setOn:!enabled animated:YES];
        }
    }
    [[NMLModManager sharedManager] setFeature:feature enabled:!enabled inModification:self.modification];
    [self refreshVisibleFeatureControlsExcluding:toggle];
}

- (void)featureChanged:(NMLFeatureToggle *)sender {
    [[NMLModManager sharedManager] setFeature:sender.feature enabled:sender.on inModification:self.modification];
    [self refreshVisibleFeatureControlsExcluding:sender];
}

- (void)refreshVisibleFeatureControlsExcluding:(NMLFeatureToggle *)excludedToggle {
    NMLModManager *manager = NMLModManager.sharedManager;
    for (NSIndexPath *indexPath in self.tableView.indexPathsForVisibleRows) {
        if (indexPath.section >= (NSInteger)self.sectionFeatures.count ||
            indexPath.row >= (NSInteger)self.sectionFeatures[indexPath.section].count) continue;
        NMLFeature *feature = self.sectionFeatures[indexPath.section][indexPath.row];
        BOOL enabled = [manager isFeatureEnabled:feature inModification:self.modification];
        UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
        if ([self isRadioFeature:feature]) {
            cell.accessoryType = enabled ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
            continue;
        }
        if (![cell.accessoryView isKindOfClass:NMLFeatureToggle.class]) continue;
        NMLFeatureToggle *toggle = (NMLFeatureToggle *)cell.accessoryView;
        if (toggle != excludedToggle && toggle.on != enabled) [toggle setOn:enabled animated:YES];
    }
}

- (void)updateButtons {
    if (self.mode == NMLModDetailModeInstalled) {
        NMLSetActionButton(self.primaryButton, NMLText(self.modification.enabled ? @"Disable" : @"Enable"),
            self.modification.enabled ? UIColor.systemOrangeColor : UIColor.systemBlueColor);
        NMLSetActionButton(self.secondaryButton, NMLText(@"Uninstall"), UIColor.systemRedColor);
    } else {
        BOOL alreadyInstalled = NO;
        for (NMLModification *installed in NMLModManager.sharedManager.modifications) {
            if ([installed.identifier isEqualToString:self.modification.identifier]) { alreadyInstalled = YES; break; }
        }
        NMLSetActionButton(self.primaryButton, NMLText(alreadyInstalled ? @"Reinstall" : @"Install"), UIColor.systemBlueColor);
        NMLSetActionButton(self.secondaryButton, NMLText(@"Cancel"), UIColor.secondaryLabelColor);
    }
    self.primaryButton.enabled = !self.installing;
    self.secondaryButton.enabled = !self.installing;
}

- (void)primaryTapped {
    if (self.installing) return;
    if (self.mode == NMLModDetailModeInstalled) {
        BOOL enabled = !self.modification.enabled;
        self.modification.enabled = enabled;
        [[NMLModManager sharedManager] setModification:self.modification enabled:enabled];
        [self updateButtons];
        return;
    }
    if (self.mode == NMLModDetailModeRemote) {
        [self downloadAndInstall:(NMLRemoteModification *)self.modification];
    } else if (self.archiveURL) {
        [self installArchiveURL:self.archiveURL removeAfterInstall:self.removeArchiveAfterInstall];
    }
}

- (void)secondaryTapped {
    if (self.installing) return;
    if (self.mode != NMLModDetailModeInstalled) {
        [self.navigationController popViewControllerAnimated:YES];
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:NMLText(@"Uninstall modification?")
        message:self.modification.title preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Uninstall") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        NSError *error = nil;
        if ([[NMLModManager sharedManager] removeModification:self.modification error:&error]) {
            [self.navigationController popViewControllerAnimated:YES];
        } else {
            NMLShowMessage(self, NMLText(@"Could not uninstall modification"), error.localizedDescription ?: NMLText(@"Unknown error"));
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)downloadAndInstall:(NMLRemoteModification *)mod {
    self.installing = YES;
    [self updateButtons];
    UIProgressView *progressBar = nil;
    UIAlertController *progress = NMLProgressAlert(NMLText(@"Installing"),
        NMLFormat(@"Downloading... %.0f%%", 0.0), &progressBar);
    [progressBar setProgress:0 animated:NO];
    [self presentViewController:progress animated:YES completion:nil];
    [[NMLModManager sharedManager] downloadRemoteModification:mod progress:^(double value) {
        progress.message = NMLFormat(@"Downloading... %.0f%%", value * 100.0);
        [progressBar setProgress:(float)value animated:YES];
    } completion:^(NSURL *fileURL, NSError *error) {
        if (error) {
            self.installing = NO;
            [self updateButtons];
            [progress dismissViewControllerAnimated:YES completion:^{ NMLShowMessage(self, NMLText(@"Download failed"), error.localizedDescription); }];
            return;
        }
        [progress dismissViewControllerAnimated:NO completion:^{
            [self installArchiveURL:fileURL removeAfterInstall:YES];
        }];
    }];
}

- (void)installArchiveURL:(NSURL *)url removeAfterInstall:(BOOL)removeAfterInstall {
    self.installing = YES;
    [self updateButtons];
    UIProgressView *progressBar = nil;
    UIAlertController *progress = NMLProgressAlert(NMLText(@"Installing"),
        NMLText(@"Reading metadata..."), &progressBar);
    [progressBar setProgress:0.08 animated:NO];
    [self presentViewController:progress animated:YES completion:nil];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL scoped = [url startAccessingSecurityScopedResource];
        NSError *error = nil;
        NMLModification *installed = [[NMLModManager sharedManager] installArchiveAtURL:url
            progress:^(unsigned long long completed, unsigned long long total) {
                if (!total) return;
                double extraction = MIN(1.0, (double)completed / (double)total);
                dispatch_async(dispatch_get_main_queue(), ^{
                    progress.message = NMLFormat(@"Extracting files... %.0f%%", extraction * 100.0);
                    [progressBar setProgress:(float)(0.12 + extraction * 0.83) animated:YES];
                });
            } error:&error];
        if (scoped) [url stopAccessingSecurityScopedResource];
        if (removeAfterInstall) {
            [NSFileManager.defaultManager removeItemAtURL:url error:nil];
            NSURL *parent = url.URLByDeletingLastPathComponent;
            if ([parent.lastPathComponent.lowercaseString isEqualToString:@"nullsmodloaderincoming"] ||
                [parent.URLByDeletingLastPathComponent.lastPathComponent.lowercaseString isEqualToString:@"nullsmodloaderincoming"]) {
                [NSFileManager.defaultManager removeItemAtURL:parent error:nil];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [progressBar setProgress:1.0 animated:YES];
            self.installing = NO;
            [progress dismissViewControllerAnimated:YES completion:^{
                if (error || !installed) {
                    [self updateButtons];
                    NMLShowMessage(self, NMLText(@"Installation failed"), error.localizedDescription ?: NMLText(@"Unknown error"));
                    return;
                }
                self.modification = installed;
                self.mode = NMLModDetailModeInstalled;
                self.archiveURL = nil;
                self.title = installed.title;
                [self.headerView configureWithModification:installed];
                [self rebuildFeatureSections];
                [self.tableView reloadData];
                [self updateButtons];
                [self.view setNeedsLayout];
                NMLShowMessage(self, NMLText(@"Installation complete"),
                    NMLFormat(@"Modification \u201C%@\u201D was installed successfully.", installed.title));
            }];
        });
    });
}

- (void)loadRemoteIconIfNeeded {
    if (self.modification.icon || ![self.modification isKindOfClass:NMLRemoteModification.class]) return;
    NMLRemoteModification *remote = (NMLRemoteModification *)self.modification;
    if (!remote.iconURL) return;
    UIImage *cached = [NMLRemoteIconCache() objectForKey:remote.iconURL];
    if (cached) {
        remote.icon = cached;
        [self.headerView.modIconView setModificationIcon:cached];
        return;
    }
    [[NSURLSession.sharedSession dataTaskWithURL:remote.iconURL completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        UIImage *image = !error && status >= 200 && status < 300 ? NMLIconImageFromData(data) : nil;
        if (!image) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            [NMLRemoteIconCache() setObject:image forKey:remote.iconURL cost:NMLImageMemoryCost(image)];
            remote.icon = image;
            [self.headerView.modIconView setModificationIcon:image];
        });
    }] resume];
}

@end