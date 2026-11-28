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
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <QuartzCore/QuartzCore.h>
#import <copyfile.h>
#import <errno.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

typedef void (^NMLMenuAction)(NMLMenuViewController * _Nullable);
static void NMLPresentModLoaderWithCompletion(NMLMenuAction action);
NSNotificationName const NMLRemoteLibraryDidLoadNotification = @"nml.notification.remoteLibraryDidLoad";

static const CGFloat NMLSearchButtonWidth = 36;
static const CGFloat NMLSearchHeight = 32;
static const CGFloat NMLSearchFieldMaxWidth = 154;

@interface UITableView (NMLReorderAutoscroll)
- (void)_autoscrollForReordering:(id)sender;
@end

@interface NMLReorderTouchTracker : UIGestureRecognizer
@property(nonatomic) BOOL trackingTouch;
@property(nonatomic) CGFloat initialY;
@property(nonatomic) CGFloat currentY;
@property(nonatomic) CGFloat maxDeltaY;
@end

@implementation NMLReorderTouchTracker

- (instancetype)initWithTarget:(id)target action:(SEL)action {
    self = [super initWithTarget:target action:action];
    if (!self) return nil;
    self.cancelsTouchesInView = NO;
    self.delaysTouchesBegan = NO;
    self.delaysTouchesEnded = NO;
    return self;
}

- (BOOL)canPreventGestureRecognizer:(__unused UIGestureRecognizer *)preventedGestureRecognizer {
    return NO;
}

- (BOOL)canBePreventedByGestureRecognizer:(__unused UIGestureRecognizer *)preventingGestureRecognizer {
    return NO;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    UITouch *touch = touches.anyObject;
    UIView *host = self.view.superview;
    if (!touch || !host) return;
    CGFloat y = [touch locationInView:host].y;
    self.trackingTouch = YES;
    self.initialY = y;
    self.currentY = y;
    self.maxDeltaY = 0.0;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];
    UITouch *touch = touches.anyObject;
    UIView *host = self.view.superview;
    if (!touch || !host || !self.trackingTouch) return;
    CGFloat y = [touch locationInView:host].y;
    self.currentY = y;
    self.maxDeltaY = MAX(self.maxDeltaY, fabs(y - self.initialY));
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    self.trackingTouch = NO;
    self.maxDeltaY = 0.0;
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    self.trackingTouch = NO;
    self.maxDeltaY = 0.0;
}

- (void)reset {
    [super reset];
    self.trackingTouch = NO;
    self.maxDeltaY = 0.0;
}

@end

@interface NMLMenuTableView : UITableView
@property(nonatomic, strong) NMLReorderTouchTracker *reorderTouchTracker;
@end

@implementation NMLMenuTableView

- (instancetype)initWithFrame:(CGRect)frame style:(UITableViewStyle)style {
    self = [super initWithFrame:frame style:style];
    if (!self) return nil;
    _reorderTouchTracker = [[NMLReorderTouchTracker alloc] initWithTarget:nil action:nil];
    [self addGestureRecognizer:_reorderTouchTracker];
    return self;
}

- (BOOL)nml_shouldAllowReorderAutoscroll {
    if (!self.superview || !self.reorderTouchTracker.trackingTouch) return NO;
    if (self.reorderTouchTracker.maxDeltaY < 8.0) return NO;
    CGRect visible = UIEdgeInsetsInsetRect(self.frame, self.adjustedContentInset);
    CGFloat y = self.reorderTouchTracker.currentY;
    CGFloat edgeZone = MIN(26.0, CGRectGetHeight(visible) * 0.12);
    BOOL nearTop = (y < CGRectGetMinY(visible) + edgeZone) && (y < self.reorderTouchTracker.initialY - 6.0);
    BOOL nearBottom = (y > CGRectGetMaxY(visible) - edgeZone) && (y > self.reorderTouchTracker.initialY + 6.0);
    return nearTop || nearBottom;
}

- (void)_autoscrollForReordering:(id)sender {
    if (![self nml_shouldAllowReorderAutoscroll]) return;
    if ([UITableView instancesRespondToSelector:@selector(_autoscrollForReordering:)]) {
        [super _autoscrollForReordering:sender];
    }
}

@end

@interface NMLCompactSegmentedControl : UISegmentedControl
@end

@implementation NMLCompactSegmentedControl

- (CGSize)nml_clampedSize:(CGSize)size {
    if (@available(iOS 26.0, *)) {
        if (size.height > 44.0) {
            size.height = 44.0;
        }
    }
    return size;
}

- (void)setBounds:(CGRect)bounds {
    if (@available(iOS 26.0, *)) {
        if (bounds.size.height > 44.0) {
            bounds.size.height = 44.0;
        }
    }
    [super setBounds:bounds];
}

- (void)setFrame:(CGRect)frame {
    if (@available(iOS 26.0, *)) {
        if (frame.size.height > 44.0) {
            CGFloat diff = frame.size.height - 44.0;
            frame.origin.y += diff * 0.5;
            frame.size.height = 44.0;
        }
    }
    [super setFrame:frame];
}

- (CGSize)intrinsicContentSize {
    return [self nml_clampedSize:[super intrinsicContentSize]];
}

- (CGSize)sizeThatFits:(CGSize)size {
    return [self nml_clampedSize:[super sizeThatFits:size]];
}

@end

@interface NMLMenuViewController () <UIDocumentPickerDelegate, UITableViewDataSourcePrefetching, UITextFieldDelegate, UINavigationControllerDelegate>
@property(nonatomic, strong) UISegmentedControl *segments;
@property(nonatomic, strong) NSArray<NMLRemoteModification *> *remoteMods;
@property(nonatomic, strong) NSArray<NMLRemoteModification *> *visibleRemoteMods;
@property(nonatomic, strong) NSDictionary<NSString *, NSString *> *remoteCategories;
@property(nonatomic, copy) NSString *selectedCategory;
@property(nonatomic, strong) NSError *remoteError;
@property(nonatomic, strong) NSMutableSet<NSURL *> *loadingIconURLs;
@property(nonatomic, strong) UIBarButtonItem *doneButton;
@property(nonatomic, strong) UIBarButtonItem *applyButton;
@property(nonatomic, strong) UIBarButtonItem *priorityDoneButton;
@property(nonatomic) NSUInteger searchPlatterFadeGeneration;
@property(nonatomic, weak) UIView *fadedSearchPlatter;
@property(nonatomic, weak) UIView *fadedLeadingPlatter;
@property(nonatomic) NSUInteger leadingPlatterFadeGeneration;
@property(nonatomic, strong) UIBarButtonItem *searchItem;
@property(nonatomic, strong) UIButton *searchButton;
@property(nonatomic, strong) UISearchTextField *searchField;
@property(nonatomic, strong) NSLayoutConstraint *searchItemWidth;
@property(nonatomic, strong) NSLayoutConstraint *searchFieldWidth;
@property(nonatomic) BOOL searchOpen;
@property(nonatomic) BOOL restoringSearchButtons;
@property(nonatomic) BOOL reopenAfterSearchClose;
@property(nonatomic, strong) UIBarButtonItem *settingsButton;
@property(nonatomic, strong) UIBarButtonItem *addButton;
@property(nonatomic, strong) UIBarButtonItem *logsButton;
@property(nonatomic, strong) UIBarButtonItem *categoryButton;
@property(nonatomic, strong) UIBarButtonItem *priorityButton;
@property(nonatomic, strong) UIView *priorityFooterView;
@property(nonatomic, strong) UILabel *priorityFooterLabel;
@property(nonatomic, strong) NSLayoutConstraint *priorityFooterTopConstraint;
@property(nonatomic, strong) NSLayoutConstraint *priorityFooterBottomConstraint;
@property(nonatomic) BOOL loadingRemote;
@property(nonatomic) BOOL preparingReload;
@property(nonatomic, strong) NSMutableArray<NMLModification *> *installedMods;
@property(nonatomic, copy, nullable) NSArray<NSString *> *renderedInstalledModIDs;
@property(nonatomic) BOOL renderedInstalledPlaceholder;
@property(nonatomic) BOOL localMutationInFlight;
@property(nonatomic) NSUInteger localMutationGeneration;
@property(nonatomic) NSUInteger remoteRequestGeneration;
@property(nonatomic, strong) NSMutableSet<NSString *> *expandedModIdentifiers;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *rowHeightCache;
- (void)openLocalArchiveAtURL:(NSURL *)url removeAfterInstall:(BOOL)removeAfterInstall onComplete:(nullable dispatch_block_t)onComplete;
@end

static UIView *NMLNavigationBarPlatterContaining(UIView *view, UIView *bar);

@implementation NMLMenuViewController

- (void)loadView {
    NMLMenuTableView *tableView = [[NMLMenuTableView alloc] initWithFrame:UIScreen.mainScreen.bounds
                                                                    style:UITableViewStyleInsetGrouped];
    tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tableView.delegate = self;
    tableView.dataSource = self;
    self.tableView = tableView;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.backButtonDisplayMode = UINavigationItemBackButtonDisplayModeMinimal;
    if (@available(iOS 26.0, *)) {
    } else {
        self.navigationItem.backButtonTitle = @"";
    }
    self.loadingIconURLs = [NSMutableSet set];
    self.expandedModIdentifiers = [NSMutableSet set];
    self.rowHeightCache = [NSMutableDictionary dictionary];
    self.installedMods = [NMLModManager.sharedManager.modifications mutableCopy] ?: [NSMutableArray array];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = NMLScaled(104);
    self.tableView.allowsSelectionDuringEditing = NO;
    [self.tableView registerClass:NMLModCell.class forCellReuseIdentifier:@"mod"];
    self.tableView.prefetchDataSource = self;
    self.segments = [[NMLCompactSegmentedControl alloc] initWithItems:@[NMLText(@"Installed"), NMLText(@"Library")]];
    self.segments.selectedSegmentIndex = 0;
    [self.segments addTarget:self action:@selector(segmentChanged) forControlEvents:UIControlEventValueChanged];
    [self.segments sizeToFit];
    self.navigationItem.titleView = self.segments;
    [self configureSearchItem];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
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
    self.doneButton = [[UIBarButtonItem alloc] initWithTitle:NMLText(@"Done") style:UIBarButtonItemStyleDone
        target:self action:@selector(doneTapped)];
    self.applyButton = [[UIBarButtonItem alloc] initWithTitle:NMLText(@"Apply") style:UIBarButtonItemStyleDone
        target:self action:@selector(doneTapped)];
    [self configurePriorityFooter];
    [self updatePriorityFooterAnimated:NO];
    [self updateNavigationItems];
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
    [self loadRemote];
    NMLLog(@"Mod loader menu opened");
}

