#import "NMLMenuViewController.h"
#import "NMLUIHelpers.h"
#import "NMLModCell.h"
#import "NMLModDetailViewController.h"
#import "NMLSettingsViewController.h"
#import "NMLHooks.h"
#import "NMLLocalization.h"
#import "NMLLogging.h"
#import "NMLModManager.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface NMLMenuViewController () <UIDocumentPickerDelegate, UITableViewDataSourcePrefetching>
@property(nonatomic, strong) UISegmentedControl *segments;
@property(nonatomic, strong) NSArray<NMLRemoteModification *> *remoteMods;
@property(nonatomic, strong) NSArray<NMLRemoteModification *> *visibleRemoteMods;
@property(nonatomic, strong) NSDictionary<NSString *, NSString *> *remoteCategories;
@property(nonatomic, copy) NSString *selectedCategory;
@property(nonatomic, strong) NSError *remoteError;
@property(nonatomic, strong) NSMutableSet<NSURL *> *loadingIconURLs;
@property(nonatomic, strong) UIBarButtonItem *doneButton;
@property(nonatomic, strong) UIBarButtonItem *settingsButton;
@property(nonatomic, strong) UIBarButtonItem *addButton;
@property(nonatomic, strong) UIBarButtonItem *logsButton;
@property(nonatomic, strong) UIBarButtonItem *categoryButton;
@property(nonatomic, strong) UIBarButtonItem *priorityButton;
@property(nonatomic, strong) UIBarButtonItem *priorityDoneButton;
@property(nonatomic) BOOL loadingRemote;
@property(nonatomic) BOOL preparingReload;
@property(nonatomic) BOOL suppressNextInstalledReload;
@property(nonatomic) NSUInteger remoteRequestGeneration;
@property(nonatomic, strong) NSMutableSet<NSString *> *expandedModIdentifiers;
- (void)openLocalArchiveAtURL:(NSURL *)url removeAfterInstall:(BOOL)removeAfterInstall;
@end

@implementation NMLMenuViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Null's Mod Loader";
    self.loadingIconURLs = [NSMutableSet set];
    self.expandedModIdentifiers = [NSMutableSet set];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = NMLScaled(104);
    [self.tableView registerClass:NMLModCell.class forCellReuseIdentifier:@"mod"];
    self.tableView.prefetchDataSource = self;
    self.segments = [[UISegmentedControl alloc] initWithItems:@[NMLText(@"Installed"), NMLText(@"Library")]];
    self.segments.selectedSegmentIndex = 0;
    [self.segments addTarget:self action:@selector(segmentChanged) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = self.segments;
    self.settingsButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape"]
        style:UIBarButtonItemStylePlain target:self action:@selector(settingsTapped)];
    self.addButton = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
        target:self action:@selector(importTapped)];
    self.logsButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"doc.text"]
        style:UIBarButtonItemStylePlain target:self action:@selector(logsTapped)];
    self.categoryButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"line.3.horizontal.decrease.circle"]
        style:UIBarButtonItemStylePlain target:nil action:nil];
    self.priorityButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.up.arrow.down"]
        style:UIBarButtonItemStylePlain target:self action:@selector(priorityTapped)];
    self.priorityButton.accessibilityLabel = NMLText(@"Mod priority");
    self.priorityDoneButton = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
        target:self action:@selector(priorityTapped)];
    [self updateNavigationItems];
    self.doneButton = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
        target:self action:@selector(doneTapped)];
    self.navigationItem.rightBarButtonItem = self.doneButton;
    UIRefreshControl *refresh = [UIRefreshControl new];
    [refresh addTarget:self action:@selector(refreshRemote:) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = refresh;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(managerReloaded)
                                               name:NMLModManagerDidReloadNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(libraryIndexChanged)
                                               name:NMLLibraryIndexDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(languageChanged)
                                               name:NMLLanguageDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(loggingSettingChanged)
                                               name:NMLLoggingSettingDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(interfaceScaleChanged)
                                               name:NMLInterfaceScaleDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(librarySortChanged)
                                               name:NMLSortLibraryByPopularityDidChangeNotification object:nil];
    NMLLog(@"Mod loader menu opened");
}

- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)priorityTapped {
    BOOL editingPriority = !self.tableView.editing;
    [self.tableView setEditing:editingPriority animated:YES];
    self.segments.enabled = !editingPriority;
    self.navigationItem.rightBarButtonItem = editingPriority ? self.priorityDoneButton : self.doneButton;
    [self updateNavigationItems];
    [self.tableView reloadData];
}
- (void)doneTapped {
    if (self.preparingReload) return;
    __block NSError *error = nil;
    if (!NMLCanRequestGameReload(&error)) {
        NMLShowGameReloadError(self, error);
        return;
    }
    self.preparingReload = YES;
    self.doneButton.enabled = NO;
    self.segments.enabled = NO;
    self.tableView.userInteractionEnabled = NO;
    for (UIBarButtonItem *item in self.navigationItem.leftBarButtonItems) item.enabled = NO;
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spinner.color = UIColor.systemBlueColor;
    [spinner startAnimating];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:spinner];
    NMLLog(@"Done tapped; preparing mod files while the loader remains visible");

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            @try {
                NMLModManager *manager = [NMLModManager sharedManager];
                [manager preparePatchedResources];
            } @catch (NSException *exception) {
                error = [NSError errorWithDomain:NMLRestartErrorDomain code:8 userInfo:@{
                    NSLocalizedDescriptionKey: exception.reason ?: @"Preparing modification resources raised an exception."
                }];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            NSError *nativeError = error;
            if (!nativeError) {
                @try {
                    if (!NMLPrepareNativeGameReload(&nativeError)) {
                        NMLCancelGameReload();
                    } else {
                        __block BOOL drainCompleted = NO;
                        BOOL drainStarted = NMLBeginGameReloadDrain(^{
                            drainCompleted = YES;
                            UIViewController *presentedController = self.navigationController ?: self;
                            [presentedController dismissViewControllerAnimated:YES completion:^{
                                NSError *commitError = nil;
                                @try {
                                    if (!NMLCommitGameReload(&commitError)) NMLCancelGameReload();
                                } @catch (NSException *exception) {
                                    NMLCancelGameReload();
                                    commitError = [NSError errorWithDomain:NMLRestartErrorDomain code:3 userInfo:@{
                                        NSLocalizedDescriptionKey: exception.reason ?: @"The native game reload request raised an exception."
                                    }];
                                }
                                if (commitError) {
                                    UIViewController *root = NMLKeyWindow().rootViewController;
                                    NMLShowGameReloadError(root, commitError);
                                }
                            }];
                        }, &nativeError);
                        if (!drainStarted) {
                            NMLCancelGameReload();
                        } else {
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)),
                                           dispatch_get_main_queue(), ^{
                                if (drainCompleted) return;
                                NMLLog(@"WARNING: game reload drain timed out after 10 seconds");
                                NMLCancelGameReload();
                                self.preparingReload = NO;
                                self.navigationItem.rightBarButtonItem = self.doneButton;
                                self.doneButton.enabled = YES;
                                self.segments.enabled = YES;
                                self.tableView.userInteractionEnabled = YES;
                                for (UIBarButtonItem *item in self.navigationItem.leftBarButtonItems) item.enabled = YES;
                                NMLShowGameReloadError(self, [NSError errorWithDomain:NMLRestartErrorDomain code:10 userInfo:@{
                                    NSLocalizedDescriptionKey: @"The game did not respond to the reload request in time. Try restarting the game manually."
                                }]);
                            });
                        }
                    }
                } @catch (NSException *exception) {
                    NMLCancelGameReload();
                    nativeError = [NSError errorWithDomain:NMLRestartErrorDomain code:3 userInfo:@{
                        NSLocalizedDescriptionKey: exception.reason ?: @"The native game reload request raised an exception."
                    }];
                }
            }
            if (!nativeError) return;
            self.preparingReload = NO;
            self.navigationItem.rightBarButtonItem = self.doneButton;
            self.doneButton.enabled = YES;
            self.segments.enabled = YES;
            self.tableView.userInteractionEnabled = YES;
            for (UIBarButtonItem *item in self.navigationItem.leftBarButtonItems) item.enabled = YES;
            NMLShowGameReloadError(self, nativeError);
        });
    });
}
- (void)settingsTapped { [self.navigationController pushViewController:[NMLSettingsViewController new] animated:YES]; }
- (void)logsTapped { [self.navigationController pushViewController:[NMLLogsViewController new] animated:YES]; }
- (void)loggingSettingChanged { [self updateNavigationItems]; }
- (void)interfaceScaleChanged {
    self.tableView.estimatedRowHeight = NMLScaled(104);
    [self.tableView reloadData];
}
- (void)languageChanged {
    [self.segments setTitle:NMLText(@"Installed") forSegmentAtIndex:0];
    [self.segments setTitle:NMLText(@"Library") forSegmentAtIndex:1];
    self.selectedCategory = nil;
    self.remoteCategories = nil;
    self.remoteMods = nil;
    self.visibleRemoteMods = nil;
    self.remoteRequestGeneration++;
    self.loadingRemote = NO;
    [self updateNavigationItems];
    [self.tableView reloadData];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [NMLModManager.sharedManager reload]; });
    if (self.segments.selectedSegmentIndex == 1) [self loadRemote];
}
- (void)managerReloaded {
    if (self.suppressNextInstalledReload) {
        self.suppressNextInstalledReload = NO;
        return;
    }
    if (self.segments.selectedSegmentIndex == 0) [self.tableView reloadData];
}
- (void)libraryIndexChanged {
    self.remoteRequestGeneration++;
    self.loadingRemote = NO;
    self.remoteMods = nil;
    self.visibleRemoteMods = nil;
    self.remoteCategories = nil;
    self.selectedCategory = nil;
    self.remoteError = nil;
    if (self.segments.selectedSegmentIndex == 1) [self loadRemote];
}

