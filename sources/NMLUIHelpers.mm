#import "NMLUIHelpers.h"
#import "NMLHooks.h"
#import "NMLLocalization.h"
#import "NMLLogging.h"
#import "NMLModels.h"
#import <objc/message.h>
#import <stdlib.h>

NSString *NMLModificationMetadataHTML(NMLModification *mod) {
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    if (mod.versionHTML.length) [items addObject:[@"v" stringByAppendingString:mod.versionHTML]];
    if (mod.archiveSize) {
        NSString *sizeString = [NSByteCountFormatter stringFromByteCount:(long long)mod.archiveSize
                                                             countStyle:NSByteCountFormatterCountStyleFile];
        NSMutableString *escaped = [sizeString mutableCopy] ?: [NSMutableString string];
        [escaped replaceOccurrencesOfString:@"&" withString:@"&amp;" options:0 range:NSMakeRange(0, escaped.length)];
        [escaped replaceOccurrencesOfString:@"<" withString:@"&lt;" options:0 range:NSMakeRange(0, escaped.length)];
        [escaped replaceOccurrencesOfString:@">" withString:@"&gt;" options:0 range:NSMakeRange(0, escaped.length)];
        [escaped replaceOccurrencesOfString:@"\"" withString:@"&quot;" options:0 range:NSMakeRange(0, escaped.length)];
        [items addObject:escaped];
    }
    if ([mod isKindOfClass:NMLRemoteModification.class] && ((NMLRemoteModification *)mod).downloads > 0) {
        [items addObject:NMLFormat(@"%ld downloads/week", (long)((NMLRemoteModification *)mod).downloads)];
    }
    return [items componentsJoinedByString:@"&nbsp;&nbsp;|&nbsp;&nbsp;"];
}

UIImage *NMLPlaceholderIcon(void) {
    UIImage *image = [UIImage systemImageNamed:@"shippingbox.fill"];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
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

void NMLShowMessage(UIViewController *controller, NSString *title, NSString *message) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:NMLText(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    [controller presentViewController:alert animated:YES completion:nil];
}

UIAlertController *NMLProgressAlert(NSString *title, NSString *message, UIProgressView **progressView) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                             preferredStyle:UIAlertControllerStyleAlert];
    UIViewController *content = [UIViewController new];
    content.preferredContentSize = CGSizeMake(NMLScaled(260), NMLScaled(22));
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
        [bar.centerYAnchor constraintEqualToAnchor:content.view.centerYAnchor]
    ]];
    [alert setValue:content forKey:@"contentViewController"];
    if (progressView) *progressView = bar;
    return alert;
}

void NMLShowGameReloadError(UIViewController *controller, NSError *error) {
    if (!NMLIsNativeBuildMismatchError(error)) {
        NMLShowMessage(controller, NMLText(@"Could not restart the game"),
            error.localizedDescription ?: NMLText(@"Unknown error"));
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:NMLText(@"Could not restart the game")
        message:NMLText(error.localizedDescription) preferredStyle:UIAlertControllerStyleAlert];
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
        button.configuration = NMLActionButtonConfiguration(title, color);
    } else {
        button.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
        button.layer.cornerRadius = NMLScaled(8);
        [button setTitle:title forState:UIControlStateNormal];
        [button setTitleColor:color forState:UIControlStateNormal];
    }
    NMLConfigureActionButtonShadow(button);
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
        button.contentEdgeInsets = UIEdgeInsetsMake(NMLScaled(6), NMLScaled(14), NMLScaled(6), NMLScaled(14));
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

UIWindow *NMLKeyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive || ![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) if (window.isKeyWindow) return window;
    }
    return UIApplication.sharedApplication.windows.firstObject;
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