- (void)configureSearchItem {
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, NMLSearchButtonWidth, NMLSearchHeight)];
    container.translatesAutoresizingMaskIntoConstraints = NO;
    container.clipsToBounds = YES;
    container.layer.cornerRadius = NMLSearchHeight / 2;

    self.searchButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.searchButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.searchButton setImage:[UIImage systemImageNamed:@"magnifyingglass"] forState:UIControlStateNormal];
    [self.searchButton addTarget:self action:@selector(openSearch) forControlEvents:UIControlEventTouchUpInside];
    self.searchButton.accessibilityLabel = NMLText(@"Search modifications");
    if (@available(iOS 26.0, *)) self.searchButton.tintColor = UIColor.labelColor;

    self.searchField = [UISearchTextField new];
    self.searchField.translatesAutoresizingMaskIntoConstraints = NO;
    self.searchField.font = [UIFont systemFontOfSize:NMLScaled(15)];
    self.searchField.delegate = self;
    self.searchField.returnKeyType = UIReturnKeySearch;
    self.searchField.clearButtonMode = UITextFieldViewModeNever;
    self.searchField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.searchField.placeholder = NMLText(@"Search");
    self.searchField.alpha = 0;
    self.searchField.userInteractionEnabled = NO;
    UIButton *close = [UIButton buttonWithType:UIButtonTypeClose];
    close.frame = CGRectMake(0, 0, NMLSearchHeight, NMLSearchHeight);
    [close addTarget:self action:@selector(closeSearch) forControlEvents:UIControlEventTouchUpInside];
    self.searchField.rightView = close;
    self.searchField.rightViewMode = UITextFieldViewModeAlways;
    [self.searchField addTarget:self action:@selector(searchTextChanged) forControlEvents:UIControlEventEditingChanged];

    [container addSubview:self.searchField];
    [container addSubview:self.searchButton];
    self.searchItemWidth = [container.widthAnchor constraintEqualToConstant:NMLSearchButtonWidth];
    self.searchFieldWidth = [self.searchField.widthAnchor constraintEqualToConstant:NMLSearchFieldMaxWidth];
    [NSLayoutConstraint activateConstraints:@[
        self.searchItemWidth,
        self.searchFieldWidth,
        [container.heightAnchor constraintEqualToConstant:NMLSearchHeight],
        [self.searchField.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [self.searchField.topAnchor constraintEqualToAnchor:container.topAnchor],
        [self.searchField.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
        [self.searchButton.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [self.searchButton.topAnchor constraintEqualToAnchor:container.topAnchor],
        [self.searchButton.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
        [self.searchButton.widthAnchor constraintEqualToConstant:NMLSearchButtonWidth]
    ]];
    self.searchItem = [[UIBarButtonItem alloc] initWithCustomView:container];
}

- (void)searchTextChanged {
    [self.tableView reloadData];
    [self updatePriorityFooterAnimated:NO];
}

- (void)configurePriorityFooter {
    UIView *footer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    footer.userInteractionEnabled = NO;
    footer.preservesSuperviewLayoutMargins = YES;
    UILabel *label = [UILabel new];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.numberOfLines = 0;
    label.font = [UIFont systemFontOfSize:NMLScaled(13)];
    label.textColor = UIColor.secondaryLabelColor;
    label.text = NMLText(@"Drag mods to set priority. The top mod wins when mods change the same value.");
    label.alpha = 0.0;
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [footer addSubview:label];
    UILayoutGuide *margins = footer.layoutMarginsGuide;
    NSLayoutConstraint *trailing = [label.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor];
    NSLayoutConstraint *top = [label.topAnchor constraintEqualToAnchor:footer.topAnchor constant:NMLScaled(6)];
    NSLayoutConstraint *bottom = [label.bottomAnchor constraintEqualToAnchor:footer.bottomAnchor constant:-NMLScaled(16)];
    trailing.priority = UILayoutPriorityRequired - 1;
    bottom.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        trailing,
        top,
        bottom
    ]];
    self.priorityFooterView = footer;
    self.priorityFooterLabel = label;
    self.priorityFooterTopConstraint = top;
    self.priorityFooterBottomConstraint = bottom;
    self.priorityFooterView.accessibilityElementsHidden = YES;
}

- (void)sizePriorityFooterToTableWidth {
    if (!self.priorityFooterView || !self.isViewLoaded) return;
    CGFloat width = CGRectGetWidth(self.tableView.bounds);
    if (width <= 0.0) return;
    CGRect frame = self.priorityFooterView.frame;
    if (fabs(frame.size.width - width) > 0.5) {
        frame.size.width = width;
        self.priorityFooterView.frame = frame;
    }
    [self.priorityFooterView setNeedsLayout];
    [self.priorityFooterView layoutIfNeeded];
    CGSize fitted = [self.priorityFooterView systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                                           withHorizontalFittingPriority:UILayoutPriorityRequired
                                                 verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGFloat height = ceil(fitted.height);
    if (fabs(frame.size.height - height) > 0.5) {
        frame.size.height = height;
        self.priorityFooterView.frame = frame;
        if (self.tableView.tableFooterView == self.priorityFooterView) {
            self.tableView.tableFooterView = self.priorityFooterView;
        }
    }
}

- (void)updatePriorityFooterAnimated:(BOOL)animated {
    if (!self.isViewLoaded || !self.priorityFooterView) return;
    BOOL shouldMount = self.segments.selectedSegmentIndex == 0 &&
        self.installedMods.count > 1 && ![self isInstalledPlaceholder];
    self.priorityFooterLabel.font = [UIFont systemFontOfSize:NMLScaled(13)];
    self.priorityFooterLabel.text = NMLText(@"Drag mods to set priority. The top mod wins when mods change the same value.");
    self.priorityFooterTopConstraint.constant = NMLScaled(6);
    self.priorityFooterBottomConstraint.constant = -NMLScaled(16);
    if (!shouldMount) {
        self.priorityFooterLabel.alpha = 0.0;
        self.priorityFooterView.accessibilityElementsHidden = YES;
        if (self.tableView.tableFooterView != nil) {
            self.tableView.tableFooterView = nil;
        }
        return;
    }
    [self sizePriorityFooterToTableWidth];
    if (self.tableView.tableFooterView != self.priorityFooterView) {
        self.tableView.tableFooterView = self.priorityFooterView;
    }
    BOOL editing = self.tableView.editing;
    self.priorityFooterView.accessibilityElementsHidden = !editing;
    CGFloat targetAlpha = editing ? 1.0 : 0.0;
    if (animated && NMLShouldAnimateView(self.tableView)) {
        [UIView animateWithDuration:0.25 delay:0
                           options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState |
                                   UIViewAnimationOptionAllowUserInteraction
                        animations:^{
            self.priorityFooterLabel.alpha = targetAlpha;
        } completion:nil];
    } else {
        self.priorityFooterLabel.alpha = targetAlpha;
    }
}

- (BOOL)canNavigateFromMenu {
    UINavigationController *nav = self.navigationController;
    return nav != nil && nav.topViewController == self && nav.transitionCoordinator == nil &&
        !self.preparingReload && !self.presentedViewController;
}

- (void)restoreFadedLeadingPlatter {
    self.leadingPlatterFadeGeneration++;
    UIView *platter = self.fadedLeadingPlatter;
    self.fadedLeadingPlatter = nil;
    if (platter && platter.alpha != 1.0) {
        [UIView performWithoutAnimation:^{ platter.alpha = 1.0; }];
    }
}

- (void)navigationController:(UINavigationController *)navigationController
      willShowViewController:(UIViewController *)viewController
                    animated:(BOOL)animated {
    if (viewController == self) {
        [self restoreFadedLeadingPlatter];
        return;
    }
    if (@available(iOS 26.0, *)) {
        if (!animated || navigationController.topViewController == self) return;
        UINavigationBar *bar = navigationController.navigationBar;
        UIView *settingsView = nil;
        @try {
            settingsView = [self.settingsButton valueForKey:@"view"];
        } @catch (__unused NSException *exception) {
            settingsView = nil;
        }
        UIView *platter = NMLNavigationBarPlatterContaining(settingsView, bar);
        if (!platter) return;
        [self restoreFadedLeadingPlatter];
        NSUInteger generation = self.leadingPlatterFadeGeneration;
        self.fadedLeadingPlatter = platter;
        __weak NMLMenuViewController *weakSelf = self;
        __weak UIView *weakPlatter = platter;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.24 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NMLMenuViewController *strongSelf = weakSelf;
            UIView *strongPlatter = weakPlatter;
            if (!strongSelf || !strongPlatter || strongSelf.leadingPlatterFadeGeneration != generation ||
                strongSelf.fadedLeadingPlatter != strongPlatter || !strongPlatter.window ||
                strongSelf.navigationController.topViewController == strongSelf) return;
            [UIView animateWithDuration:0.12 delay:0
                                options:UIViewAnimationOptionCurveLinear | UIViewAnimationOptionBeginFromCurrentState |
                                        UIViewAnimationOptionAllowUserInteraction
                             animations:^{
                strongPlatter.alpha = 0.0;
            } completion:nil];
        });
        __weak UIView *weakSettingsView = settingsView;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NMLMenuViewController *strongSelf = weakSelf;
            UIView *strongPlatter = weakPlatter;
            if (!strongSelf || !strongPlatter || strongSelf.fadedLeadingPlatter != strongPlatter) return;
            UIView *strongSettingsView = weakSettingsView;
            if (!strongPlatter.window || !strongSettingsView || ![strongSettingsView isDescendantOfView:strongPlatter]) {
                [strongSelf restoreFadedLeadingPlatter];
            }
        });
        id<UIViewControllerTransitionCoordinator> coordinator = navigationController.transitionCoordinator;
        [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
            if (context.isCancelled) [weakSelf restoreFadedLeadingPlatter];
        }];
    }
}