- (void)librarySortChanged {
    [self applyCategoryFilter];
    [self.tableView reloadData];
}

- (void)segmentChanged {
    if (self.tableView.editing) [self priorityTapped];
    [self.tableView reloadData];
    [self updateNavigationItems];
    if (self.segments.selectedSegmentIndex == 1 && !self.remoteMods && !self.loadingRemote) [self loadRemote];
}

- (void)refreshRemote:(UIRefreshControl *)refresh {
    if (self.segments.selectedSegmentIndex == 1) [self loadRemote];
    else [refresh endRefreshing];
}

- (NSArray<NMLRemoteModification *> *)displayedRemoteMods {
    return self.visibleRemoteMods ?: self.remoteMods ?: @[];
}

- (void)applyCategoryFilter {
    if (!self.selectedCategory.length) {
        self.visibleRemoteMods = self.remoteMods;
    } else {
        NSString *category = self.selectedCategory;
        self.visibleRemoteMods = [self.remoteMods filteredArrayUsingPredicate:
            [NSPredicate predicateWithBlock:^BOOL(NMLRemoteModification *mod, NSDictionary *bindings) {
                return [mod.categories containsObject:category];
            }]];
    }
    if (NMLModManager.sharedManager.sortLibraryByPopularity && self.visibleRemoteMods.count) {
        self.visibleRemoteMods = [self.visibleRemoteMods sortedArrayUsingComparator:^NSComparisonResult(NMLRemoteModification *a, NMLRemoteModification *b) {
            if (a.downloads != b.downloads) return a.downloads > b.downloads ? NSOrderedAscending : NSOrderedDescending;
            return [a.title localizedCaseInsensitiveCompare:b.title];
        }];
    }
}

