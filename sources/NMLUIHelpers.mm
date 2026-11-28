#import "NMLUIHelpers.h"
#import "NMLHooks.h"
#import "NMLLocalization.h"
#import "NMLLogging.h"
#import "NMLModels.h"
#if __has_include("NMLPlaceholderIcon.h")
#import "NMLPlaceholderIcon.h"
#define NML_HAS_PLACEHOLDER_ICON 1
#else
#define NML_HAS_PLACEHOLDER_ICON 0
#endif
#import <math.h>
#import <objc/message.h>
#import <stdlib.h>

NSString *NMLCompactCountString(NSInteger count) {
    if (count < 1000) {
        return [NSString stringWithFormat:@"%ld", (long)MAX((NSInteger)0, count)];
    }
    if (count < 999950) {
        long tenths = lround((double)count / 100.0);
        if (tenths % 10 == 0) return [NSString stringWithFormat:@"%ldK", tenths / 10];
        return [NSString stringWithFormat:@"%ld.%ldK", tenths / 10, tenths % 10];
    }
    long tenths = lround((double)count / 100000.0);
    if (tenths % 10 == 0) return [NSString stringWithFormat:@"%ldM", tenths / 10];
    return [NSString stringWithFormat:@"%ld.%ldM", tenths / 10, tenths % 10];
}

NSString *NMLExactDecimalCountString(NSInteger count) {
    NSNumberFormatter *formatter = [NSNumberFormatter new];
    formatter.numberStyle = NSNumberFormatterDecimalStyle;
    formatter.locale = [NSLocale localeWithLocaleIdentifier:NMLCurrentLanguageCode()];
    NSString *formatted = [formatter stringFromNumber:@(MAX((NSInteger)0, count))];
    return formatted.length ? formatted : [NSString stringWithFormat:@"%ld", (long)MAX((NSInteger)0, count)];
}

UIImage *NMLPlaceholderIcon(void) {
    static UIImage *cached;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
#if NML_HAS_PLACEHOLDER_ICON
        NSData *data = [NSData dataWithBytesNoCopy:(void *)NMLPlaceholderIconPNG
            length:sizeof(NMLPlaceholderIconPNG) freeWhenDone:NO];
        cached = NMLIconImageFromData(data) ?: [UIImage imageWithData:data scale:UIScreen.mainScreen.scale];
#endif
        if (!cached) {
            cached = [[UIImage systemImageNamed:@"shippingbox.fill"]
                imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        }
    });
    return cached;
}

NSCache<NSURL *, UIImage *> *NMLRemoteIconCache(void) {
    static NSCache<NSURL *, UIImage *> *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [NSCache new];
        cache.countLimit = 160;
        cache.totalCostLimit = 32 * 1024 * 1024;
    });
    return cache;
}

NSUInteger NMLImageMemoryCost(UIImage *image) {
    CGImageRef cgImage = image.CGImage;
    return cgImage ? CGImageGetBytesPerRow(cgImage) * CGImageGetHeight(cgImage) : 0;
}

BOOL NMLShouldAnimateView(UIView *view) {
    return view.window && !UIAccessibilityIsReduceMotionEnabled();
}

void NMLCrossfadeView(UIView *view, dispatch_block_t changes) {
    if (!NMLShouldAnimateView(view)) {
        changes();
        return;
    }
    [UIView transitionWithView:view duration:0.20
                       options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionBeginFromCurrentState |
                               UIViewAnimationOptionAllowUserInteraction
                    animations:^{
        changes();
        [view layoutIfNeeded];
    } completion:nil];
}