- (void)navigationController:(UINavigationController *)navigationController
       didShowViewController:(UIViewController *)viewController
                    animated:(__unused BOOL)animated {
    if (viewController != self) return;
    [self restoreFadedLeadingPlatter];
    navigationController.interactivePopGestureRecognizer.enabled = YES;
    if (self.navigationItem.titleView != self.segments) {
        self.navigationItem.titleView = self.segments;
    }
    [self updateNavigationItemsAnimated:NO];
}

- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)priorityTapped {
    if (self.navigationController && (self.navigationController.topViewController != self ||
        self.navigationController.transitionCoordinator != nil || self.preparingReload)) return;
    BOOL editingPriority = !self.tableView.editing;
    if (editingPriority && (self.segments.selectedSegmentIndex != 0 ||
        self.installedMods.count <= 1 || [self isInstalledPlaceholder])) return;
    if (self.searchOpen || self.restoringSearchButtons) {
        [UIView performWithoutAnimation:^{
            [self closeSearch];
            self.restoringSearchButtons = NO;
            [self updateNavigationItemsAnimated:NO];
            [self.navigationController.navigationBar layoutIfNeeded];
        }];
    }
    [self.tableView setEditing:editingPriority animated:YES];
    self.segments.userInteractionEnabled = !editingPriority;
    CGFloat targetAlpha = editingPriority ? 0.45 : 1.0;
    if (NMLShouldAnimateView(self.navigationController.navigationBar)) {
        [UIView animateWithDuration:0.25 delay:0
                           options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState |
                                   UIViewAnimationOptionAllowUserInteraction
                        animations:^{
            self.segments.alpha = targetAlpha;
        } completion:nil];
    } else {
        self.segments.alpha = targetAlpha;
    }
    [self updateNavigationItems];
    [self updatePriorityFooterAnimated:YES];
}
- (void)doneTapped {
    if (self.preparingReload) return;
    [UIView performWithoutAnimation:^{
        if (self.tableView.editing) {
            [self.tableView setEditing:NO animated:NO];
        }
        self.segments.userInteractionEnabled = YES;
        self.segments.alpha = 1.0;
        [self closeSearch];
        self.restoringSearchButtons = NO;
        [self updatePriorityFooterAnimated:NO];
    }];
    NMLModManager *manager = NMLModManager.sharedManager;
    [manager waitForPendingReloads];
    BOOL startingGame = NMLGameStartIsDeferred();
    if (!startingGame && (NMLRunningWithoutMods() || [manager.resourceSelection isEqual:manager.appliedSelection])) {
        [self.navigationController dismissViewControllerAnimated:YES completion:nil];
        return;
    }
    __block NSError *error = nil;
    if (!startingGame && !NMLCanRequestGameReload(&error)) {
        NMLShowGameReloadError(self, error);
        return;
    }
    self.preparingReload = YES;
    self.segments.enabled = NO;
    self.tableView.userInteractionEnabled = NO;
    [self setLeadingButtonsEnabled:NO];
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spinner.color = UIColor.systemBlueColor;
    [spinner startAnimating];
    [self.navigationItem setRightBarButtonItems:@[[[UIBarButtonItem alloc] initWithCustomView:spinner]]
                                       animated:!self.restoringSearchButtons && NMLShouldAnimateView(self.viewIfLoaded)];
    NMLLog(@"Done tapped; preparing mod files while the loader remains visible");

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            @try {
                NMLModManager *manager = [NMLModManager sharedManager];
                [manager waitForPendingReloads];
                [manager preparePatchedResources];
                NSError *uiError = nil;
                if (![manager prepareManagedUIResources:&uiError]) {
                    error = uiError ?: [NSError errorWithDomain:NMLRestartErrorDomain code:22 userInfo:@{
                        NSLocalizedDescriptionKey: NMLText(@"Could not prepare modification UI files.")
                    }];
                }
            } @catch (NSException *exception) {
                error = [NSError errorWithDomain:NMLRestartErrorDomain code:8 userInfo:@{
                    NSLocalizedDescriptionKey: exception.reason ?: NMLText(@"Preparing modification resources raised an exception.")
                }];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            NSError *nativeError = error;
            if (!nativeError) {
                @try {
                    if (startingGame) {
                        NMLStartDeferredGame(&nativeError);
                    } else if (NMLPrepareNativeGameReload(&nativeError)) {
                        __block BOOL drainCompleted = NO;
                        __weak NMLMenuViewController *weakSelf = self;
                        BOOL drainStarted = NMLBeginGameReloadDrain(^{
                            if (drainCompleted) return;
                            drainCompleted = YES;
                            dispatch_block_t commitReload = ^{
                                NSError *commitError = nil;
                                @try {
                                    if (!NMLCommitGameReload(&commitError)) NMLCancelGameReload();
                                } @catch (NSException *exception) {
                                    NMLCancelGameReload();
                                    commitError = [NSError errorWithDomain:NMLRestartErrorDomain code:3 userInfo:@{
                                        NSLocalizedDescriptionKey: exception.reason ?: NMLText(@"The native game reload request raised an exception.")
                                    }];
                                }
                                if (commitError) {
                                    UIViewController *presenter = NMLTopController(NMLKeyWindow().rootViewController);
                                    if (presenter) NMLShowGameReloadError(presenter, commitError);
                                }
                            };
                            NMLMenuViewController *strongSelf = weakSelf;
                            UIViewController *presentedController = strongSelf.navigationController ?: strongSelf;
                            UIViewController *host = presentedController.presentingViewController;
                            if (host) {
                                [host dismissViewControllerAnimated:YES completion:commitReload];
                            } else {
                                commitReload();
                            }
                        }, &nativeError);
                        if (!drainStarted) {
                            NMLCancelGameReload();
                        } else {
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)),
                                           dispatch_get_main_queue(), ^{
                                if (drainCompleted) return;
                                drainCompleted = YES;
                                NMLLog(@"WARNING: game reload drain timed out after 10 seconds");
                                NMLCancelGameReload();
                                NSError *timeoutError = [NSError errorWithDomain:NMLRestartErrorDomain code:10 userInfo:@{
                                    NSLocalizedDescriptionKey: NMLText(@"The game did not respond to the reload request in time. Try restarting the game manually.")
                                }];
                                NMLMenuViewController *strongSelf = weakSelf;
                                if (strongSelf) {
                                    strongSelf.preparingReload = NO;
                                    [strongSelf updateNavigationItems];
                                    strongSelf.segments.enabled = YES;
                                    strongSelf.tableView.userInteractionEnabled = YES;
                                    [strongSelf setLeadingButtonsEnabled:YES];
                                    if (strongSelf.viewIfLoaded.window) {
                                        NMLShowGameReloadError(strongSelf, timeoutError);
                                        return;
                                    }
                                }
                                UIViewController *fallback = NMLTopController(NMLKeyWindow().rootViewController);
                                if (fallback) NMLShowGameReloadError(fallback, timeoutError);
                            });
                        }
                    }
                } @catch (NSException *exception) {
                    if (!startingGame) NMLCancelGameReload();
                    nativeError = [NSError errorWithDomain:NMLRestartErrorDomain code:3 userInfo:@{
                        NSLocalizedDescriptionKey: exception.reason ?: NMLText(@"Unknown error")
                    }];
                }
            }
            if (!nativeError) return;
            self.preparingReload = NO;
            [self updateNavigationItems];
            self.segments.enabled = YES;
            self.tableView.userInteractionEnabled = YES;
            [self setLeadingButtonsEnabled:YES];
            if (startingGame) {
                NMLShowMessage(self, NMLText(@"Could not start the game"), nativeError.localizedDescription);
            } else {
                NMLShowGameReloadError(self, nativeError);
            }
        });
    });
}
- (void)settingsTapped {
    if (![self canNavigateFromMenu]) return;
    [self.searchField resignFirstResponder];
    [self.navigationController pushViewController:[NMLSettingsViewController new] animated:YES];
}
- (void)logsTapped {
    if (![self canNavigateFromMenu]) return;
    [self.searchField resignFirstResponder];
    [self.navigationController pushViewController:[NMLLogsViewController new] animated:YES];
}
- (void)loggingSettingChanged { [self updateNavigationItems]; }
- (void)interfaceScaleChanged {
    [self.rowHeightCache removeAllObjects];
    self.searchField.font = [UIFont systemFontOfSize:NMLScaled(15)];
    self.tableView.estimatedRowHeight = NMLScaled(104);
    [self.tableView reloadData];
    [self updatePriorityFooterAnimated:NO];
}
- (void)languageChanged {
    [self.rowHeightCache removeAllObjects];
    self.searchField.placeholder = NMLText(@"Search");
    self.searchButton.accessibilityLabel = NMLText(@"Search modifications");
    self.doneButton.title = NMLText(@"Done");
    self.applyButton.title = NMLText(@"Apply");
    [self.segments setTitle:NMLText(@"Installed") forSegmentAtIndex:0];
    [self.segments setTitle:NMLText(@"Library") forSegmentAtIndex:1];
    [self.segments sizeToFit];
    self.selectedCategory = nil;
    self.remoteCategories = nil;
    self.remoteMods = nil;
    self.visibleRemoteMods = nil;
    self.remoteRequestGeneration++;
    self.loadingRemote = NO;
    self.localMutationInFlight = NO;
    self.localMutationGeneration++;
    [self updateNavigationItems];
    [self.tableView reloadData];
    [self updatePriorityFooterAnimated:NO];
    [NMLModManager.sharedManager requestReload];
    [self loadRemote];
}

- (void)bindExpansionHandlerForCell:(NMLModCell *)cell modification:(NMLModification *)mod {
    NSString *identifier = mod.identifier;
    __weak NMLMenuViewController *weakSelf = self;
    __weak NMLModCell *weakCell = cell;
    cell.onToggleExpansion = ^{
        NMLMenuViewController *strongSelf = weakSelf;
        NMLModCell *strongCell = weakCell;
        if (!strongSelf || !strongCell || !identifier.length) return;
        if ([strongSelf.expandedModIdentifiers containsObject:identifier]) {
            [strongSelf.expandedModIdentifiers removeObject:identifier];
        } else {
            [strongSelf.expandedModIdentifiers addObject:identifier];
        }
        BOOL nowExpanded = [strongSelf.expandedModIdentifiers containsObject:identifier];
        NSString *cacheKey = [NSString stringWithFormat:@"%ld:%@", (long)strongSelf.segments.selectedSegmentIndex, identifier];
        [strongSelf.rowHeightCache removeObjectForKey:cacheKey];
        NMLModification *current = strongCell.representedModification ?: mod;
        [strongSelf.tableView performBatchUpdates:^{
            [strongCell configureWithModification:current isExpanded:nowExpanded];
        } completion:nil];
    };
}