- (void)updateNavigationItems {
    NSMutableArray<UIBarButtonItem *> *items = [NSMutableArray arrayWithObjects:self.settingsButton, self.addButton, nil];
    if (NMLLoggingEnabled()) {
        self.logsButton.accessibilityLabel = NMLText(@"Logs");
        [items addObject:self.logsButton];
    }
    if (self.segments.selectedSegmentIndex == 1 && self.remoteCategories.count) {
        NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
        __weak NMLMenuViewController *weakSelf = self;
        UIAction *all = [UIAction actionWithTitle:NMLText(@"All") image:nil identifier:nil handler:^(__unused UIAction *action) {
            weakSelf.selectedCategory = nil;
            [weakSelf applyCategoryFilter];
            [weakSelf updateNavigationItems];
            [weakSelf.tableView reloadData];
        }];
        all.state = self.selectedCategory.length ? UIMenuElementStateOff : UIMenuElementStateOn;
        [actions addObject:all];
        NSArray<NSString *> *keys = [self.remoteCategories.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            return [self.remoteCategories[a] localizedCaseInsensitiveCompare:self.remoteCategories[b]];
        }];
        for (NSString *key in keys) {
            UIAction *action = [UIAction actionWithTitle:self.remoteCategories[key] image:nil identifier:nil handler:^(__unused UIAction *selectedAction) {
                weakSelf.selectedCategory = key;
                [weakSelf applyCategoryFilter];
                [weakSelf updateNavigationItems];
                [weakSelf.tableView reloadData];
            }];
            action.state = [self.selectedCategory isEqualToString:key] ? UIMenuElementStateOn : UIMenuElementStateOff;
            [actions addObject:action];
        }
        self.categoryButton.menu = [UIMenu menuWithTitle:NMLText(@"Library") children:actions];
        self.categoryButton.accessibilityLabel = self.selectedCategory.length ? self.remoteCategories[self.selectedCategory] : NMLText(@"All");
        [items addObject:self.categoryButton];
    }
    if (self.segments.selectedSegmentIndex == 0 && NMLModManager.sharedManager.modifications.count > 1 && !self.tableView.editing) {
        [items addObject:self.priorityButton];
    }
    if (self.tableView.editing) [items removeAllObjects];
    self.navigationItem.leftBarButtonItems = items;
}

