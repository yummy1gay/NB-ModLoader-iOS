#import "NMLModDetailViewController.h"
#import "NMLMenuViewController.h"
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
@property(nonatomic, strong) UIBarButtonItem *restoreButton;
- (void)refreshVisibleFeatureControlsExcluding:(NMLFeatureToggle *)excludedToggle;
@end

static void NMLRemoveTemporaryArchive(NSURL *url) {
    NSURL *parent = url.URLByDeletingLastPathComponent;
    if ([parent.URLByDeletingLastPathComponent.lastPathComponent isEqualToString:@"NullsModLoaderIncoming"] &&
        [[NSUUID alloc] initWithUUIDString:parent.lastPathComponent]) {
        [NSFileManager.defaultManager removeItemAtURL:parent error:nil];
    } else if (url) {
        [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    }
}

@implementation NMLModDetailViewController

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (_removeArchiveAfterInstall && _archiveURL) NMLRemoveTemporaryArchive(_archiveURL);
    if (_onCancelOrClose) _onCancelOrClose();
}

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
    CGFloat initialWidth = MAX(CGRectGetWidth(self.view.bounds), 320.0);
    self.headerView = [[NMLModHeaderView alloc] initWithFrame:CGRectMake(0, 0, initialWidth, NMLScaled(220))];
    [self.headerView configureWithModification:self.modification installed:(self.mode == NMLModDetailModeInstalled)];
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
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(interfaceScaleChanged)
                                               name:NMLInterfaceScaleDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(remoteLibraryLoaded)
                                               name:NMLRemoteLibraryDidLoadNotification object:nil];
}

- (void)remoteLibraryLoaded {
    [self.headerView refreshStatsWithModification:self.modification installed:(self.mode == NMLModDetailModeInstalled)];
    [self updateButtons];
    [self.view setNeedsLayout];
}

- (void)interfaceScaleChanged {
    self.tableView.estimatedRowHeight = NMLScaled(58);
    [self.headerView configureWithModification:self.modification installed:(self.mode == NMLModDetailModeInstalled)];
    [self updateButtons];
    [self.tableView reloadData];
    [self.view setNeedsLayout];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (self.isMovingFromParentViewController) {
        self.navigationController.interactivePopGestureRecognizer.enabled = YES;
        if (self.onCancelOrClose) {
            dispatch_block_t callback = self.onCancelOrClose;
            self.onCancelOrClose = nil;
            callback();
        }
    }
}

- (void)setInstallingState:(BOOL)installing {
    BOOL changed = self.installing != installing;
    self.installing = installing;
    if (self.navigationItem.hidesBackButton != installing) {
        [self.navigationItem setHidesBackButton:installing animated:NMLShouldAnimateView(self.viewIfLoaded)];
    }
    if (self.navigationController && changed) {
        self.navigationController.interactivePopGestureRecognizer.enabled = !installing;
    }
    [self updateButtons];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = self.tableView.bounds.size.width;
    if (width <= 0) return;
    CGRect frame = self.headerView.frame;
    frame.size.width = width;
    self.headerView.frame = frame;
    [self.headerView setNeedsLayout];
    [self.headerView layoutIfNeeded];
    CGSize size = [self.headerView systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                                withHorizontalFittingPriority:UILayoutPriorityRequired
                                      verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if (fabs(frame.size.height - size.height) > 0.5) {
        frame.size.height = size.height;
        self.headerView.frame = frame;
        self.tableView.tableHeaderView = self.headerView;
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!self.startsCatalogUpdateOnAppearance) return;
    self.startsCatalogUpdateOnAppearance = NO;
    if (self.mode == NMLModDetailModeRemote &&
        [[NMLModManager.sharedManager installationActionForModification:self.modification] isEqualToString:@"Update"]) {
        [self primaryTapped];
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
            [toggle setOn:!enabled animated:NMLShouldAnimateView(toggle)];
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
            UITableViewCellAccessoryType accessory = enabled ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
            if (cell && cell.accessoryType != accessory) {
                NMLCrossfadeView(cell, ^{ cell.accessoryType = accessory; });
            }
            continue;
        }
        if (![cell.accessoryView isKindOfClass:NMLFeatureToggle.class]) continue;
        NMLFeatureToggle *toggle = (NMLFeatureToggle *)cell.accessoryView;
        if (toggle != excludedToggle && toggle.on != enabled) [toggle setOn:enabled animated:NMLShouldAnimateView(toggle)];
    }
}