- (BOOL)refreshDisplayedInstalledCellsInPlaceIfMatching {
    if (self.segments.selectedSegmentIndex != 0) return NO;
    if ([self isInstalledPlaceholder] || self.renderedInstalledPlaceholder) return NO;
    NSArray<NMLModification *> *displayed = self.displayedInstalledMods;
    NSArray<NSString *> *desiredIDs = [displayed valueForKey:@"identifier"];
    if (!self.renderedInstalledModIDs || ![self.renderedInstalledModIDs isEqualToArray:desiredIDs]) return NO;
    if (!self.isViewLoaded || [self.tableView numberOfRowsInSection:0] != (NSInteger)displayed.count) return NO;

    BOOL heightChanged = NO;
    for (NSIndexPath *indexPath in self.tableView.indexPathsForVisibleRows) {
        if (indexPath.section != 0 || indexPath.row < 0 || indexPath.row >= (NSInteger)displayed.count) continue;
        UITableViewCell *rawCell = [self.tableView cellForRowAtIndexPath:indexPath];
        if (![rawCell isKindOfClass:NMLModCell.class]) return NO;
        NMLModCell *cell = (NMLModCell *)rawCell;
        NMLModification *mod = displayed[indexPath.row];
        CGFloat cellWidth = CGRectGetWidth(cell.bounds);
        CGFloat oldHeight = cellWidth > 0.0
            ? [cell systemLayoutSizeFittingSize:CGSizeMake(cellWidth, UILayoutFittingCompressedSize.height)
                  withHorizontalFittingPriority:UILayoutPriorityRequired
                        verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height
            : 0.0;
        BOOL isExpanded = mod.identifier.length && [self.expandedModIdentifiers containsObject:mod.identifier];
        [UIView performWithoutAnimation:^{
            if ([cell.accessoryView isKindOfClass:NMLModificationToggle.class]) {
                NMLModificationToggle *toggle = (NMLModificationToggle *)cell.accessoryView;
                toggle.modification = mod;
                if (toggle.on != mod.enabled) {
                    [toggle setOn:mod.enabled animated:NO];
                }
            }
            [cell configureWithModification:mod isExpanded:isExpanded];
            if (cellWidth > 0.0) [cell layoutIfNeeded];
        }];
        [self bindExpansionHandlerForCell:cell modification:mod];
        if (cellWidth > 0.0) {
            CGFloat newHeight = [cell systemLayoutSizeFittingSize:CGSizeMake(cellWidth, UILayoutFittingCompressedSize.height)
                                    withHorizontalFittingPriority:UILayoutPriorityRequired
                                          verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height;
            if (fabs(newHeight - oldHeight) > 0.5) heightChanged = YES;
        }
    }
    if (heightChanged) {
        [UIView performWithoutAnimation:^{
            [self.tableView beginUpdates];
            [self.tableView endUpdates];
        }];
    }
    return YES;
}

- (NSUInteger)beginLocalMutation {
    self.localMutationInFlight = YES;
    return ++self.localMutationGeneration;
}

- (void)waitForLocalMutationGeneration:(NSUInteger)generation {
    __weak NMLMenuViewController *weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [NMLModManager.sharedManager waitForPendingReloads];
        dispatch_async(dispatch_get_main_queue(), ^{
            NMLMenuViewController *strongSelf = weakSelf;
            if (!strongSelf || generation != strongSelf.localMutationGeneration) return;
            strongSelf.localMutationInFlight = NO;
            NSArray<NMLModification *> *managerMods = NMLModManager.sharedManager.modifications ?: @[];
            strongSelf.installedMods = [managerMods mutableCopy];
            if (strongSelf.tableView.editing && strongSelf.installedMods.count <= 1) {
                [strongSelf.tableView setEditing:NO animated:NO];
                strongSelf.segments.userInteractionEnabled = YES;
                strongSelf.segments.alpha = 1.0;
            }
            if (strongSelf.segments.selectedSegmentIndex == 0) {
                if (![strongSelf refreshDisplayedInstalledCellsInPlaceIfMatching]) {
                    [strongSelf reloadContentsAnimated];
                }
            }
            [strongSelf updatePriorityFooterAnimated:NO];
            [strongSelf updateNavigationItems];
        });
    });
}

- (void)managerReloaded {
    NSArray<NMLModification *> *managerMods = NMLModManager.sharedManager.modifications ?: @[];
    if (self.localMutationInFlight) {
        NSSet<NSString *> *localSet = [NSSet setWithArray:[self.installedMods valueForKey:@"identifier"]];
        NSSet<NSString *> *managerSet = [NSSet setWithArray:[managerMods valueForKey:@"identifier"]];
        if ([localSet isEqualToSet:managerSet]) {
            [self updateNavigationItems];
            return;
        }
        self.localMutationInFlight = NO;
        self.localMutationGeneration++;
    }
    self.installedMods = [managerMods mutableCopy];
    if (self.tableView.editing && self.installedMods.count <= 1) {
        [self.tableView setEditing:NO animated:NO];
        self.segments.userInteractionEnabled = YES;
        self.segments.alpha = 1.0;
    }
    if (self.segments.selectedSegmentIndex == 0) {
        if (![self refreshDisplayedInstalledCellsInPlaceIfMatching]) {
            [self reloadContentsAnimated];
        }
    } else {
        [self.tableView reloadData];
    }
    [self updatePriorityFooterAnimated:NO];
    [self updateNavigationItems];
}
- (void)libraryIndexChanged {
    self.remoteRequestGeneration++;
    self.loadingRemote = NO;
    self.remoteMods = nil;
    self.visibleRemoteMods = nil;
    self.remoteCategories = nil;
    self.selectedCategory = nil;
    self.remoteError = nil;
    [self loadRemote];
}

- (void)reloadContentsAnimated {
    if (self.searchOpen || self.tableView.editing ||
        self.navigationController.topViewController != self) {
        [self.tableView reloadData];
    } else {
        NMLCrossfadeView(self.tableView, ^{ [self.tableView reloadData]; });
    }
}

- (void)librarySortChanged {
    [self applyCategoryFilter];
    if (self.segments.selectedSegmentIndex == 1) [self reloadContentsAnimated];
}

- (void)segmentChanged {
    if (self.tableView.editing) [self priorityTapped];
    [self updateNavigationItems];
    if (self.segments.selectedSegmentIndex == 1 && !self.remoteMods && !self.loadingRemote) {
        [self loadRemote];
    } else {
        [self reloadContentsAnimated];
    }
    [self updatePriorityFooterAnimated:NO];
}

- (void)refreshRemote:(UIRefreshControl *)refresh {
    if (self.segments.selectedSegmentIndex == 1) [self loadRemote];
    else [refresh endRefreshing];
}

- (void)openSearch {
    if (self.searchOpen || self.preparingReload) return;
    if (self.navigationController && (self.navigationController.topViewController != self ||
        self.navigationController.transitionCoordinator != nil)) return;
    if (self.restoringSearchButtons) {
        self.reopenAfterSearchClose = YES;
        return;
    }
    self.searchField.text = nil;
    [self setSearchVisible:YES];
    [self.searchField becomeFirstResponder];
}

- (void)closeSearch {
    self.reopenAfterSearchClose = NO;
    if (!self.searchOpen) return;
    self.restoringSearchButtons = YES;
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        dispatch_async(dispatch_get_main_queue(), ^{
            self.restoringSearchButtons = NO;
            BOOL reopen = self.reopenAfterSearchClose;
            self.reopenAfterSearchClose = NO;
            if (reopen && self.searchButton.window && self.navigationController.visibleViewController == self &&
                !self.tableView.editing && !self.preparingReload && !self.presentedViewController) {
                [self openSearch];
            }
        });
    }];
    [self setSearchVisible:NO];
    [CATransaction commit];
    [self.searchField resignFirstResponder];
    if (self.searchField.text.length) [self reloadContentsAnimated];
    [self updatePriorityFooterAnimated:NO];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (textField.text.length) [textField resignFirstResponder];
    else [self closeSearch];
    return NO;
}

- (BOOL)shouldHideLeadingItemsForSearch {
    CGFloat barWidth = CGRectGetWidth(self.navigationController.navigationBar.bounds);
    if (barWidth <= 0.0) barWidth = self.view.safeAreaLayoutGuide.layoutFrame.size.width;
    if (barWidth <= 0.0) return YES;
    CGFloat titleWidth = CGRectGetWidth(self.segments.bounds);
    if (titleWidth <= 0.0) titleWidth = self.segments.intrinsicContentSize.width;
    NMLModManager *manager = NMLModManager.sharedManager;
    BOOL changed = !NMLRunningWithoutMods() && ![manager.resourceSelection isEqual:manager.appliedSelection];
    NSString *rightTitle = changed ? self.applyButton.title : self.doneButton.title;
    CGFloat textWidth = rightTitle.length
        ? [rightTitle sizeWithAttributes:@{NSFontAttributeName: [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold]}].width
        : 54.0;
    CGFloat rightButtonWidth = ceil(textWidth) + 32.0;
    CGFloat rightSideWidth = 28.0 + rightButtonWidth + 12.0 + NMLSearchFieldMaxWidth + 16.0;
    CGFloat centeredRightEdge = (barWidth + titleWidth) * 0.5;
    return centeredRightEdge > (barWidth - rightSideWidth);
}

- (void)updateSearchFieldWidth {
    CGFloat available = self.view.safeAreaLayoutGuide.layoutFrame.size.width;
    CGFloat titleWidth = CGRectGetWidth(self.segments.bounds);
    if (titleWidth <= 0.0) titleWidth = self.segments.intrinsicContentSize.width;
    CGFloat width = MIN(NMLSearchFieldMaxWidth, MAX(88.0, available - titleWidth - 96.0));
    if (self.searchItemWidth.constant == width) return;
    self.searchFieldWidth.constant = width;
    self.searchItemWidth.constant = width;
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    [self.rowHeightCache removeAllObjects];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.searchOpen) [self updateSearchFieldWidth];
    if (self.tableView.tableFooterView == self.priorityFooterView) {
        [self sizePriorityFooterToTableWidth];
    }
}