- (void)loadRemote {
    if (self.loadingRemote) return;
    NSUInteger generation = ++self.remoteRequestGeneration;
    self.loadingRemote = YES;
    self.remoteError = nil;
    [self.tableView reloadData];
    [[NMLModManager sharedManager] fetchRemoteLibraryWithCompletion:^(NSArray<NMLRemoteModification *> *mods, NSDictionary<NSString *,NSString *> *categories, NSError *error) {
        if (generation != self.remoteRequestGeneration) return;
        self.loadingRemote = NO;
        self.remoteMods = mods;
        self.remoteCategories = categories;
        [self applyCategoryFilter];
        self.remoteError = error;
        [self.refreshControl endRefreshing];
        [self updateNavigationItems];
        [self.tableView reloadData];
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return tableView.editing ? NMLText(@"Drag mods to set priority. The top mod wins when mods change the same value.") : nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.segments.selectedSegmentIndex == 0) return MAX((NSInteger)1, (NSInteger)NMLModManager.sharedManager.modifications.count);
    NSArray *mods = [self displayedRemoteMods];
    if (self.loadingRemote || self.remoteError || !mods.count) return 1;
    return mods.count;
}

- (UITableViewCell *)placeholderCell:(NSString *)text {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.textLabel.text = text;
    cell.textLabel.textAlignment = NSTextAlignmentCenter;
    cell.textLabel.numberOfLines = 0;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (BOOL)isInstalledPlaceholder {
    return self.segments.selectedSegmentIndex == 0 && NMLModManager.sharedManager.modifications.count == 0;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if ([self isInstalledPlaceholder]) return [self placeholderCell:NMLText(@"You have not installed any modifications.")];
    if (self.segments.selectedSegmentIndex == 1 && (self.loadingRemote || self.remoteError || ![self displayedRemoteMods].count)) {
        if (self.loadingRemote) return [self placeholderCell:NMLText(@"Loading library...")];
        if (self.remoteError) return [self placeholderCell:NMLFormat(@"Could not load the library.\n%@\nTap to retry.", self.remoteError.localizedDescription)];
        return [self placeholderCell:NMLText(@"No modifications found.")];
    }

    NMLModCell *cell = [tableView dequeueReusableCellWithIdentifier:@"mod" forIndexPath:indexPath];
    NMLModification *mod = self.segments.selectedSegmentIndex == 0
        ? NMLModManager.sharedManager.modifications[indexPath.row] : [self displayedRemoteMods][indexPath.row];
    if (!mod.icon && [mod isKindOfClass:NMLRemoteModification.class]) {
        NSURL *iconURL = ((NMLRemoteModification *)mod).iconURL;
        if (iconURL) mod.icon = [NMLRemoteIconCache() objectForKey:iconURL];
    }
    BOOL isExpanded = [self.expandedModIdentifiers containsObject:mod.identifier];
    if (self.segments.selectedSegmentIndex == 0) {
        if (tableView.editing) {
            cell.accessoryView = nil;
            cell.accessoryType = UITableViewCellAccessoryNone;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else {
            NMLModificationToggle *toggle = [NMLModificationToggle new];
            toggle.modification = mod;
            toggle.on = mod.enabled;
            [toggle addTarget:self action:@selector(modChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
        }
    } else {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (!mod.icon) [self loadIconForRemoteModification:(NMLRemoteModification *)mod];
    }
    [cell configureWithModification:mod isExpanded:isExpanded];
    __weak NMLMenuViewController *weakSelf = self;
    __weak NMLModCell *weakCell = cell;
    cell.onToggleExpansion = ^{
        NMLMenuViewController *strongSelf = weakSelf;
        NMLModCell *strongCell = weakCell;
        if (!strongSelf || !strongCell) return;
        if ([strongSelf.expandedModIdentifiers containsObject:mod.identifier]) {
            [strongSelf.expandedModIdentifiers removeObject:mod.identifier];
        } else {
            [strongSelf.expandedModIdentifiers addObject:mod.identifier];
        }
        BOOL nowExpanded = [strongSelf.expandedModIdentifiers containsObject:mod.identifier];
        [strongSelf.tableView performBatchUpdates:^{
            [strongCell configureWithModification:mod isExpanded:nowExpanded];
        } completion:nil];
    };
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canMoveRowAtIndexPath:(NSIndexPath *)indexPath {
    return tableView.editing && self.segments.selectedSegmentIndex == 0 && ![self isInstalledPlaceholder];
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView *)tableView shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)indexPath { return NO; }

- (void)tableView:(UITableView *)tableView moveRowAtIndexPath:(NSIndexPath *)source
       toIndexPath:(NSIndexPath *)destination {
    NSMutableArray<NMLModification *> *mods = [NMLModManager.sharedManager.modifications mutableCopy];
    NMLModification *moved = mods[source.row];
    [mods removeObjectAtIndex:source.row];
    [mods insertObject:moved atIndex:destination.row];
    self.suppressNextInstalledReload = YES;
    [NMLModManager.sharedManager setModificationPriorityOrder:[mods valueForKey:@"identifier"]];
}

- (void)loadIconForRemoteModification:(NMLRemoteModification *)mod {
    NSURL *url = mod.iconURL;
    if (!url || [self.loadingIconURLs containsObject:url]) return;
    UIImage *cached = [NMLRemoteIconCache() objectForKey:url];
    if (cached) {
        mod.icon = cached;
        return;
    }
    [self.loadingIconURLs addObject:url];
    [[NSURLSession.sharedSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        UIImage *image = !error && status >= 200 && status < 300 ? NMLIconImageFromData(data) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.loadingIconURLs removeObject:url];
            if (!image) return;
            [NMLRemoteIconCache() setObject:image forKey:url cost:NMLImageMemoryCost(image)];
            for (NMLRemoteModification *remoteMod in self.remoteMods) {
                if ([remoteMod.iconURL isEqual:url]) remoteMod.icon = image;
            }
            mod.icon = image;
            if (self.segments.selectedSegmentIndex == 1) {
                for (UITableViewCell *visibleCell in self.tableView.visibleCells) {
                    if ([visibleCell isKindOfClass:NMLModCell.class]) {
                        NMLModCell *cell = (NMLModCell *)visibleCell;
                        NMLModification *represented = cell.representedModification;
                        NSURL *representedURL = [represented isKindOfClass:NMLRemoteModification.class]
                            ? ((NMLRemoteModification *)represented).iconURL : nil;
                        if ([representedURL isEqual:url]) {
                            [UIView transitionWithView:cell.modIconView
                                              duration:0.2
                                               options:UIViewAnimationOptionTransitionCrossDissolve
                                            animations:^{
                                [cell.modIconView setModificationIcon:image];
                            } completion:nil];
                        }
                    }
                }
            }
        });
    }] resume];
}

- (void)tableView:(__unused UITableView *)tableView prefetchRowsAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths {
    if (self.segments.selectedSegmentIndex != 1 || self.loadingRemote || self.remoteError) return;
    NSArray<NMLRemoteModification *> *mods = [self displayedRemoteMods];
    for (NSIndexPath *indexPath in indexPaths) {
        if (indexPath.section == 0 && indexPath.row < (NSInteger)mods.count) {
            NMLRemoteModification *mod = mods[indexPath.row];
            if (!mod.icon) [self loadIconForRemoteModification:mod];
        }
    }
}

- (void)modChanged:(NMLModificationToggle *)sender {
    sender.modification.enabled = sender.on;
    self.suppressNextInstalledReload = YES;
    [[NMLModManager sharedManager] setModification:sender.modification enabled:sender.on];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self isInstalledPlaceholder]) return;
    if (self.segments.selectedSegmentIndex == 1 && self.remoteError) { [self loadRemote]; return; }
    if (self.segments.selectedSegmentIndex == 1 && ![self displayedRemoteMods].count) return;
    NMLModification *mod = self.segments.selectedSegmentIndex == 0
        ? NMLModManager.sharedManager.modifications[indexPath.row] : [self displayedRemoteMods][indexPath.row];
    NMLModDetailMode mode = self.segments.selectedSegmentIndex == 0 ? NMLModDetailModeInstalled : NMLModDetailModeRemote;
    [self.navigationController pushViewController:[[NMLModDetailViewController alloc] initWithModification:mod mode:mode archiveURL:nil]
                                          animated:YES];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
 trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.segments.selectedSegmentIndex != 0 || [self isInstalledPlaceholder]) return nil;
    NMLModification *mod = NMLModManager.sharedManager.modifications[indexPath.row];
    UIContextualAction *remove = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:NMLText(@"Uninstall")
        handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:NMLText(@"Uninstall modification?")
                message:mod.title preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Cancel") style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) { completionHandler(NO); }]];
            [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Uninstall") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
                NSError *error = nil;
                BOOL ok = [[NMLModManager sharedManager] removeModification:mod error:&error];
                if (error) NMLShowMessage(self, NMLText(@"Could not uninstall modification"), error.localizedDescription);
                completionHandler(ok);
            }]];
            [self presentViewController:alert animated:YES completion:nil];
        }];
    return [UISwipeActionsConfiguration configurationWithActions:@[remove]];
}