- (void)confirmRollback:(NSString *)version {
    NSString *title = NMLFormat(@"Restore version %@", version);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:self.modification.title
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [self setInstallingState:YES];
        NMLModification *mod = self.modification;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error = nil;
            BOOL restored = [NMLModManager.sharedManager rollback:mod error:&error];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self setInstallingState:NO];
                if (restored) [self.navigationController popViewControllerAnimated:YES];
                else {
                    NMLShowMessage(self, title, error.localizedDescription ?: NMLText(@"Unknown error"));
                }
            });
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)restoreTapped {
    NSString *version = [NMLModManager.sharedManager previousVersion:self.modification];
    if (version.length) [self confirmRollback:version];
    else [self updateRestoreButton];
}

- (void)updateRestoreButton {
    NSString *version = self.mode == NMLModDetailModeInstalled && !self.installing
        ? [NMLModManager.sharedManager previousVersion:self.modification] : nil;
    if (version.length && !self.restoreButton) {
        self.restoreButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.uturn.backward"]
            style:UIBarButtonItemStylePlain target:self action:@selector(restoreTapped)];
    }
    UIBarButtonItem *visibleButton = version.length ? self.restoreButton : nil;
    if (visibleButton) visibleButton.accessibilityLabel = NMLFormat(@"Restore version %@", version);
    if (visibleButton != self.navigationItem.rightBarButtonItem) {
        [self.navigationItem setRightBarButtonItem:visibleButton
                                          animated:NMLShouldAnimateView(self.viewIfLoaded) && !self.transitionCoordinator];
    }
}