- (void)setSearchVisible:(BOOL)visible {
    UINavigationBar *bar = self.navigationController.navigationBar;
    BOOL animate = UIView.areAnimationsEnabled && NMLShouldAnimateView(bar) && self.navigationController.topViewController == self;
    [bar layoutIfNeeded];
    self.searchOpen = visible;
    self.searchButton.userInteractionEnabled = !visible;
    self.searchField.userInteractionEnabled = visible;
    if (visible) {
        [UIView performWithoutAnimation:^{
            [self updateNavigationItemsAnimated:NO];
            [bar layoutIfNeeded];
        }];
    } else {
        [self updateNavigationItemsAnimated:animate];
    }
    dispatch_block_t changes = ^{
        if (visible) [self updateSearchFieldWidth];
        else self.searchItemWidth.constant = NMLSearchButtonWidth;
        self.searchButton.alpha = visible ? 0 : 1;
        self.searchField.alpha = visible ? 1 : 0;
        [bar setNeedsLayout];
        [bar layoutIfNeeded];
    };
    if (animate) {
        [UIView animateWithDuration:0.25 delay:0
                           options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState |
                                   UIViewAnimationOptionAllowUserInteraction
                        animations:changes completion:nil];
    } else {
        [UIView performWithoutAnimation:changes];
    }
}

- (NSArray<NMLModification *> *)modsMatchingSearch:(NSArray<NMLModification *> *)mods {
    if (!self.searchOpen || self.tableView.editing) return mods;
    NSString *query = [self.searchField.text
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!query.length) return mods;
    return [mods filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NMLModification *mod, __unused NSDictionary *bindings) {
        return [mod.title localizedStandardContainsString:query];
    }]];
}

- (NSArray<NMLModification *> *)displayedInstalledMods {
    return [self modsMatchingSearch:self.installedMods ?: NMLModManager.sharedManager.modifications];
}

- (NSArray<NMLRemoteModification *> *)displayedRemoteMods {
    return (NSArray<NMLRemoteModification *> *)[self modsMatchingSearch:self.visibleRemoteMods ?: self.remoteMods ?: @[]];
}

- (NMLModification *)modificationAtIndexPath:(NSIndexPath *)indexPath {
    NSArray<NMLModification *> *mods = self.segments.selectedSegmentIndex == 0
        ? self.displayedInstalledMods : self.displayedRemoteMods;
    return indexPath.row < (NSInteger)mods.count ? mods[indexPath.row] : nil;
}

- (void)applyCategoryFilter {
    if (!self.selectedCategory.length) {
        self.visibleRemoteMods = self.remoteMods;
    } else {
        NSString *category = self.selectedCategory;
        self.visibleRemoteMods = [self.remoteMods filteredArrayUsingPredicate:
            [NSPredicate predicateWithBlock:^BOOL(NMLRemoteModification *mod, __unused NSDictionary *bindings) {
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
    [self updateNavigationItemsAnimated:NMLShouldAnimateView(self.viewIfLoaded) &&
        self.navigationController.topViewController == self && !self.transitionCoordinator];
}

- (void)setLeadingButtonsEnabled:(BOOL)enabled {
    for (UIBarButtonItem *item in self.navigationItem.leftBarButtonItems) item.enabled = enabled;
}

- (void)setLeadingItems:(NSArray<UIBarButtonItem *> *)items animated:(BOOL)animated {
    if ([self.navigationItem.leftBarButtonItems isEqualToArray:items]) return;
    [self.navigationItem setLeftBarButtonItems:items animated:animated];
}

static UIView *NMLNavigationBarPlatterContaining(UIView *view, UIView *bar) {
    if (!view || !bar) return nil;
    for (UIView *candidate = view.superview; candidate && candidate != bar; candidate = candidate.superview) {
        if ([NSStringFromClass(candidate.class) isEqualToString:@"_UINavigationBarPlatterView"]) return candidate;
    }
    return nil;
}

- (void)restoreFadedSearchPlatterWhenDetached:(UIView *)platter generation:(NSUInteger)generation attempt:(NSUInteger)attempt {
    __weak NMLMenuViewController *weakSelf = self;
    __weak UIView *weakPlatter = platter;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NMLMenuViewController *strongSelf = weakSelf;
        UIView *strongPlatter = weakPlatter;
        if (!strongSelf || !strongPlatter || strongSelf.fadedSearchPlatter != strongPlatter ||
            strongSelf.searchPlatterFadeGeneration != generation) return;
        BOOL stillHoldsSearch = strongPlatter.window && [strongSelf.searchItem.customView isDescendantOfView:strongPlatter];
        if (stillHoldsSearch && attempt < 10) {
            [strongSelf restoreFadedSearchPlatterWhenDetached:strongPlatter generation:generation attempt:attempt + 1];
            return;
        }
        strongSelf.fadedSearchPlatter = nil;
        [UIView performWithoutAnimation:^{ strongPlatter.alpha = 1.0; }];
    });
}

- (void)updateNavigationItemsAnimated:(BOOL)animate {
    if (self.preparingReload) return;
    NMLModManager *manager = NMLModManager.sharedManager;
    BOOL changed = !NMLRunningWithoutMods() && ![manager.resourceSelection isEqual:manager.appliedSelection];
    BOOL editing = self.tableView.editing;
    NSArray *rightItems = editing ? @[self.priorityDoneButton]
        : @[changed ? self.applyButton : self.doneButton, self.searchItem];
    NSArray *currentRightItems = self.navigationItem.rightBarButtonItems ?: @[];
    if (![currentRightItems isEqualToArray:rightItems]) {
        UIView *searchView = self.searchItem.customView;
        UINavigationBar *bar = self.navigationController.navigationBar;
        BOOL hadSearch = [currentRightItems containsObject:self.searchItem];
        BOOL hasSearch = [rightItems containsObject:self.searchItem];
        BOOL morphSearch = animate && bar && hadSearch != hasSearch;
        NSUInteger generation = ++self.searchPlatterFadeGeneration;
        UIView *previousPlatter = self.fadedSearchPlatter;
        if (previousPlatter) {
            self.fadedSearchPlatter = nil;
            [UIView performWithoutAnimation:^{ previousPlatter.alpha = 1.0; }];
        }
        UIView *currentPlatter = NMLNavigationBarPlatterContaining(searchView, bar);
        if (currentPlatter.hidden) currentPlatter.hidden = NO;
        UIView *outgoingPlatter = (morphSearch && hadSearch) ? NMLNavigationBarPlatterContaining(searchView, bar) : nil;
        [self.navigationItem setRightBarButtonItems:rightItems animated:animate];
        if (morphSearch && hasSearch) {
            __weak NMLMenuViewController *weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                NMLMenuViewController *strongSelf = weakSelf;
                if (!strongSelf || strongSelf.searchPlatterFadeGeneration != generation) return;
                UIView *incoming = NMLNavigationBarPlatterContaining(strongSelf.searchItem.customView,
                                                                     strongSelf.navigationController.navigationBar);
                if (!incoming) return;
                incoming.hidden = YES;
                __weak UIView *weakIncoming = incoming;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.16 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    weakIncoming.hidden = NO;
                });
            });
        }
        if (outgoingPlatter) {
            self.fadedSearchPlatter = outgoingPlatter;
            __weak NMLMenuViewController *weakSelf = self;
            __weak UIView *weakPlatter = outgoingPlatter;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.22 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                NMLMenuViewController *strongSelf = weakSelf;
                UIView *platter = weakPlatter;
                if (!strongSelf || !platter || strongSelf.fadedSearchPlatter != platter ||
                    strongSelf.searchPlatterFadeGeneration != generation) return;
                [UIView animateWithDuration:0.12 delay:0
                                    options:UIViewAnimationOptionCurveLinear | UIViewAnimationOptionBeginFromCurrentState |
                                            UIViewAnimationOptionAllowUserInteraction
                                 animations:^{
                    platter.alpha = 0.0;
                } completion:nil];
            });
            [self restoreFadedSearchPlatterWhenDetached:outgoingPlatter generation:generation attempt:0];
        }
    }
    if (editing || (self.searchOpen && [self shouldHideLeadingItemsForSearch])) {
        [self setLeadingItems:@[] animated:animate];
        return;
    }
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
            [weakSelf reloadContentsAnimated];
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
                [weakSelf reloadContentsAnimated];
            }];
            action.state = [self.selectedCategory isEqualToString:key] ? UIMenuElementStateOn : UIMenuElementStateOff;
            [actions addObject:action];
        }
        self.categoryButton.menu = [UIMenu menuWithTitle:NMLText(@"Library") children:actions];
        self.categoryButton.accessibilityLabel = self.selectedCategory.length ? self.remoteCategories[self.selectedCategory] : NMLText(@"All");
        [items addObject:self.categoryButton];
    }
    if (self.segments.selectedSegmentIndex == 0 && self.installedMods.count > 1) {
        [items addObject:self.priorityButton];
    }
    [self setLeadingItems:items animated:animate];
}