- (void)importTapped {
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeData, UTTypeArchive] asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    [self openLocalArchiveAtURL:url removeAfterInstall:NO];
}

- (void)openLocalArchiveAtURL:(NSURL *)url removeAfterInstall:(BOOL)removeAfterInstall {
    UIProgressView *progressBar = nil;
    UIAlertController *progress = NMLProgressAlert(NMLText(@"Opening modification"),
        NMLText(@"Reading metadata..."), &progressBar);
    [progressBar setProgress:0.15 animated:NO];
    [self presentViewController:progress animated:YES completion:^{
        [progressBar setProgress:0.75 animated:YES];
    }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL scoped = [url startAccessingSecurityScopedResource];
        NSError *error = nil;
        NMLModification *preview = [[NMLModManager sharedManager] previewArchiveAtURL:url error:&error];
        if (scoped) [url stopAccessingSecurityScopedResource];
        dispatch_async(dispatch_get_main_queue(), ^{
            [progressBar setProgress:1.0 animated:YES];
            [progress dismissViewControllerAnimated:YES completion:^{
                if (!preview || error) {
                    NMLShowMessage(self, NMLText(@"Could not open modification"), error.localizedDescription ?: NMLText(@"Unknown error"));
                    return;
                }
                NMLModDetailViewController *details = [[NMLModDetailViewController alloc]
                    initWithModification:preview mode:NMLModDetailModeLocalArchive archiveURL:url];
                details.removeArchiveAfterInstall = removeAfterInstall;
                [self.navigationController pushViewController:details animated:YES];
            }];
        });
    });
}