void NMLShowMessage(UIViewController *controller, NSString *title, NSString *message) {
    if (!controller || !controller.viewIfLoaded.window || controller.presentedViewController || controller.isBeingDismissed) {
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    [controller presentViewController:alert animated:YES completion:nil];
}

UIAlertController *NMLProgressAlert(NSString *title, NSString *message, UIProgressView **progressView) {
    return NMLCancellableProgressAlert(title, message, progressView, nullptr);
}

UIAlertController *NMLCancellableProgressAlert(NSString *title, NSString *message, UIProgressView **progressView, UIButton **cancelButton) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                             preferredStyle:UIAlertControllerStyleAlert];
    UIViewController *content = [UIViewController new];
    content.preferredContentSize = CGSizeMake(NMLScaled(260), NMLScaled(cancelButton ? 62 : 22));
    UIProgressView *bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    bar.progressTintColor = UIColor.systemBlueColor;
    bar.trackTintColor = UIColor.tertiarySystemFillColor;
    bar.layer.cornerRadius = NMLScaled(2);
    bar.clipsToBounds = YES;
    [content.view addSubview:bar];
    [NSLayoutConstraint activateConstraints:@[
        [bar.leadingAnchor constraintEqualToAnchor:content.view.leadingAnchor constant:NMLScaled(12)],
        [bar.trailingAnchor constraintEqualToAnchor:content.view.trailingAnchor constant:-NMLScaled(12)],
        [bar.topAnchor constraintEqualToAnchor:content.view.topAnchor constant:NMLScaled(10)]
    ]];
    UIButton *button = nil;
    if (cancelButton) {
        button = [UIButton buttonWithType:UIButtonTypeSystem];
        [button setTitle:NMLText(@"Cancel") forState:UIControlStateNormal];
        button.translatesAutoresizingMaskIntoConstraints = NO;
        [content.view addSubview:button];
        [NSLayoutConstraint activateConstraints:@[
            [button.topAnchor constraintEqualToAnchor:bar.bottomAnchor],
            [button.bottomAnchor constraintEqualToAnchor:content.view.bottomAnchor],
            [button.leadingAnchor constraintEqualToAnchor:content.view.leadingAnchor],
            [button.trailingAnchor constraintEqualToAnchor:content.view.trailingAnchor]
        ]];
        *cancelButton = button;
    }
    BOOL embedded = NO;
    @try {
        [alert setValue:content forKey:@"contentViewController"];
        embedded = ([alert valueForKey:@"contentViewController"] == content);
    } @catch (__unused NSException *exception) {
        embedded = NO;
    }
    if (!embedded && button) {
        [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Cancel") style:UIAlertActionStyleCancel
            handler:^(__unused UIAlertAction *action) {
                if (button.enabled) [button sendActionsForControlEvents:UIControlEventTouchUpInside];
            }]];
    }
    if (progressView) *progressView = bar;
    return alert;
}

void NMLDismissAlertThen(UIViewController *alert, dispatch_block_t completion) {
    UIViewController *presenting = alert.presentingViewController;
    if (!alert || !presenting || alert.isBeingDismissed) {
        if (completion) completion();
        return;
    }
    [presenting dismissViewControllerAnimated:YES completion:completion];
}

void NMLShowGameReloadError(UIViewController *controller, NSError *error) {
    if (!controller || !controller.viewIfLoaded.window || controller.presentedViewController || controller.isBeingDismissed) {
        return;
    }
    NSString *message = error.localizedDescription.length ? NMLText(error.localizedDescription) : NMLText(@"Unknown error");
    if (!NMLIsNativeBuildMismatchError(error)) {
        NMLShowMessage(controller, NMLText(@"Could not restart the game"), message);
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:NMLText(@"Could not restart the game")
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"Exit game")
        style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
            NMLLog(@"Exiting for cold-launch mod application after native function verification failed");
            exit(EXIT_SUCCESS);
        }]];
    [controller presentViewController:alert animated:YES completion:nil];
}

static UIButtonConfiguration *NMLActionButtonConfiguration(NSString *title, UIColor *color)
    API_AVAILABLE(ios(15.0)) {
    UIButtonConfiguration *configuration = nil;
    SEL glassSelector = NSSelectorFromString(@"glassButtonConfiguration");
    if ([UIButtonConfiguration respondsToSelector:glassSelector]) {
        using ConfigurationFactory = id (*)(id, SEL);
        configuration = ((ConfigurationFactory)objc_msgSend)(UIButtonConfiguration.class, glassSelector);
    }
    if (!configuration) {
        configuration = UIButtonConfiguration.filledButtonConfiguration;
        configuration.baseBackgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    }
    configuration.title = title;
    configuration.baseForegroundColor = color;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(NMLScaled(6), NMLScaled(14), NMLScaled(6), NMLScaled(14));
    return configuration;
}

static void NMLConfigureActionButtonShadow(UIButton *button) {
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26) {
        button.layer.shadowOpacity = 0;
        button.layer.shadowPath = nil;
        return;
    }
    button.layer.masksToBounds = NO;
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOpacity = 0.20f;
    button.layer.shadowRadius = NMLScaled(4);
    button.layer.shadowOffset = CGSizeMake(0, NMLScaled(2));
}