- (void)loadRemote {
    if (self.loadingRemote) return;
    NSUInteger generation = ++self.remoteRequestGeneration;
    self.loadingRemote = YES;
    self.remoteError = nil;
    if (self.segments.selectedSegmentIndex == 1 && !self.remoteMods) [self reloadContentsAnimated];
    [[NMLModManager sharedManager] fetchRemoteLibraryWithCompletion:^(NSArray<NMLRemoteModification *> *mods, NSDictionary<NSString *,NSString *> *categories, NSError *error) {
        if (generation != self.remoteRequestGeneration) return;
        self.loadingRemote = NO;
        self.remoteMods = mods;
        self.remoteCategories = categories;
        [self applyCategoryFilter];
        self.remoteError = error;
        [self.refreshControl endRefreshing];
        [self updateNavigationItems];
        if (!error) {
            [NSNotificationCenter.defaultCenter postNotificationName:NMLRemoteLibraryDidLoadNotification object:self];
        }
        if (self.segments.selectedSegmentIndex == 1) {
            [self reloadContentsAnimated];
        } else if (!error && self.installedMods.count > 0) {
            if (![self refreshDisplayedInstalledCellsInPlaceIfMatching]) {
                [self reloadContentsAnimated];
            }
        }
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }

- (void)tableView:(__unused UITableView *)tableView
  willDisplayCell:(UITableViewCell *)cell
forRowAtIndexPath:(NSIndexPath *)indexPath {
    NMLModification *mod = [self modificationAtIndexPath:indexPath];
    CGFloat height = CGRectGetHeight(cell.bounds);
    if (mod.identifier.length && height > 1.0) {
        NSString *key = [NSString stringWithFormat:@"%ld:%@", (long)self.segments.selectedSegmentIndex, mod.identifier];
        self.rowHeightCache[key] = @(height);
    }
}

- (CGFloat)tableView:(__unused UITableView *)tableView estimatedHeightForRowAtIndexPath:(NSIndexPath *)indexPath {
    NMLModification *mod = [self modificationAtIndexPath:indexPath];
    if (mod.identifier.length) {
        NSString *key = [NSString stringWithFormat:@"%ld:%@", (long)self.segments.selectedSegmentIndex, mod.identifier];
        NSNumber *cached = self.rowHeightCache[key];
        if (cached) return cached.doubleValue;
    }
    return NMLScaled(104);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.segments.selectedSegmentIndex == 0) {
        NSArray<NMLModification *> *displayed = self.displayedInstalledMods;
        self.renderedInstalledPlaceholder = displayed.count == 0;
        self.renderedInstalledModIDs = [displayed valueForKey:@"identifier"] ?: @[];
        return MAX((NSInteger)1, (NSInteger)displayed.count);
    }
    self.renderedInstalledPlaceholder = NO;
    self.renderedInstalledModIDs = nil;
    NSArray *mods = [self displayedRemoteMods];
    if ((self.loadingRemote && !self.remoteMods) || self.remoteError || !mods.count) return 1;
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
    return self.segments.selectedSegmentIndex == 0 && self.displayedInstalledMods.count == 0;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if ([self isInstalledPlaceholder]) {
        NSString *message = self.installedMods.count
            ? @"No modifications found." : @"You have not installed any modifications.";
        return [self placeholderCell:NMLText(message)];
    }
    if (self.segments.selectedSegmentIndex == 1 && ((self.loadingRemote && !self.remoteMods) || self.remoteError || ![self displayedRemoteMods].count)) {
        if (self.loadingRemote && !self.remoteMods) {
            UITableViewCell *cell = [self placeholderCell:NMLText(@"Loading library...")];
            UIActivityIndicatorView *activity = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [activity startAnimating];
            cell.accessoryView = activity;
            return cell;
        }
        if (self.remoteError) return [self placeholderCell:NMLFormat(@"Could not load the library.\n%@\nTap to retry.", self.remoteError.localizedDescription)];
        return [self placeholderCell:NMLText(@"No modifications found.")];
    }

    NMLModification *mod = [self modificationAtIndexPath:indexPath];
    if (!mod) return [self placeholderCell:NMLText(@"No modifications found.")];
    NMLModCell *cell = [tableView dequeueReusableCellWithIdentifier:@"mod" forIndexPath:indexPath];
    if (!mod.icon && [mod isKindOfClass:NMLRemoteModification.class]) {
        NSURL *iconURL = ((NMLRemoteModification *)mod).iconURL;
        if (iconURL) mod.icon = [NMLRemoteIconCache() objectForKey:iconURL];
    }
    BOOL isExpanded = [self.expandedModIdentifiers containsObject:mod.identifier];
    if (self.segments.selectedSegmentIndex == 0) {
        NMLModificationToggle *toggle = [cell.accessoryView isKindOfClass:NMLModificationToggle.class]
            ? (NMLModificationToggle *)cell.accessoryView : nil;
        if (!toggle) {
            toggle = [NMLModificationToggle new];
            [toggle addTarget:self action:@selector(modChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
        }
        toggle.modification = mod;
        if (toggle.on != mod.enabled) [toggle setOn:mod.enabled animated:NO];
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.editingAccessoryView = nil;
        cell.editingAccessoryType = UITableViewCellAccessoryNone;
        cell.showsReorderControl = tableView.editing && self.installedMods.count > 1;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    } else {
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.editingAccessoryView = nil;
        cell.editingAccessoryType = UITableViewCellAccessoryNone;
        cell.showsReorderControl = NO;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        if ([[NMLModManager.sharedManager installationActionForModification:mod] isEqualToString:@"Update"]) {
            UIButton *update = [UIButton buttonWithType:UIButtonTypeSystem];
            [update setTitle:NMLText(@"Update") forState:UIControlStateNormal];
            [update sizeToFit];
            __weak NMLMenuViewController *weakSelf = self;
            [update addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
                NMLMenuViewController *menu = weakSelf;
                if (!menu || ![menu canNavigateFromMenu]) return;
                [menu.searchField resignFirstResponder];
                NMLModDetailViewController *detail = [[NMLModDetailViewController alloc]
                    initWithModification:mod mode:NMLModDetailModeRemote archiveURL:nil];
                detail.startsCatalogUpdateOnAppearance = YES;
                [menu.navigationController pushViewController:detail animated:YES];
            }] forControlEvents:UIControlEventTouchUpInside];
            cell.accessoryView = update;
        }
        if (!mod.icon) [self loadIconForRemoteModification:(NMLRemoteModification *)mod];
    }
    [cell configureWithModification:mod isExpanded:isExpanded];
    [self bindExpansionHandlerForCell:cell modification:mod];
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canMoveRowAtIndexPath:(__unused NSIndexPath *)indexPath {
    return tableView.editing && self.segments.selectedSegmentIndex == 0 &&
        ![self isInstalledPlaceholder] && self.installedMods.count > 1;
}

- (UITableViewCellEditingStyle)tableView:(__unused UITableView *)tableView editingStyleForRowAtIndexPath:(__unused NSIndexPath *)indexPath {
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(__unused UITableView *)tableView shouldIndentWhileEditingRowAtIndexPath:(__unused NSIndexPath *)indexPath { return NO; }

- (void)tableView:(UITableView *)tableView moveRowAtIndexPath:(NSIndexPath *)source
       toIndexPath:(NSIndexPath *)destination {
    if (source.row < 0 || destination.row < 0 ||
        source.row >= (NSInteger)self.installedMods.count ||
        destination.row >= (NSInteger)self.installedMods.count) {
        [tableView reloadData];
        return;
    }
    NMLModification *moved = self.installedMods[source.row];
    [self.installedMods removeObjectAtIndex:source.row];
    [self.installedMods insertObject:moved atIndex:destination.row];
    if (self.segments.selectedSegmentIndex == 0) {
        self.renderedInstalledModIDs = [self.displayedInstalledMods valueForKey:@"identifier"] ?: @[];
    }
    NSUInteger generation = [self beginLocalMutation];
    [NMLModManager.sharedManager setModificationPriorityOrder:[self.installedMods valueForKey:@"identifier"]];
    [self waitForLocalMutationGeneration:generation];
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
                            NMLCrossfadeView(cell.modIconView, ^{ [cell.modIconView setModificationIcon:image]; });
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
    for (NMLModification *item in self.installedMods) {
        if ([item.identifier isEqualToString:sender.modification.identifier]) item.enabled = sender.on;
    }
    NSUInteger generation = [self beginLocalMutation];
    [[NMLModManager sharedManager] setModification:sender.modification enabled:sender.on];
    [self waitForLocalMutationGeneration:generation];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (![self canNavigateFromMenu] || tableView.editing) return;
    if ([self isInstalledPlaceholder]) return;
    if (self.segments.selectedSegmentIndex == 1 && self.remoteError) { [self loadRemote]; return; }
    if (self.segments.selectedSegmentIndex == 1 && ((self.loadingRemote && !self.remoteMods) || ![self displayedRemoteMods].count)) return;
    NMLModification *mod = [self modificationAtIndexPath:indexPath];
    if (!mod) return;
    NMLModDetailMode mode = self.segments.selectedSegmentIndex == 0 ? NMLModDetailModeInstalled : NMLModDetailModeRemote;
    [self.searchField resignFirstResponder];
    NMLModDetailViewController *details = [[NMLModDetailViewController alloc] initWithModification:mod mode:mode archiveURL:nil];
    [self.navigationController pushViewController:details animated:YES];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
 trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView.editing || self.segments.selectedSegmentIndex != 0 || [self isInstalledPlaceholder]) return nil;
    NMLModification *mod = [self modificationAtIndexPath:indexPath];
    if (!mod) return nil;
    __weak NMLMenuViewController *weakSelf = self;
    UIContextualAction *remove = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:NMLText(@"Uninstall")
        handler:^(__unused UIContextualAction *action, __unused UIView *sourceView, void (^completionHandler)(BOOL)) {
            NMLMenuViewController *menu = weakSelf;
            if (!menu) {
                completionHandler(NO);
                return;
            }
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:NMLText(@"Uninstall modification?")
                message:mod.title preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Cancel") style:UIAlertActionStyleCancel
                handler:^(__unused UIAlertAction *a) { completionHandler(NO); }]];
            [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Uninstall") style:UIAlertActionStyleDestructive
                handler:^(__unused UIAlertAction *a) {
                    completionHandler(NO);
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                        NSError *error = nil;
                        BOOL ok = [[NMLModManager sharedManager] removeModification:mod error:&error];
                        dispatch_async(dispatch_get_main_queue(), ^{
                            NMLMenuViewController *strongSelf = weakSelf;
                            if (!strongSelf) return;
                            if (!ok || error) {
                                NMLShowMessage(strongSelf, NMLText(@"Could not uninstall modification"),
                                    error.localizedDescription ?: NMLText(@"Unknown error"));
                                return;
                            }
                            strongSelf.localMutationInFlight = NO;
                            strongSelf.localMutationGeneration++;
                            [strongSelf.expandedModIdentifiers removeObject:mod.identifier];
                            strongSelf.installedMods = [NMLModManager.sharedManager.modifications mutableCopy] ?: [NSMutableArray array];
                            if (strongSelf.segments.selectedSegmentIndex == 0) [strongSelf reloadContentsAnimated];
                            else [strongSelf.tableView reloadData];
                            [strongSelf updatePriorityFooterAnimated:NO];
                            [strongSelf updateNavigationItems];
                        });
                    });
                }]];
            [menu presentViewController:alert animated:YES completion:nil];
        }];
    return [UISwipeActionsConfiguration configurationWithActions:@[remove]];
}