@end

@interface NMLBlockingNavigationController : UINavigationController
@property(nonatomic, strong) UIView *inputBlocker;
@end

@implementation NMLBlockingNavigationController

- (BOOL)shouldAutorotate {
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;
}

- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    return UIInterfaceOrientationLandscapeRight;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (@available(iOS 16.0, *)) {
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
        UIWindowScene *scene = self.view.window.windowScene;
        if (scene) {
            UIWindowSceneGeometryPreferencesIOS *preferences =
                [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscape];
            [scene requestGeometryUpdateWithPreferences:preferences errorHandler:^(NSError *error) {
                NMLLog(@"ERROR requesting landscape mod-loader geometry: %@", error);
            }];
        }
    }
    UIView *container = self.presentationController.containerView;
    if (container.superview && self.inputBlocker.superview == container.superview) {
        [container.superview insertSubview:self.inputBlocker belowSubview:container];
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (!self.presentingViewController || self.isBeingDismissed) {
        [self.inputBlocker removeFromSuperview];
        self.inputBlocker = nil;
    }
}

- (void)dealloc {
    [self.inputBlocker removeFromSuperview];
}

@end

static void NMLPresentModLoaderWithCompletion(void (^completion)(NMLMenuViewController *menu), NSUInteger attemptsLeft) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = NMLKeyWindow();
        UIViewController *presenter = NMLTopController(window.rootViewController);
        if (!presenter || !window) {
            if (attemptsLeft) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                    NMLPresentModLoaderWithCompletion(completion, attemptsLeft - 1);
                });
            }
            return;
        }
        UINavigationController *existingNavigation = [presenter isKindOfClass:UINavigationController.class]
            ? (UINavigationController *)presenter : presenter.navigationController;
        NMLMenuViewController *existingMenu = [existingNavigation.viewControllers.firstObject isKindOfClass:NMLMenuViewController.class]
            ? (NMLMenuViewController *)existingNavigation.viewControllers.firstObject : nil;
        if ([presenter isKindOfClass:NMLMenuViewController.class]) existingMenu = (NMLMenuViewController *)presenter;
        if (existingMenu) {
            if (completion) completion(existingMenu);
            return;
        }
        NMLMenuViewController *menu = [[NMLMenuViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
        NMLBlockingNavigationController *navigation = [[NMLBlockingNavigationController alloc] initWithRootViewController:menu];
        UIView *blocker = [[UIView alloc] initWithFrame:window.bounds];
        blocker.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        blocker.backgroundColor = UIColor.clearColor;
        blocker.userInteractionEnabled = YES;
        blocker.accessibilityViewIsModal = YES;
        [window addSubview:blocker];
        navigation.inputBlocker = blocker;
        navigation.modalPresentationStyle = UIModalPresentationFormSheet;
        navigation.modalInPresentation = YES;
        navigation.preferredContentSize = CGSizeMake(760, 620);
        [presenter presentViewController:navigation animated:YES completion:^{
            NMLLog(@"Mod loader presented as an animated modal sheet");
            if (completion) completion(menu);
        }];
        UIView *container = navigation.presentationController.containerView;
        if (container.superview && blocker.superview == container.superview) {
            [container.superview insertSubview:blocker belowSubview:container];
        }
    });
}

void NMLPresentModLoader(void) {
    NMLPresentModLoaderWithCompletion(nil, 40);
}

static NSMutableSet<NSString *> *NMLCompletedIncomingURLKeys(void) {
    static NSMutableSet<NSString *> *keys;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ keys = [NSMutableSet set]; });
    return keys;
}

static BOOL NMLSetContainsSynchronized(NSMutableSet<NSString *> *set, NSString *key) {
    @synchronized (set) { return [set containsObject:key]; }
}

static BOOL NMLSetAddIfMissing(NSMutableSet<NSString *> *set, NSString *key) {
    @synchronized (set) {
        if ([set containsObject:key]) return NO;
        [set addObject:key];
        return YES;
    }
}

static void NMLRemoveIncomingKeyLater(NSMutableSet<NSString *> *set, NSString *key) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @synchronized (set) { [set removeObject:key]; }
    });
}