void NMLSetActionButton(UIButton *button, NSString *title, UIColor *color) {
    if (@available(iOS 15.0, *)) {
        if ([button.configuration.title isEqualToString:title] &&
            [button.configuration.baseForegroundColor isEqual:color]) return;
        NMLCrossfadeView(button, ^{
            button.configuration = NMLActionButtonConfiguration(title, color);
            NMLConfigureActionButtonShadow(button);
        });
    } else {
        if ([button currentTitle] && [[button currentTitle] isEqualToString:title] &&
            [[button titleColorForState:UIControlStateNormal] isEqual:color]) return;
        NMLCrossfadeView(button, ^{
            button.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
            button.layer.cornerRadius = NMLScaled(8);
            button.titleLabel.font = [UIFont systemFontOfSize:NMLScaled(15) weight:UIFontWeightSemibold];
            [button setTitle:title forState:UIControlStateNormal];
            [button setTitleColor:color forState:UIControlStateNormal];
            NMLConfigureActionButtonShadow(button);
        });
    }
}

UIButton *NMLActionButton(NSString *title) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    if (@available(iOS 15.0, *)) {
        button.configuration = NMLActionButtonConfiguration(title, UIColor.systemBlueColor);
    } else {
        button.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
        button.layer.cornerRadius = NMLScaled(8);
        button.titleLabel.font = [UIFont systemFontOfSize:NMLScaled(15) weight:UIFontWeightSemibold];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        button.contentEdgeInsets = UIEdgeInsetsMake(NMLScaled(6), NMLScaled(14), NMLScaled(6), NMLScaled(14));
#pragma clang diagnostic pop
        [button setTitle:title forState:UIControlStateNormal];
    }
    NMLConfigureActionButtonShadow(button);
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [button setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return button;
}

UITextView *NMLHTMLTextView(void) {
    UITextView *view = [UITextView new];
    view.editable = NO;
    view.selectable = YES;
    view.scrollEnabled = NO;
    view.backgroundColor = UIColor.clearColor;
    view.textContainerInset = UIEdgeInsetsZero;
    view.textContainer.lineFragmentPadding = 0;
    view.dataDetectorTypes = UIDataDetectorTypeLink;
    view.linkTextAttributes = @{NSForegroundColorAttributeName: UIColor.systemBlueColor};
    return view;
}

static BOOL NMLIsUsableWindow(UIWindow *window) {
    if (!window || window.hidden || window.alpha <= 0.0 || !window.rootViewController) return NO;
    Class textEffects = NSClassFromString(@"UITextEffectsWindow");
    if (textEffects && [window isKindOfClass:textEffects]) return NO;
    return YES;
}

static UIWindow *NMLBestWindowInList(NSArray<UIWindow *> *windows) {
    for (UIWindow *window in windows) {
        if (NMLIsUsableWindow(window) && window.isKeyWindow && window.windowLevel == UIWindowLevelNormal) return window;
    }
    for (UIWindow *window in windows) {
        if (NMLIsUsableWindow(window) && window.isKeyWindow) return window;
    }
    for (UIWindow *window in windows) {
        if (NMLIsUsableWindow(window) && window.windowLevel == UIWindowLevelNormal) return window;
    }
    for (UIWindow *window in windows) {
        if (NMLIsUsableWindow(window)) return window;
    }
    return nil;
}

UIWindow *NMLKeyWindow(void) {
    for (NSNumber *state in @[@(UISceneActivationStateForegroundActive), @(UISceneActivationStateForegroundInactive)]) {
        NSMutableArray<UIWindow *> *sceneWindows = [NSMutableArray array];
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (scene.activationState != state.integerValue || ![scene isKindOfClass:UIWindowScene.class]) continue;
            [sceneWindows addObjectsFromArray:((UIWindowScene *)scene).windows];
        }
        UIWindow *found = NMLBestWindowInList(sceneWindows);
        if (found) return found;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSArray<UIWindow *> *legacyWindows = UIApplication.sharedApplication.windows;
#pragma clang diagnostic pop
    return NMLBestWindowInList(legacyWindows);
}

UIViewController *NMLTopController(UIViewController *controller) {
    while (controller) {
        if (controller.presentedViewController) {
            controller = controller.presentedViewController;
            continue;
        }
        if ([controller isKindOfClass:UINavigationController.class]) {
            controller = ((UINavigationController *)controller).visibleViewController;
            continue;
        }
        if ([controller isKindOfClass:UITabBarController.class]) {
            controller = ((UITabBarController *)controller).selectedViewController;
            continue;
        }
        break;
    }
    return controller;
}