- (void)updateButtons {
    [self updateRestoreButton];
    if (self.mode == NMLModDetailModeInstalled) {
        NMLSetActionButton(self.primaryButton, NMLText(self.modification.enabled ? @"Disable" : @"Enable"),
            self.modification.enabled ? UIColor.systemOrangeColor : UIColor.systemBlueColor);
        NMLSetActionButton(self.secondaryButton, NMLText(@"Uninstall"), UIColor.systemRedColor);
    } else {
        NSString *action = [NMLModManager.sharedManager installationActionForModification:self.modification];
        NMLSetActionButton(self.primaryButton, NMLText(action), UIColor.systemBlueColor);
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
    if (self.mode == NMLModDetailModeRemote || self.archiveURL) [self beginInstallation];
}

- (void)secondaryTapped {
    if (self.installing) return;
    if (self.mode != NMLModDetailModeInstalled) {
        if (self.onCancelOrClose) {
            dispatch_block_t callback = self.onCancelOrClose;
            self.onCancelOrClose = nil;
            callback();
        }
        [self.navigationController popViewControllerAnimated:YES];
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:NMLText(@"Uninstall modification?")
        message:self.modification.title preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Uninstall") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        NSError *error = nil;
        if ([[NMLModManager sharedManager] removeModification:self.modification error:&error]) {
            [self.navigationController popViewControllerAnimated:YES];
        } else {
            NMLShowMessage(self, NMLText(@"Could not uninstall modification"), error.localizedDescription ?: NMLText(@"Unknown error"));
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)beginInstallation {
    if (!self.viewIfLoaded.window || self.presentedViewController || self.isBeingDismissed ||
        self.isMovingFromParentViewController || self.transitionCoordinator) {
        if (self.removeArchiveAfterInstall && self.archiveURL && !self.viewIfLoaded.window) {
            NMLRemoveTemporaryArchive(self.archiveURL);
            self.archiveURL = nil;
        }
        [self setInstallingState:NO];
        return;
    }
    [self setInstallingState:YES];
    BOOL remote = self.mode == NMLModDetailModeRemote;
    NSProgress *operation = [NSProgress discreteProgressWithTotalUnitCount:1];
    operation.cancellable = YES;
    UIProgressView *bar = nil;
    UIButton *cancel = nil;
    UIAlertController *alert = NMLCancellableProgressAlert(NMLText(@"Installing"),
        NMLText(remote ? @"Downloading..." : @"Reading metadata..."), &bar, &cancel);
    __block __weak NSURLSessionDownloadTask *downloadTask = nil;
    __weak UIAlertController *weakAlert = alert;
    __weak UIButton *weakCancel = cancel;
    [cancel addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        @synchronized (operation) {
            if (!operation.cancellable) return;
            [operation cancel];
        }
        weakCancel.enabled = NO;
        weakAlert.message = NMLText(@"Cancelling...");
        [downloadTask cancel];
    }] forControlEvents:UIControlEventTouchUpInside];

    [self presentViewController:alert animated:YES completion:^{
        if (!remote) {
            [self installArchiveURL:self.archiveURL operation:operation alert:alert bar:bar cancelButton:cancel];
            return;
        }
        bar.hidden = YES;
        downloadTask = [NMLModManager.sharedManager downloadRemoteModification:(NMLRemoteModification *)self.modification
            byteProgress:^(int64_t received, int64_t expected) {
                if (operation.cancelled) return;
                bar.hidden = expected <= 0;
                if (expected > 0) {
                    float value = MIN(1.0, (double)received / (double)expected);
                    alert.message = NMLFormat(@"Downloading... %.0f%%", value * 100.0);
                    [bar setProgress:value animated:YES];
                } else {
                    NSString *size = [NSByteCountFormatter stringFromByteCount:received countStyle:NSByteCountFormatterCountStyleFile];
                    alert.message = NMLFormat(@"Downloading... %@", size);
                }
            } completion:^(NSURL *fileURL, NSError *error) {
                downloadTask = nil;
                if (operation.cancelled || error) {
                    if (fileURL) NMLRemoveTemporaryArchive(fileURL);
                    NMLDismissAlertThen(alert, ^{
                        [self setInstallingState:NO];
                        if (!operation.cancelled) NMLShowMessage(self, NMLText(@"Download failed"), error.localizedDescription);
                    });
                    return;
                }
                [self installArchiveURL:fileURL operation:operation alert:alert bar:bar cancelButton:cancel];
            }];
        if (operation.cancelled) [downloadTask cancel];
    }];
    if (!alert.presentingViewController) {
        if (self.removeArchiveAfterInstall && self.archiveURL && !self.viewIfLoaded.window) {
            NMLRemoveTemporaryArchive(self.archiveURL);
            self.archiveURL = nil;
        }
        [self setInstallingState:NO];
    }
}

- (void)installArchiveURL:(NSURL *)url operation:(NSProgress *)operation alert:(UIAlertController *)alert
                      bar:(UIProgressView *)bar cancelButton:(UIButton *)cancel {
    BOOL remote = self.mode == NMLModDetailModeRemote;
    BOOL temporary = remote || self.removeArchiveAfterInstall;
    NSString *expectedID = remote ? self.modification.identifier : nil;
    bar.hidden = NO;
    [bar setProgress:0.08 animated:NO];
    alert.message = NMLText(@"Reading metadata...");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL scoped = [url startAccessingSecurityScopedResource];
        NSError *error = nil;
        NMLModification *installed = [NMLModManager.sharedManager installArchiveAtURL:url
            expectedModificationID:expectedID operation:operation willCommit:^{
                dispatch_async(dispatch_get_main_queue(), ^{
                    cancel.enabled = NO;
                    alert.message = NMLText(@"Finishing installation...");
                });
            } progress:^(unsigned long long completed, unsigned long long total) {
                if (!total || operation.cancelled) return;
                double value = MIN(1.0, (double)completed / (double)total);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (operation.cancelled) return;
                    alert.message = NMLFormat(@"Extracting files... %.0f%%", value * 100.0);
                    [bar setProgress:(float)(0.12 + value * 0.83) animated:YES];
                });
            } error:&error];
        if (scoped) [url stopAccessingSecurityScopedResource];
        if (temporary && (installed || remote)) NMLRemoveTemporaryArchive(url);
        dispatch_async(dispatch_get_main_queue(), ^{
            cancel.enabled = NO;
            NMLDismissAlertThen(alert, ^{
                if (!installed) {
                    if (self.removeArchiveAfterInstall && self.archiveURL && !self.viewIfLoaded.window) {
                        NMLRemoveTemporaryArchive(self.archiveURL);
                        self.archiveURL = nil;
                    }
                    [self setInstallingState:NO];
                    if (!operation.cancelled) NMLShowMessage(self, NMLText(@"Installation failed"),
                        NMLText(error.localizedDescription ?: @"Unknown error"));
                    return;
                }
                self.modification = installed;
                self.mode = NMLModDetailModeInstalled;
                self.archiveURL = nil;
                if (self.onCancelOrClose) {
                    dispatch_block_t callback = self.onCancelOrClose;
                    self.onCancelOrClose = nil;
                    callback();
                }
                self.title = installed.title;
                NMLCrossfadeView(self.tableView, ^{
                    [self.headerView configureWithModification:installed installed:YES];
                    [self rebuildFeatureSections];
                    [self.tableView reloadData];
                });
                [self setInstallingState:NO];
                [self.view setNeedsLayout];
                NMLShowMessage(self, NMLText(@"Installation complete"),
                    NMLFormat(@"Modification \u201C%@\u201D was installed successfully.", installed.title));
            });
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
            if (self.modification == remote) {
                NMLModIconView *iconView = self.headerView.modIconView;
                NMLCrossfadeView(iconView, ^{ [iconView setModificationIcon:image]; });
            }
        });
    }] resume];
}

@end