static NSURL *NMLCopyIncomingModURL(NSURL *sourceURL, NSError **resultError) {
    BOOL scoped = [sourceURL startAccessingSecurityScopedResource];
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSURL *incomingDirectory = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
        URLByAppendingPathComponent:@"NullsModLoaderIncoming" isDirectory:YES];
    NSURL *archiveDirectory = [incomingDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    __block NSError *copyError = nil;
    __block NSURL *copiedURL = nil;
    NSError *directoryError = nil;
    if ([fileManager createDirectoryAtURL:archiveDirectory withIntermediateDirectories:YES attributes:nil error:&directoryError]) {
        NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
        NSError *coordinatorError = nil;
        [coordinator coordinateReadingItemAtURL:sourceURL options:NSFileCoordinatorReadingWithoutChanges
                                          error:&coordinatorError byAccessor:^(NSURL *coordinatedURL) {
            NSString *name = coordinatedURL.lastPathComponent.length
                ? coordinatedURL.lastPathComponent : sourceURL.lastPathComponent;
            if (!name.length) name = @"Modification.NullsBrawlAssets";
            NSURL *destination = [archiveDirectory URLByAppendingPathComponent:name];
            NSError *localError = nil;
            if ([fileManager copyItemAtURL:coordinatedURL toURL:destination error:&localError]) copiedURL = destination;
            else copyError = localError;
        }];
        if (!copyError) copyError = coordinatorError;
    } else copyError = directoryError;
    if (scoped) [sourceURL stopAccessingSecurityScopedResource];
    if (!copiedURL) [fileManager removeItemAtURL:archiveDirectory error:nil];
    NSError *finalError = copiedURL ? nil : (copyError ?: [NSError errorWithDomain:NSCocoaErrorDomain
        code:NSFileReadNoPermissionError
        userInfo:@{NSLocalizedDescriptionKey: NMLText(@"The shared modification is not accessible yet.")}]);
    if (resultError) *resultError = finalError;
    return copiedURL;
}

static void NMLFinishIncomingCapture(NSURL *copiedURL, NSString *sourceKey) {
    NSMutableSet<NSString *> *completed = NMLCompletedIncomingURLKeys();
    if (!NMLSetAddIfMissing(completed, sourceKey)) {
        [NSFileManager.defaultManager removeItemAtURL:copiedURL.URLByDeletingLastPathComponent error:nil];
        return;
    }
    NMLRemoveIncomingKeyLater(completed, sourceKey);
    NMLLog(@"Captured incoming modification: %@", copiedURL.lastPathComponent);
    NMLPresentModLoaderWithCompletion(^(NMLMenuViewController *menu) {
        [menu openLocalArchiveAtURL:copiedURL removeAfterInstall:YES];
    }, 40);
}

BOOL NMLHandleIncomingModURL(NSURL *url) {
    if (!url.isFileURL) return NO;
    NSString *extension = url.pathExtension.lowercaseString;
    if (![@[@"nullsbrawlassets", @"zip"] containsObject:extension]) return NO;

    NSString *sourceKey = url.path.stringByStandardizingPath ?: url.absoluteURL.absoluteString;
    if (NMLSetContainsSynchronized(NMLCompletedIncomingURLKeys(), sourceKey)) return YES;

    NSURL *sourceURL = [url copy];
    NSError *error = nil;
    NSURL *copiedURL = NMLCopyIncomingModURL(sourceURL, &error);
    if (copiedURL) {
        NMLFinishIncomingCapture(copiedURL, sourceKey);
    } else {
        NMLLog(@"ERROR copying incoming modification %@: %@", sourceURL.lastPathComponent,
            error.localizedDescription ?: @"unknown error");
        NMLPresentModLoaderWithCompletion(^(NMLMenuViewController *menu) {
            if (!NMLSetContainsSynchronized(NMLCompletedIncomingURLKeys(), sourceKey)) {
                NMLShowMessage(menu, NMLText(@"Could not open modification"),
                    error.localizedDescription ?: NMLText(@"Unknown error"));
            }
        }, 40);
    }
    return YES;
}