- (void)importTapped {
    if (![self canNavigateFromMenu]) return;
    [self.searchField resignFirstResponder];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeData, UTTypeArchive] asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(__unused UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    NMLPresentModLoaderWithCompletion(^(NMLMenuViewController *menu) {
        [menu openLocalArchiveAtURL:url removeAfterInstall:NO onComplete:nil];
    });
}

static void NMLCleanupTemporaryIncomingURL(NSURL *url) {
    NSURL *parent = url.URLByDeletingLastPathComponent;
    if ([parent.URLByDeletingLastPathComponent.lastPathComponent isEqualToString:@"NullsModLoaderIncoming"] &&
        [[NSUUID alloc] initWithUUIDString:parent.lastPathComponent]) {
        [NSFileManager.defaultManager removeItemAtURL:parent error:nil];
    }
}

- (void)openLocalArchiveAtURL:(NSURL *)url removeAfterInstall:(BOOL)removeAfterInstall onComplete:(dispatch_block_t)onComplete {
    [self.searchField resignFirstResponder];
    UIViewController *presenter = self.navigationController.visibleViewController ?: self;
    if (!presenter.viewIfLoaded.window || presenter.presentedViewController || presenter.isBeingDismissed || presenter.transitionCoordinator) {
        if (removeAfterInstall) NMLCleanupTemporaryIncomingURL(url);
        if (onComplete) onComplete();
        return;
    }
    UIProgressView *progressBar = nil;
    UIAlertController *progress = NMLProgressAlert(NMLText(@"Opening modification"),
        NMLText(@"Reading metadata..."), &progressBar);
    [progressBar setProgress:0.15 animated:NO];
    [presenter presentViewController:progress animated:YES completion:^{
        [progressBar setProgress:0.75 animated:YES];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            BOOL scoped = [url startAccessingSecurityScopedResource];
            NSError *error = nil;
            NMLModification *preview = [[NMLModManager sharedManager] previewArchiveAtURL:url error:&error];
            if (scoped) [url stopAccessingSecurityScopedResource];
            dispatch_async(dispatch_get_main_queue(), ^{
                [progressBar setProgress:1.0 animated:YES];
                NMLDismissAlertThen(progress, ^{
                    if (!preview || error || !self.navigationController.viewIfLoaded.window) {
                        if (removeAfterInstall) NMLCleanupTemporaryIncomingURL(url);
                        if (onComplete) onComplete();
                        if (!preview || error) {
                            UIViewController *target = self.navigationController.visibleViewController ?: self;
                            NMLShowMessage(target, NMLText(@"Could not open modification"),
                                error.localizedDescription ?: NMLText(@"Unknown error"));
                        }
                        return;
                    }
                    NMLModDetailViewController *details = [[NMLModDetailViewController alloc]
                        initWithModification:preview mode:NMLModDetailModeLocalArchive archiveURL:url];
                    details.removeArchiveAfterInstall = removeAfterInstall;
                    details.onCancelOrClose = onComplete;
                    [self.navigationController pushViewController:details animated:YES];
                });
            });
        });
    }];
    if (!progress.presentingViewController) {
        if (removeAfterInstall) NMLCleanupTemporaryIncomingURL(url);
        if (onComplete) onComplete();
    }
}

@end

@interface NMLBlockingNavigationController : UINavigationController
@property(nonatomic, strong) UIView *inputBlocker;
@end

@implementation NMLBlockingNavigationController

- (void)pushViewController:(UIViewController *)viewController animated:(BOOL)animated {
    if (!viewController || [self.viewControllers containsObject:viewController]) return;
    if (self.viewControllers.count > 0 && self.transitionCoordinator != nil) return;
    [super pushViewController:viewController animated:animated];
}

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

UINavigationController *NMLCreateModLoaderNavigationController(void) {
    NMLMenuViewController *menu = [[NMLMenuViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    NMLBlockingNavigationController *navigation = [[NMLBlockingNavigationController alloc] initWithRootViewController:menu];
    navigation.delegate = menu;
    return navigation;
}

static NSMutableArray<NMLMenuAction> *NMLPendingMenuActions;
static BOOL NMLMenuDeliveryScheduled;
static __weak NMLBlockingNavigationController *NMLPresentingMenu;
static NSUInteger NMLMenuDeliveryAttempts;
static const NSUInteger NMLMenuDeliveryAttemptLimit = 75;
static void NMLDeliverMenuAction(void);

static void NMLScheduleMenuDelivery(void) {
    if (!NMLPendingMenuActions.count || NMLMenuDeliveryScheduled || NMLPresentingMenu ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    NMLMenuDeliveryScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        NMLMenuDeliveryScheduled = NO;
        NMLDeliverMenuAction();
    });
}

static void NMLFinishMenuDelivery(NMLMenuViewController * _Nullable menu) {
    NMLMenuAction action = NMLPendingMenuActions.firstObject;
    [NMLPendingMenuActions removeObjectAtIndex:0];
    NMLMenuDeliveryAttempts = 0;
    action(menu);
    NMLScheduleMenuDelivery();
}

static void NMLRetryMenuDelivery(BOOL countAttempt) {
    if (countAttempt && ++NMLMenuDeliveryAttempts >= NMLMenuDeliveryAttemptLimit) {
        NMLLog(@"WARNING: Mod loader could not present a queued request after %lu attempts",
               (unsigned long)NMLMenuDeliveryAttempts);
        NMLFinishMenuDelivery(nil);
        return;
    }
    NMLScheduleMenuDelivery();
}

static BOOL NMLIsTransientBlockingModal(UIViewController *vc) {
    return [vc isKindOfClass:UIAlertController.class] ||
        [vc isKindOfClass:UIDocumentPickerViewController.class] ||
        [vc isKindOfClass:UIActivityViewController.class];
}

static void NMLDeliverMenuAction(void) {
    if (!NMLPendingMenuActions.count ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    UIWindow *window = NMLKeyWindow();
    if (!window || window.hidden || !window.rootViewController) {
        NMLRetryMenuDelivery(YES);
        return;
    }

    UINavigationController *existingNav = nil;
    NMLMenuViewController *existingMenu = nil;
    for (UIViewController *cursor = window.rootViewController; cursor; cursor = cursor.presentedViewController) {
        if ([cursor isKindOfClass:UINavigationController.class]) {
            UIViewController *first = ((UINavigationController *)cursor).viewControllers.firstObject;
            if ([first isKindOfClass:NMLMenuViewController.class]) {
                existingNav = (UINavigationController *)cursor;
                existingMenu = (NMLMenuViewController *)first;
                break;
            }
        }
    }

    UIViewController *presenter = NMLTopController(window.rootViewController);
    for (UIViewController *vc = presenter; vc; vc = vc.parentViewController ?: vc.presentingViewController) {
        if (vc.isBeingDismissed || vc.isBeingPresented || vc.transitionCoordinator || NMLIsTransientBlockingModal(vc)) {
            NMLRetryMenuDelivery(NO);
            return;
        }
    }

    if (existingMenu) {
        UIViewController *topVC = existingNav.topViewController;
        BOOL detailInstalling = [topVC isKindOfClass:NMLModDetailViewController.class] &&
            ((NMLModDetailViewController *)topVC).installing;
        if (existingMenu.preparingReload || existingNav.presentedViewController || detailInstalling) {
            NMLRetryMenuDelivery(NO);
            return;
        }
        NMLFinishMenuDelivery(existingMenu);
        return;
    }

    if (!presenter.viewIfLoaded.window || presenter.presentedViewController) {
        NMLRetryMenuDelivery(YES);
        return;
    }
    NMLBlockingNavigationController *navigation = (NMLBlockingNavigationController *)NMLCreateModLoaderNavigationController();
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
    NMLPresentingMenu = navigation;
    __weak NMLBlockingNavigationController *weakNavigation = navigation;
    [presenter presentViewController:navigation animated:YES completion:^{
        NMLBlockingNavigationController *presentedMenu = weakNavigation;
        if (!presentedMenu || NMLPresentingMenu != presentedMenu) return;
        NMLPresentingMenu = nil;
        NMLLog(@"Mod loader presented as an animated modal sheet");
        NMLScheduleMenuDelivery();
    }];
    UIView *container = navigation.presentationController.containerView;
    if (container.superview && blocker.superview == container.superview) {
        [container.superview insertSubview:blocker belowSubview:container];
    }
    if (!navigation.presentingViewController) {
        NMLPresentingMenu = nil;
        [blocker removeFromSuperview];
        NMLRetryMenuDelivery(YES);
    }
}

static void NMLPresentModLoaderWithCompletion(NMLMenuAction action) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!NMLPendingMenuActions) {
            NMLPendingMenuActions = [NSMutableArray array];
            [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
                    NMLScheduleMenuDelivery();
                }];
        }
        [NMLPendingMenuActions addObject:[action copy]];
        NMLScheduleMenuDelivery();
    });
}

void NMLPresentModLoader(void) {
    NMLPresentModLoaderWithCompletion(^(__unused NMLMenuViewController *menu) {});
}

static dispatch_queue_t NMLIncomingCaptureQueue(void) {
    static dispatch_queue_t captureQueue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        captureQueue = dispatch_queue_create("gg.nulls.modloader.incoming", DISPATCH_QUEUE_SERIAL);
    });
    return captureQueue;
}

static NSMutableSet<NSString *> *NMLActiveIncomingURLKeys(void) {
    static NSMutableSet<NSString *> *keys;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ keys = [NSMutableSet set]; });
    return keys;
}

static void NMLReleaseIncomingKeyShortly(NSMutableSet<NSString *> *set, NSString *key) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1500 * NSEC_PER_MSEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @synchronized (set) { [set removeObject:key]; }
    });
}

static NSURL *NMLInboxDirectoryURL(void) {
    NSURL *documents = [NSFileManager.defaultManager URLForDirectory:NSDocumentDirectory
        inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:nil];
    if (!documents) return nil;
    return [[documents.URLByResolvingSymlinksInPath URLByAppendingPathComponent:@"Inbox" isDirectory:YES]
        URLByStandardizingPath];
}

static BOOL NMLIsInboxFileURL(NSURL *url) {
    if (!url.isFileURL) return NO;
    NSURL *inbox = NMLInboxDirectoryURL();
    NSString *inboxPath = inbox.path;
    if (!inboxPath.length) return NO;
    NSString *parentPath = url.URLByDeletingLastPathComponent.URLByResolvingSymlinksInPath.URLByStandardizingPath.path;
    return [parentPath isEqualToString:inboxPath] ||
        [parentPath hasPrefix:[inboxPath stringByAppendingString:@"/"]];
}

static NSURL *NMLTemporaryDirectoryURL(void) {
    NSString *tempPath = NSTemporaryDirectory();
    if (!tempPath.length) return nil;
    return [[NSURL fileURLWithPath:tempPath isDirectory:YES].URLByResolvingSymlinksInPath URLByStandardizingPath];
}

static BOOL NMLIsInboxDirectoryName(NSString *name) {
    if (!name.length) return NO;
    return [name caseInsensitiveCompare:@"Inbox"] == NSOrderedSame ||
        [[name lowercaseString] hasSuffix:@"-inbox"];
}

static BOOL NMLIsTemporaryInboxURL(NSURL *url) {
    if (!url.isFileURL) return NO;
    NSURL *parent = url.URLByDeletingLastPathComponent.URLByResolvingSymlinksInPath.URLByStandardizingPath;
    NSString *parentPath = parent.path;
    NSString *parentName = parent.lastPathComponent;
    if (!parentPath.length || !NMLIsInboxDirectoryName(parentName)) return NO;
    NSString *tempPath = NMLTemporaryDirectoryURL().path;
    if (tempPath.length && ([parentPath isEqualToString:tempPath] ||
        [parentPath hasPrefix:[tempPath stringByAppendingString:@"/"]])) {
        return YES;
    }
    return [parentPath containsString:@"/tmp/"];
}

static NSString *NMLCanonicalFileURLKey(NSURL *url) {
    NSString *name = url.lastPathComponent;
    NSURL *parent = url.URLByDeletingLastPathComponent.URLByResolvingSymlinksInPath.URLByStandardizingPath;
    if (parent.path.length && name.length) {
        return [parent URLByAppendingPathComponent:name].path;
    }
    return url.path.stringByStandardizingPath ?: url.absoluteURL.absoluteString;
}

static void NMLSweepInboxEntriesInDirectory(NSURL *directory, NSString *label) {
    if (!directory) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSURL *> *entries = [fm contentsOfDirectoryAtURL:directory includingPropertiesForKeys:nil options:0 error:nil];
    if (!entries.count) return;
    NSMutableSet<NSString *> *active = NMLActiveIncomingURLKeys();
    for (NSURL *entry in entries) {
        NSString *entryKey = NMLCanonicalFileURLKey(entry);
        BOOL isActive = NO;
        @synchronized (active) {
            isActive = entryKey.length && [active containsObject:entryKey];
        }
        if (isActive) continue;
        if ([fm removeItemAtURL:entry error:nil]) {
            NMLLog(@"Removed stale %@ file: %@", label, entry.lastPathComponent);
        }
    }
}

static void NMLSweepStaleInboxFiles(void) {
    NMLSweepInboxEntriesInDirectory(NMLInboxDirectoryURL(), @"Documents/Inbox");
    NSURL *tempDir = NMLTemporaryDirectoryURL();
    if (!tempDir) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSURL *> *tempEntries = [fm contentsOfDirectoryAtURL:tempDir
        includingPropertiesForKeys:@[NSURLIsDirectoryKey] options:0 error:nil];
    for (NSURL *candidate in tempEntries) {
        if (!NMLIsInboxDirectoryName(candidate.lastPathComponent)) continue;
        NSNumber *isDir = nil;
        [candidate getResourceValue:&isDir forKey:NSURLIsDirectoryKey error:nil];
        if (isDir.boolValue) {
            NMLSweepInboxEntriesInDirectory(candidate, @"tmp/Inbox");
        }
    }
}

__attribute__((constructor)) static void NMLScheduleInboxCleanupOnLaunch(void) {
    static id launchObserver;
    launchObserver = [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            if (launchObserver) {
                [NSNotificationCenter.defaultCenter removeObserver:launchObserver];
                launchObserver = nil;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)),
                           NMLIncomingCaptureQueue(), ^{
                NMLSweepStaleInboxFiles();
            });
        }];
}

static BOOL NMLIsSharedTemporaryURL(NSURL *url) {
    NSString *path = url.path;
    NSRange appGroup = [path rangeOfString:@"/Containers/Shared/AppGroup/"];
    if (!path.length || appGroup.location == NSNotFound) return NO;
    NSArray<NSString *> *parts = [path substringFromIndex:NSMaxRange(appGroup)].pathComponents;
    return [parts containsObject:@"temp"] || [parts containsObject:@"tmp"];
}

static int NMLOpenSharedArchive(NSURL *url, int *openError) {
    const char *path = url.fileSystemRepresentation;
    if (!path) {
        *openError = EINVAL;
        return -1;
    }
    int fd;
    do {
        fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    } while (fd == -1 && errno == EINTR);
    if (fd == -1) {
        *openError = errno;
        return -1;
    }
    struct stat info;
    int status = fstat(fd, &info);
    if (status == 0 && S_ISREG(info.st_mode)) return fd;
    *openError = status == 0 ? EINVAL : errno;
    close(fd);
    return -1;
}

static BOOL NMLCopyOpenArchive(int sourceFD, NSURL *destination, NSError **error) {
    int target = open(destination.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    int code;
    if (target == -1) {
        code = errno;
    } else {
        code = fcopyfile(sourceFD, target, nullptr, COPYFILE_DATA) == 0 ? 0 : errno;
        if (close(target) != 0 && !code) code = errno;
    }
    if (code && error) {
        *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:@{NSURLErrorKey:destination}];
    }
    return code == 0;
}

static NSURL *NMLCopyIncomingModURL(NSURL *sourceURL, int sourceFD, NSError **resultError) {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSURL *incomingDirectory = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
        URLByAppendingPathComponent:@"NullsModLoaderIncoming" isDirectory:YES];
    NSURL *archiveDirectory = [incomingDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    __block NSError *copyError = nil;
    __block NSURL *copiedURL = nil;
    NSError *directoryError = nil;
    if ([fileManager createDirectoryAtURL:archiveDirectory withIntermediateDirectories:YES attributes:nil error:&directoryError]) {
        if (sourceFD >= 0) {
            NSString *name = sourceURL.lastPathComponent.length
                ? sourceURL.lastPathComponent : @"Modification.NullsBrawlAssets";
            NSURL *destination = [archiveDirectory URLByAppendingPathComponent:name];
            NSError *localError = nil;
            if (NMLCopyOpenArchive(sourceFD, destination, &localError)) copiedURL = destination;
            else copyError = localError;
        } else {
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
        }
    } else copyError = directoryError;
    if (!copiedURL) [fileManager removeItemAtURL:archiveDirectory error:nil];
    NSError *finalError = copiedURL ? nil : (copyError ?: [NSError errorWithDomain:NSCocoaErrorDomain
        code:NSFileReadNoPermissionError
        userInfo:@{NSLocalizedDescriptionKey: NMLText(@"The shared modification is not accessible yet.")}]);
    if (resultError) *resultError = finalError;
    return copiedURL;
}

BOOL NMLIsModManagerURL(NSURL *url) {
    return [url.scheme.lowercaseString isEqualToString:@"nullsbrawlmods"];
}

BOOL NMLHandleIncomingModURL(NSURL *url) {
    if (NMLIsModManagerURL(url)) {
        NMLPresentModLoader();
        return YES;
    }
    if (!url.isFileURL) return NO;
    NSString *extension = url.pathExtension.lowercaseString;
    if (![@[@"nullsbrawlassets", @"zip"] containsObject:extension]) return NO;

    NSString *sourceKey = NMLCanonicalFileURLKey(url);
    NSMutableSet<NSString *> *keys = NMLActiveIncomingURLKeys();
    @synchronized (keys) {
        if ([keys containsObject:sourceKey]) return YES;
        [keys addObject:sourceKey];
    }

    BOOL scoped = [url startAccessingSecurityScopedResource];
    BOOL fromInbox = NMLIsInboxFileURL(url);
    BOOL fromTempInbox = NMLIsTemporaryInboxURL(url);
    BOOL openImmediately = fromInbox || fromTempInbox || NMLIsSharedTemporaryURL(url);
    int openError = 0;
    int sourceFD = openImmediately ? NMLOpenSharedArchive(url, &openError) : -1;
    dispatch_async(NMLIncomingCaptureQueue(), ^{
        NSError *error = nil;
        NSURL *copy = nil;
        @try {
            copy = NMLCopyIncomingModURL(url, sourceFD, &error);
        } @finally {
            if (sourceFD >= 0) close(sourceFD);
            if (fromInbox || fromTempInbox) [NSFileManager.defaultManager removeItemAtURL:url error:nil];
            if (scoped) [url stopAccessingSecurityScopedResource];
        }
        if (!copy) {
            if (openError) {
                NMLLog(@"Could not open temporary shared file at delivery: %@ (errno %d)", url.lastPathComponent, openError);
            }
            NMLLog(@"ERROR copying incoming modification %@: %@", url.lastPathComponent, error);
        }
        NMLPresentModLoaderWithCompletion(^(NMLMenuViewController *menu) {
            if (!menu) {
                if (copy) NMLCleanupTemporaryIncomingURL(copy);
                @synchronized (keys) { [keys removeObject:sourceKey]; }
                return;
            }
            if (copy) {
                NMLReleaseIncomingKeyShortly(keys, sourceKey);
                [menu openLocalArchiveAtURL:copy removeAfterInstall:YES onComplete:^{
                    @synchronized (keys) { [keys removeObject:sourceKey]; }
                }];
            } else {
                @synchronized (keys) { [keys removeObject:sourceKey]; }
                NMLShowMessage(menu.navigationController.visibleViewController ?: menu,
                    NMLText(@"Could not open modification"), error.localizedDescription ?: NMLText(@"Unknown error"));
            }
        });
    });
    return YES;
}
