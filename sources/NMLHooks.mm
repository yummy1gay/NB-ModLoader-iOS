#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <limits.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#include <atomic>
#include <ios>
#include <mutex>
#include <shared_mutex>
#import <stdarg.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <strings.h>
#import <sys/stat.h>
#import <unistd.h>
#import <errno.h>

#import "NMLHooks.h"
#import "NMLMenuViewController.h"
#import "NMLLocalization.h"
#import "NMLLogging.h"
#import "NMLModManager.h"
#import "NMLUIHelpers.h"

static std::atomic_bool NMLPathHooksReady{false};
static std::atomic_bool NMLGameSetupStarted{false};

enum class NMLGameStartupState { Normal, Requested, Waiting, Starting, Failed };
static NMLGameStartupState NMLGameStartup = NMLGameStartupState::Normal;
static BOOL NMLCanDeferGameStartup;
static UIWindow *NMLLaunchMenuWindow;
static id<UIApplicationDelegate> NMLDeferredGameController;
static NSString *const NMLManageShortcutType = @"gg.nulls.modloader.manage";

static NSError *NMLRestartError(NSInteger code, NSString *description);
static void NMLQueueSafeModeReload(void);
static std::mutex NMLReloadStateMutex;
static NSSet<NSString *> *NMLPublishedResourcePaths;

static NSArray *NMLRecordLaunchPaths(NMLModManager *manager) {
    NSArray *selection = nil;
    NSSet *paths = [manager activeResourcePathsForCacheInvalidationWithSelection:&selection];
    std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
    NMLPublishedResourcePaths = paths;
    return selection;
}

static BOOL NMLIsCustomModManagerSchemeURL(NSURL *url) {
    return [url.scheme.lowercaseString isEqualToString:@"nullsbrawlmods"];
}

static BOOL NMLIsMenuURL(NSURL *url) {
    if (!url) return NO;
    if (NMLIsCustomModManagerSchemeURL(url) || NMLIsModManagerURL(url)) return YES;
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"http"]) return NO;
    NSInteger defaultPort = [scheme isEqualToString:@"https"] ? 443 : 80;
    return [url.host.lowercaseString isEqualToString:@"ext.nulls.gg"] &&
        !url.user && !url.password && (!url.port || url.port.integerValue == defaultPort) &&
        ([url.path isEqualToString:@"/mods"] || [url.path isEqualToString:@"/mods/"]);
}

static BOOL NMLHandleIncomingURL(NSURL *url) {
    if (!url) return NO;
    if (NMLIsCustomModManagerSchemeURL(url)) {
        NMLPresentModLoader();
        return YES;
    }
    return NMLHandleIncomingModURL(url);
}

static BOOL (*NMLOriginalCanOpenURL)(id, SEL, NSURL *);
static void (*NMLOriginalOpenURLModern)(id, SEL, NSURL *, NSDictionary *, void (^)(BOOL));
static BOOL (*NMLOriginalOpenURLLegacy)(id, SEL, NSURL *);
static BOOL (*NMLOriginalIncomingOpenURL)(id, SEL, UIApplication *, NSURL *, NSDictionary *);
static BOOL (*NMLOriginalIncomingOpenURLLegacy)(id, SEL, UIApplication *, NSURL *, NSString *, id);
static BOOL (*NMLOriginalIncomingHandleOpenURL)(id, SEL, UIApplication *, NSURL *);
static BOOL (*NMLOriginalDidFinishLaunching)(id, SEL, UIApplication *, NSDictionary *);
static void (*NMLOriginalShortcutAction)(id, SEL, UIApplication *, UIApplicationShortcutItem *, void (^)(BOOL));
static NSMutableDictionary<NSString *, NSValue *> *NMLOriginalSceneURLImplementations;
static NSMutableSet<NSString *> *NMLHookedSceneClasses;

static void NMLPrepareManagedUIAtLaunch(NMLModManager *manager) {
    NSError *error = nil;
    if (![manager prepareManagedUIResources:&error]) {
        NMLLog(@"ERROR preparing modification UI files at launch: %@", error.localizedDescription);
    }
}

static BOOL NMLHandleShortcut(UIApplicationShortcutItem *item, BOOL launching) {
    if ([item.type isEqualToString:NMLManageShortcutType]) {
        NMLPresentModLoader();
        return YES;
    }
    if (![item.type isEqualToString:@"gg.nulls.modloader.safe-mode"]) return NO;
    BOOL waitingForGame = !NMLGameSetupStarted.load(std::memory_order_acquire);
    if (waitingForGame && (launching || NMLGameStartIsDeferred())) {
        if (!NMLRunningWithoutMods()) {
            NMLModManager *manager = NMLModManager.sharedManager;
            [manager startWithoutModsWaitingForIndex:YES];
            NMLPrepareManagedUIAtLaunch(manager);
        }
        if (NMLGameStartup == NMLGameStartupState::Waiting) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (NMLGameStartup == NMLGameStartupState::Waiting) {
                    NSError *startError = nil;
                    if (!NMLStartDeferredGame(&startError) && startError) {
                        UIViewController *presenter = NMLTopController(NMLKeyWindow().rootViewController);
                        if (presenter) NMLShowGameReloadError(presenter, startError);
                    }
                }
            });
        } else if (NMLGameStartup == NMLGameStartupState::Requested) {
            NMLGameStartup = NMLGameStartupState::Normal;
        }
    } else {
        NMLQueueSafeModeReload();
    }
    return YES;
}

static void NMLShortcutAction(id self, SEL selector, UIApplication *application,
                              UIApplicationShortcutItem *item, void (^completion)(BOOL)) {
    if (NMLHandleShortcut(item, NO)) {
        if (completion) completion(YES);
    } else if (NMLOriginalShortcutAction) {
        NMLOriginalShortcutAction(self, selector, application, item, completion);
    } else if (completion) {
        completion(NO);
    }
}

static BOOL NMLCanOpenURL(id self, SEL selector, NSURL *url) {
    if (NMLIsMenuURL(url)) return YES;
    return NMLOriginalCanOpenURL ? NMLOriginalCanOpenURL(self, selector, url) : NO;
}

static void NMLOpenURLModern(id self, SEL selector, NSURL *url, NSDictionary *options, void (^completion)(BOOL)) {
    if (NMLIsMenuURL(url)) {
        NMLPresentModLoader();
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(YES); });
        return;
    }
    if (NMLOriginalOpenURLModern) NMLOriginalOpenURLModern(self, selector, url, options, completion);
}

static BOOL NMLOpenURLLegacy(id self, SEL selector, NSURL *url) {
    if (NMLIsMenuURL(url)) {
        NMLPresentModLoader();
        return YES;
    }
    return NMLOriginalOpenURLLegacy ? NMLOriginalOpenURLLegacy(self, selector, url) : NO;
}

static BOOL NMLIncomingOpenURL(id self, SEL selector, UIApplication *application, NSURL *url, NSDictionary *options) {
    if (NMLHandleIncomingURL(url)) return YES;
    return NMLOriginalIncomingOpenURL ? NMLOriginalIncomingOpenURL(self, selector, application, url, options) : NO;
}

static BOOL NMLIncomingOpenURLLegacy(id self, SEL selector, UIApplication *application, NSURL *url,
                                     NSString *sourceApplication, id annotation) {
    if (NMLHandleIncomingURL(url)) return YES;
    return NMLOriginalIncomingOpenURLLegacy
        ? NMLOriginalIncomingOpenURLLegacy(self, selector, application, url, sourceApplication, annotation) : NO;
}

static BOOL NMLIncomingHandleOpenURL(id self, SEL selector, UIApplication *application, NSURL *url) {
    if (NMLHandleIncomingURL(url)) return YES;
    return NMLOriginalIncomingHandleOpenURL
        ? NMLOriginalIncomingHandleOpenURL(self, selector, application, url) : NO;
}

static NSString *NMLSceneHookKey(Class cls, SEL selector) {
    return [NSString stringWithFormat:@"%@:%@", NSStringFromClass(cls), NSStringFromSelector(selector)];
}

static IMP NMLOriginalSceneURLImplementation(id object, SEL selector) {
    @synchronized (NMLOriginalSceneURLImplementations) {
        for (Class cls = [object class]; cls; cls = class_getSuperclass(cls)) {
            NSValue *value = NMLOriginalSceneURLImplementations[NMLSceneHookKey(cls, selector)];
            if (value) {
                IMP implementation = NULL;
                [value getValue:&implementation size:sizeof(implementation)];
                return implementation;
            }
        }
        return NULL;
    }
}

static NSSet<UIOpenURLContext *> *NMLUnhandledSceneURLContexts(NSSet<UIOpenURLContext *> *contexts) {
    NSMutableSet<UIOpenURLContext *> *unhandled = [NSMutableSet setWithCapacity:contexts.count];
    for (UIOpenURLContext *context in contexts) {
        if (!NMLHandleIncomingURL(context.URL)) [unhandled addObject:context];
    }
    return unhandled;
}

static void NMLSceneOpenURLContexts(id self, SEL selector, UIScene *scene, NSSet *contexts) API_AVAILABLE(ios(13.0)) {
    NSSet *unhandled = NMLUnhandledSceneURLContexts(contexts);
    if (contexts.count && !unhandled.count) return;
    IMP original = NMLOriginalSceneURLImplementation(self, selector);
    if (original) ((void (*)(id, SEL, UIScene *, NSSet *))original)(self, selector, scene, unhandled);
}

static void NMLSceneWillConnect(id self, SEL selector, UIScene *scene, UISceneSession *session,
                                UISceneConnectionOptions *options) API_AVAILABLE(ios(13.0)) {
    NMLHandleShortcut(options.shortcutItem, YES);
    NMLUnhandledSceneURLContexts(options.URLContexts);
    IMP original = NMLOriginalSceneURLImplementation(self, selector);
    if (original) {
        ((void (*)(id, SEL, UIScene *, UISceneSession *, UISceneConnectionOptions *))original)
            (self, selector, scene, session, options);
    }
}

static void NMLSceneShortcutAction(id self, SEL selector, UIWindowScene *scene,
                                  UIApplicationShortcutItem *item, void (^completion)(BOOL)) {
    if (NMLHandleShortcut(item, NO)) {
        if (completion) completion(YES);
        return;
    }
    IMP original = NMLOriginalSceneURLImplementation(self, selector);
    if (original) {
        ((void (*)(id, SEL, UIWindowScene *, UIApplicationShortcutItem *, void (^)(BOOL)))original)
            (self, selector, scene, item, completion);
    } else if (completion) {
        completion(NO);
    }
}

static void NMLInstallSceneURLHooksForClass(Class cls) {
    if (!cls) return;
    if (!NMLOriginalSceneURLImplementations) NMLOriginalSceneURLImplementations = [NSMutableDictionary dictionary];
    if (!NMLHookedSceneClasses) NMLHookedSceneClasses = [NSMutableSet set];

    NSString *className = NSStringFromClass(cls);
    @synchronized (NMLHookedSceneClasses) {
        if ([NMLHookedSceneClasses containsObject:className]) return;
        [NMLHookedSceneClasses addObject:className];
    }

    struct SceneHook {
        SEL selector;
        IMP replacement;
        const char *fallbackTypes;
    } hooks[] = {
        { NSSelectorFromString(@"scene:openURLContexts:"), (IMP)NMLSceneOpenURLContexts, "v@:@@" },
        { NSSelectorFromString(@"scene:willConnectToSession:options:"), (IMP)NMLSceneWillConnect, "v@:@@@" },
        { @selector(windowScene:performActionForShortcutItem:completionHandler:), (IMP)NMLSceneShortcutAction, "v@:@@@?" }
    };

    for (const SceneHook &hook : hooks) {
        Method inherited = class_getInstanceMethod(cls, hook.selector);
        IMP original = inherited ? method_getImplementation(inherited) : NULL;
        if (original == hook.replacement) continue;
        if (original) {
            @synchronized (NMLOriginalSceneURLImplementations) {
                NMLOriginalSceneURLImplementations[NMLSceneHookKey(cls, hook.selector)] =
                    [NSValue value:&original withObjCType:@encode(IMP)];
            }
        }
        const char *types = inherited ? method_getTypeEncoding(inherited) : hook.fallbackTypes;
        if (!class_addMethod(cls, hook.selector, hook.replacement, types)) {
            Method direct = class_getInstanceMethod(cls, hook.selector);
            method_setImplementation(direct, hook.replacement);
        }
    }
}

static void NMLInstallConnectedSceneURLHooks(void) {
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            NMLInstallSceneURLHooksForClass([scene.delegate class]);
        }
    }
}

static void NMLInstallConfiguredSceneURLHooks(void) {
    NSDictionary *manifest = NSBundle.mainBundle.infoDictionary[@"UIApplicationSceneManifest"];
    NSDictionary *configurations = manifest[@"UISceneConfigurations"];
    for (NSArray *roleConfigurations in configurations.allValues) {
        if (![roleConfigurations isKindOfClass:NSArray.class]) continue;
        for (NSDictionary *configuration in roleConfigurations) {
            NSString *className = configuration[@"UISceneDelegateClassName"];
            if ([className isKindOfClass:NSString.class]) NMLInstallSceneURLHooksForClass(NSClassFromString(className));
        }
    }
}

static BOOL NMLDidFinishLaunching(id self, SEL selector, UIApplication *application, NSDictionary *options) {
    UIApplicationShortcutItem *shortcut = options[UIApplicationLaunchOptionsShortcutItemKey];
    BOOL deferGame = NMLCanDeferGameStartup && [shortcut.type isEqualToString:NMLManageShortcutType] &&
        !NMLGameSetupStarted.load(std::memory_order_acquire) && NMLGameStartup == NMLGameStartupState::Normal;
    if (deferGame) NMLGameStartup = NMLGameStartupState::Requested;
    BOOL handledShortcut = deferGame || NMLHandleShortcut(shortcut, YES);
    NSURL *url = options[UIApplicationLaunchOptionsURLKey];
    if (url) NMLHandleIncomingURL(url);
    BOOL result = NMLOriginalDidFinishLaunching
        ? NMLOriginalDidFinishLaunching(self, selector, application, options) : YES;
    if (deferGame && NMLGameStartup == NMLGameStartupState::Requested) {
        NMLGameStartup = NMLGameStartupState::Normal;
        NMLPresentModLoader();
    }
    dispatch_async(dispatch_get_main_queue(), ^{ NMLInstallConnectedSceneURLHooks(); });
    return handledShortcut ? NO : result;
}

static void NMLInstallIncomingURLHooks(void) {
    Class appController = NSClassFromString(@"AppController");
    if (!appController) {
        NMLLog(@"ERROR incoming document hooks unavailable: AppController class was not found");
        return;
    }

    SEL modernSelector = @selector(application:openURL:options:);
    Method modern = class_getInstanceMethod(appController, modernSelector);
    if (modern) NMLOriginalIncomingOpenURL = (decltype(NMLOriginalIncomingOpenURL))method_getImplementation(modern);
    const char *modernTypes = modern ? method_getTypeEncoding(modern) : "c@:@@@";
    if (!class_addMethod(appController, modernSelector, (IMP)NMLIncomingOpenURL, modernTypes)) {
        Method directModern = class_getInstanceMethod(appController, modernSelector);
        method_setImplementation(directModern, (IMP)NMLIncomingOpenURL);
    }

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    SEL legacySelector = @selector(application:openURL:sourceApplication:annotation:);
#pragma clang diagnostic pop
    Method legacy = class_getInstanceMethod(appController, legacySelector);
    if (legacy) NMLOriginalIncomingOpenURLLegacy = (decltype(NMLOriginalIncomingOpenURLLegacy))method_getImplementation(legacy);
    const char *legacyTypes = legacy ? method_getTypeEncoding(legacy) : "c@:@@@@";
    if (!class_addMethod(appController, legacySelector, (IMP)NMLIncomingOpenURLLegacy, legacyTypes)) {
        Method directLegacy = class_getInstanceMethod(appController, legacySelector);
        method_setImplementation(directLegacy, (IMP)NMLIncomingOpenURLLegacy);
    }

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    SEL handleSelector = @selector(application:handleOpenURL:);
#pragma clang diagnostic pop
    Method handle = class_getInstanceMethod(appController, handleSelector);
    if (handle) NMLOriginalIncomingHandleOpenURL = (decltype(NMLOriginalIncomingHandleOpenURL))method_getImplementation(handle);
    const char *handleTypes = handle ? method_getTypeEncoding(handle) : "c@:@@";
    if (!class_addMethod(appController, handleSelector, (IMP)NMLIncomingHandleOpenURL, handleTypes)) {
        Method directHandle = class_getInstanceMethod(appController, handleSelector);
        method_setImplementation(directHandle, (IMP)NMLIncomingHandleOpenURL);
    }

    SEL launchSelector = @selector(application:didFinishLaunchingWithOptions:);
    Method launch = class_getInstanceMethod(appController, launchSelector);
    if (launch) {
        NMLOriginalDidFinishLaunching = (decltype(NMLOriginalDidFinishLaunching))method_getImplementation(launch);
        if (!class_addMethod(appController, launchSelector, (IMP)NMLDidFinishLaunching, method_getTypeEncoding(launch))) {
            Method directLaunch = class_getInstanceMethod(appController, launchSelector);
            method_setImplementation(directLaunch, (IMP)NMLDidFinishLaunching);
        }
    }

    SEL shortcutSelector = @selector(application:performActionForShortcutItem:completionHandler:);
    Method shortcut = class_getInstanceMethod(appController, shortcutSelector);
    if (shortcut) NMLOriginalShortcutAction = (decltype(NMLOriginalShortcutAction))method_getImplementation(shortcut);
    if (!class_addMethod(appController, shortcutSelector, (IMP)NMLShortcutAction,
                         shortcut ? method_getTypeEncoding(shortcut) : "v@:@@@?")) {
        method_setImplementation(class_getInstanceMethod(appController, shortcutSelector), (IMP)NMLShortcutAction);
    }

    NMLInstallSceneURLHooksForClass(appController);
    NMLInstallConfiguredSceneURLHooks();
}

#import <WebKit/WebKit.h>

@interface NMLConsoleLogHandler : NSObject <WKScriptMessageHandler>
@end

@implementation NMLConsoleLogHandler
- (void)userContentController:(__unused WKUserContentController *)userContentController
      didReceiveScriptMessage:(WKScriptMessage *)message {
    NMLLog(@"[JS Console] %@", message.body);
}
@end

static void NMLConfigureWebViewForLocalFiles(WKWebView *webView) {
    if (!webView || ![webView isKindOfClass:NSClassFromString(@"WKWebView")]) return;

    @try {
        WKWebViewConfiguration *config = webView.configuration;
        WKPreferences *prefs = config.preferences;

        @try { [prefs setValue:@YES forKey:@"_allowFileAccessFromFileURLs"]; } @catch (__unused id ex) {}
        @try { [prefs setValue:@YES forKey:@"allowFileAccessFromFileURLs"]; } @catch (__unused id ex) {}
        @try { [prefs setValue:@YES forKey:@"_allowUniversalAccessFromFileURLs"]; } @catch (__unused id ex) {}
        @try { [prefs setValue:@YES forKey:@"allowUniversalAccessFromFileURLs"]; } @catch (__unused id ex) {}

        WKUserContentController *ucc = config.userContentController;
        if (!ucc) return;

        static char handlerInstalledKey;
        if (!objc_getAssociatedObject(ucc, &handlerInstalledKey)) {
            static NMLConsoleLogHandler *handler = nil;
            static dispatch_once_t onceToken;
            dispatch_once(&onceToken, ^{
                handler = [NMLConsoleLogHandler new];
            });
            [ucc addScriptMessageHandler:handler name:@"nmlLog"];
            objc_setAssociatedObject(ucc, &handlerInstalledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }

        for (WKUserScript *existing in ucc.userScripts) {
            if ([existing.source containsString:@"__nml_logger_installed"]) return;
        }

        NSString *jsConsoleForwarder =
            @"if (!window.__nml_logger_installed) {\n"
            @"  window.__nml_logger_installed = true;\n"
            @"  var _post = function(pfx, args) {\n"
            @"    try {\n"
            @"      var s = Array.prototype.slice.call(args).map(function(x) { return typeof x === 'object' ? JSON.stringify(x) : String(x); }).join(' ');\n"
            @"      window.webkit.messageHandlers.nmlLog.postMessage(pfx + s);\n"
            @"    } catch(e) {}\n"
            @"  };\n"
            @"  var _log = console.log, _warn = console.warn, _err = console.error;\n"
            @"  console.log = function() { _post('[LOG] ', arguments); _log.apply(console, arguments); };\n"
            @"  console.warn = function() { _post('[WARN] ', arguments); _warn.apply(console, arguments); };\n"
            @"  console.error = function() { _post('[ERR] ', arguments); _err.apply(console, arguments); };\n"
            @"  window.addEventListener('error', function(e) { _post('[UNCAUGHT] ', [e.message, e.filename, e.lineno]); });\n"
            @"}\n";

        WKUserScript *script = [[WKUserScript alloc] initWithSource:jsConsoleForwarder
                                                      injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                                   forMainFrameOnly:NO];
        [ucc addUserScript:script];
    } @catch (NSException *ex) {
        NMLLog(@"WARNING: failed to configure WKWebView preferences: %@", ex.reason);
    }
}

static id (*NMLOriginalWKWebViewLoadRequest)(id, SEL, NSURLRequest *);
static id (*NMLOriginalWKWebViewLoadFileURL)(id, SEL, NSURL *, NSURL *);
static void (*NMLOriginalWebViewControllerLoadURL)(id, SEL, id);
static void (*NMLOriginalWebViewControllerDecidePolicy)(id, SEL, WKWebView *, WKNavigationAction *, void (^)(WKNavigationActionPolicy));
static void (*NMLOriginalExternalWebViewControllerLoadURL)(id, SEL, id);
static void (*NMLOriginalWebViewControllerDidFailProvisionalNavigation)(id, SEL, id, id, id);
static void (*NMLOriginalWebViewControllerDidFailNavigation)(id, SEL, id, id, id);
static void (*NMLOriginalWebViewControllerDidFinishNavigation)(id, SEL, id, id);

static void NMLHookWebViewControllerDidFailProvisionalNavigation(id self, SEL selector, id webView, id navigation, id error) {
    NMLLog(@"[WebView] didFailProvisionalNavigation: %@ (code %ld, domain: %@)",
           [error localizedDescription] ?: error, (long)[error code], [error domain]);
    if (NMLOriginalWebViewControllerDidFailProvisionalNavigation) {
        NMLOriginalWebViewControllerDidFailProvisionalNavigation(self, selector, webView, navigation, error);
    }
}

static void NMLHookWebViewControllerDidFailNavigation(id self, SEL selector, id webView, id navigation, id error) {
    NMLLog(@"[WebView] didFailNavigation: %@ (code %ld, domain: %@)",
           [error localizedDescription] ?: error, (long)[error code], [error domain]);
    if (NMLOriginalWebViewControllerDidFailNavigation) {
        NMLOriginalWebViewControllerDidFailNavigation(self, selector, webView, navigation, error);
    }
}

static void NMLHookWebViewControllerDidFinishNavigation(id self, SEL selector, id webView, id navigation) {
    NMLLog(@"[WebView] didFinishNavigation successfully");
    if (NMLOriginalWebViewControllerDidFinishNavigation) {
        NMLOriginalWebViewControllerDidFinishNavigation(self, selector, webView, navigation);
    }
}

static NSString *NMLRawURLString(id rawURL) {
    if (!rawURL) return nil;
    if ([rawURL isKindOfClass:NSString.class]) return (NSString *)rawURL;
    if ([rawURL isKindOfClass:NSURL.class]) return [(NSURL *)rawURL absoluteString];
    return [rawURL description];
}

static NSURL *NMLCandidateURLFromString(NSString *value) {
    if (!value.length) return nil;
    NSURL *direct = [NSURL URLWithString:value];
    if (direct) return direct;
    NSString *trimmed = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) return nil;
    NSURL *fromTrimmed = [NSURL URLWithString:trimmed];
    if (fromTrimmed) return fromTrimmed;

    static NSCharacterSet *uriAllowedSet;
    static NSRegularExpression *barePercentRegex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        uriAllowedSet = [NSCharacterSet characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%"];
        barePercentRegex = [NSRegularExpression regularExpressionWithPattern:@"%(?![0-9a-fA-F]{2})" options:0 error:nil];
    });
    NSString *safePercent = [barePercentRegex stringByReplacingMatchesInString:trimmed options:0
        range:NSMakeRange(0, trimmed.length) withTemplate:@"%25"];
    NSString *encoded = [safePercent stringByAddingPercentEncodingWithAllowedCharacters:uriAllowedSet];
    return encoded.length ? [NSURL URLWithString:encoded] : nil;
}

static NSURL *NMLResolveAndroidAssetWebURL(NSString *value, NSURL **readAccess) {
    if (!value.length) return nil;
    NSString *working = value;
    NSString *rawFragment = nil;
    NSRange hashRange = [working rangeOfString:@"#"];
    if (hashRange.location != NSNotFound) {
        rawFragment = [working substringFromIndex:hashRange.location + 1];
        working = [working substringToIndex:hashRange.location];
    }
    NSString *rawQuery = nil;
    NSRange queryRange = [working rangeOfString:@"?"];
    if (queryRange.location != NSNotFound) {
        rawQuery = [working substringFromIndex:queryRange.location + 1];
        working = [working substringToIndex:queryRange.location];
    }

    NSString *lower = working.lowercaseString;
    NSString *pathPart = nil;
    if ([lower hasPrefix:@"file://localhost/"]) {
        pathPart = [working substringFromIndex:16];
    } else if ([lower hasPrefix:@"file://android_asset/"]) {
        pathPart = [@"/android_asset/" stringByAppendingString:[working substringFromIndex:21]];
    } else if ([lower hasPrefix:@"file:///"]) {
        pathPart = [working substringFromIndex:7];
    } else if ([lower hasPrefix:@"file:/"] && ![lower hasPrefix:@"file://"]) {
        pathPart = [working substringFromIndex:5];
    } else if ([working hasPrefix:@"/"]) {
        pathPart = working;
    }
    if (!pathPart.length) return nil;
    NSString *decodedPath = pathPart.stringByRemovingPercentEncoding ?: pathPart;
    while ([decodedPath hasPrefix:@"//"]) decodedPath = [decodedPath substringFromIndex:1];
    if (![decodedPath.lowercaseString hasPrefix:@"/android_asset/"]) return nil;

    NSString *relative = [decodedPath substringFromIndex:15];
    while ([relative hasPrefix:@"/"]) relative = [relative substringFromIndex:1];
    if (!relative.length) return nil;
    NSArray<NSString *> *components = [relative componentsSeparatedByString:@"/"];
    if ([components containsObject:@".."] || [components containsObject:@""]) return nil;

    NMLModManager *manager = NMLModManager.sharedManager;
    NSURL *targetFile = nil;
    NSURL *accessRoot = nil;
    if (!NMLRunningWithoutMods()) {
        NSString *overridePath = [manager replacementPathForOriginalPath:[@"asset:/" stringByAppendingString:relative]];
        if (overridePath.length && [NSFileManager.defaultManager fileExistsAtPath:overridePath]) {
            targetFile = [NSURL fileURLWithPath:overridePath];
            NSString *modsPath = manager.modsDirectoryURL.URLByStandardizingPath.URLByResolvingSymlinksInPath.path;
            NSString *resolvedTarget = targetFile.URLByStandardizingPath.URLByResolvingSymlinksInPath.path;
            if (modsPath.length && [resolvedTarget hasPrefix:[modsPath stringByAppendingString:@"/"]]) {
                accessRoot = manager.modsDirectoryURL;
            } else {
                accessRoot = targetFile.URLByDeletingLastPathComponent;
            }
        }
    }
    if (!targetFile) {
        NSURL *bundleRes = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"res" isDirectory:YES];
        NSURL *candidate = bundleRes ? [bundleRes URLByAppendingPathComponent:relative] : nil;
        NSString *resRoot = bundleRes.URLByStandardizingPath.URLByResolvingSymlinksInPath.path;
        NSString *candidatePath = candidate.URLByStandardizingPath.URLByResolvingSymlinksInPath.path;
        if (resRoot.length && [candidatePath hasPrefix:[resRoot stringByAppendingString:@"/"]] &&
            [NSFileManager.defaultManager fileExistsAtPath:candidate.path]) {
            targetFile = candidate;
            accessRoot = bundleRes;
        }
    }
    if (!targetFile) return nil;

    NSURLComponents *out = [NSURLComponents componentsWithURL:targetFile resolvingAgainstBaseURL:NO];
    if (!out) return nil;
    static NSCharacterSet *queryAllowed;
    static NSCharacterSet *fragmentAllowed;
    static NSRegularExpression *barePercentRegex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableCharacterSet *qChars = [NSCharacterSet.URLQueryAllowedCharacterSet mutableCopy];
        [qChars addCharactersInString:@"%"];
        [qChars removeCharactersInString:@"#"];
        queryAllowed = [qChars copy];

        NSMutableCharacterSet *fChars = [NSCharacterSet.URLFragmentAllowedCharacterSet mutableCopy];
        [fChars addCharactersInString:@"%"];
        [fChars removeCharactersInString:@"#"];
        fragmentAllowed = [fChars copy];

        barePercentRegex = [NSRegularExpression regularExpressionWithPattern:@"%(?![0-9a-fA-F]{2})" options:0 error:nil];
    });
    if (rawQuery) {
        NSString *safeQuery = [barePercentRegex stringByReplacingMatchesInString:rawQuery options:0
            range:NSMakeRange(0, rawQuery.length) withTemplate:@"%25"];
        out.percentEncodedQuery = [safeQuery stringByAddingPercentEncodingWithAllowedCharacters:queryAllowed];
    }
    if (rawFragment) {
        NSString *safeFragment = [barePercentRegex stringByReplacingMatchesInString:rawFragment options:0
            range:NSMakeRange(0, rawFragment.length) withTemplate:@"%25"];
        out.percentEncodedFragment = [safeFragment stringByAddingPercentEncodingWithAllowedCharacters:fragmentAllowed];
    }
    if (readAccess) *readAccess = accessRoot ?: targetFile.URLByDeletingLastPathComponent;
    return out.URL;
}

static NSURL *NMLLocalModWebURL(NSString *value, NSURL **readAccess) {
    if (!value.length) return nil;
    if (![value hasPrefix:@"/"] && ![value.lowercaseString hasPrefix:@"file:"]) return nil;
    NSURL *resolved = NMLModWebURL(value, nil, NMLModManager.sharedManager.modsDirectoryURL, readAccess);
    if (resolved) return resolved;
    return NMLResolveAndroidAssetWebURL(value, readAccess);
}

static WKWebView *NMLWebViewFromController(id controller) {
    if (!controller) return nil;
    Ivar ivar = class_getInstanceVariable([controller class], "_webView");
    id view = ivar ? object_getIvar(controller, ivar) : nil;
    if (!view) {
        @try { view = [controller valueForKey:@"webView"]; } @catch (__unused NSException *exception) {}
    }
    return [view isKindOfClass:WKWebView.class] ? (WKWebView *)view : nil;
}

static id NMLHookWKWebViewLoadRequest(id self, SEL selector, NSURLRequest *request) {
    if (NMLIsMenuURL(request.URL)) {
        NMLPresentModLoader();
        return nil;
    }
    if (!NMLRunningWithoutMods()) {
        NSURL *access = nil;
        NSURL *file = NMLLocalModWebURL(request.URL.absoluteString, &access);
        if (file) {
            NMLConfigureWebViewForLocalFiles((WKWebView *)self);
            return [(WKWebView *)self loadFileURL:file allowingReadAccessToURL:access ?: file.URLByDeletingLastPathComponent];
        }
    }
    return NMLOriginalWKWebViewLoadRequest ? NMLOriginalWKWebViewLoadRequest(self, selector, request) : nil;
}

static id NMLHookWKWebViewLoadFileURL(id self, SEL selector, NSURL *url, NSURL *readAccessURL) {
    if (!NMLRunningWithoutMods()) {
        NSURL *access = nil;
        NSURL *file = NMLLocalModWebURL(url.absoluteString, &access);
        if (file) {
            NMLConfigureWebViewForLocalFiles((WKWebView *)self);
            url = file;
            readAccessURL = access ?: file.URLByDeletingLastPathComponent;
        }
    }
    return NMLOriginalWKWebViewLoadFileURL ? NMLOriginalWKWebViewLoadFileURL(self, selector, url, readAccessURL) : nil;
}

static void NMLHookWebViewControllerLoadURL(id self, SEL selector, id rawURL) {
    NSString *rawString = NMLRawURLString(rawURL);
    if (NMLIsMenuURL(NMLCandidateURLFromString(rawString))) {
        SEL closeSel = NSSelectorFromString(@"onNavigationClose");
        if ([self isKindOfClass:UIViewController.class] &&
            [(UIViewController *)self presentingViewController] &&
            [self respondsToSelector:closeSel]) {
            ((void (*)(id, SEL))objc_msgSend)(self, closeSel);
        }
        NMLPresentModLoader();
        return;
    }
    if (!NMLRunningWithoutMods()) {
        NSURL *access = nil;
        NSURL *file = NMLLocalModWebURL(rawString, &access);
        if (file) {
            if ([self isKindOfClass:UIViewController.class]) {
                [(UIViewController *)self loadViewIfNeeded];
            }
            WKWebView *view = NMLWebViewFromController(self);
            if (view) {
                NMLConfigureWebViewForLocalFiles(view);
                [view loadFileURL:file allowingReadAccessToURL:access ?: file.URLByDeletingLastPathComponent];
            }
            return;
        }
    }
    if (NMLOriginalWebViewControllerLoadURL) NMLOriginalWebViewControllerLoadURL(self, selector, rawURL);
}

static void NMLHookWebViewControllerDecidePolicy(id self, SEL selector, WKWebView *webView,
                                                 WKNavigationAction *navigationAction,
                                                 void (^decisionHandler)(WKNavigationActionPolicy)) {
    NSURL *url = navigationAction.request.URL;
    if (NMLIsMenuURL(url)) {
        if (decisionHandler) decisionHandler(WKNavigationActionPolicyCancel);
        NMLPresentModLoader();
        return;
    }
    if (!NMLRunningWithoutMods() && url.isFileURL) {
        NSString *path = url.path;
        NSString *host = url.host;
        BOOL isAndroidAsset = (host.length && [host caseInsensitiveCompare:@"android_asset"] == NSOrderedSame) ||
            [path.lowercaseString hasPrefix:@"/android_asset/"];
        if ([path hasPrefix:@"/data/data/"] || [path hasPrefix:@"/data/user/0/"] || isAndroidAsset) {
            NSURL *access = nil;
            NSURL *file = NMLLocalModWebURL(url.absoluteString, &access);
            if (file && ![file isEqual:url]) {
                if (decisionHandler) decisionHandler(WKNavigationActionPolicyCancel);
                NMLConfigureWebViewForLocalFiles(webView);
                [webView loadFileURL:file allowingReadAccessToURL:access ?: file.URLByDeletingLastPathComponent];
                return;
            }
        }
    }
    if (NMLOriginalWebViewControllerDecidePolicy) {
        NMLOriginalWebViewControllerDecidePolicy(self, selector, webView, navigationAction, decisionHandler);
    } else if (decisionHandler) {
        decisionHandler(WKNavigationActionPolicyAllow);
    }
}

static void NMLNotifyExternalWebViewClosed(id externalController) {
    SEL finishSel = NSSelectorFromString(@"safariViewControllerDidFinish:");
    if (externalController && [externalController respondsToSelector:finishSel]) {
        ((void (*)(id, SEL, id))objc_msgSend)(externalController, finishSel, nil);
    }
}

static void NMLPresentLocalWebViewForExternalController(id externalController, NSURL *file, NSURL *access) {
    UIViewController *presenter = NMLTopController(NMLKeyWindow().rootViewController);
    if (!presenter) {
        NMLNotifyExternalWebViewClosed(externalController);
        return;
    }

    Class webViewCtrlClass = NSClassFromString(@"WebViewController");
    if (webViewCtrlClass && [webViewCtrlClass isSubclassOfClass:UIViewController.class]) {
        UIViewController *controller = [[webViewCtrlClass alloc] init];
        SEL showNavSel = NSSelectorFromString(@"setShowNavigationBar:");
        if ([controller respondsToSelector:showNavSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(controller, showNavSel, YES);
        }
        SEL requestHideSel = NSSelectorFromString(@"setOnRequestHide:");
        __weak UIViewController *weakController = controller;
        void (^closeBlock)(void) = ^{
            UIViewController *strongController = weakController;
            UIViewController *host = strongController.presentingViewController;
            if (host) {
                [host dismissViewControllerAnimated:YES completion:^{
                    NMLNotifyExternalWebViewClosed(externalController);
                }];
            } else {
                NMLNotifyExternalWebViewClosed(externalController);
            }
        };
        if ([controller respondsToSelector:requestHideSel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(controller, requestHideSel, [closeBlock copy]);
        }
        controller.modalPresentationStyle = UIModalPresentationFullScreen;
        [controller loadViewIfNeeded];
        WKWebView *view = NMLWebViewFromController(controller);
        if (view) {
            NMLConfigureWebViewForLocalFiles(view);
            [view loadFileURL:file allowingReadAccessToURL:access ?: file.URLByDeletingLastPathComponent];
            [presenter presentViewController:controller animated:YES completion:nil];
            return;
        }
    }

    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    WKWebView *fallbackWebView = [[WKWebView alloc] initWithFrame:presenter.view.bounds configuration:config];
    fallbackWebView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    NMLConfigureWebViewForLocalFiles(fallbackWebView);
    UIViewController *fallbackVC = [UIViewController new];
    fallbackVC.view = fallbackWebView;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:fallbackVC];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    __weak UINavigationController *weakNav = nav;
    UIAction *closeAction = [UIAction actionWithHandler:^(__unused UIAction *action) {
        UINavigationController *strongNav = weakNav;
        UIViewController *host = strongNav.presentingViewController;
        if (host) {
            [host dismissViewControllerAnimated:YES completion:^{
                NMLNotifyExternalWebViewClosed(externalController);
            }];
        } else {
            NMLNotifyExternalWebViewClosed(externalController);
        }
    }];
    fallbackVC.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone primaryAction:closeAction];
    [fallbackWebView loadFileURL:file allowingReadAccessToURL:access ?: file.URLByDeletingLastPathComponent];
    [presenter presentViewController:nav animated:YES completion:nil];
}

static void NMLHookExternalWebViewControllerLoadURL(id self, SEL selector, id rawURL) {
    NSString *rawString = NMLRawURLString(rawURL);
    NSURL *candidate = [rawURL isKindOfClass:NSURL.class]
        ? (NSURL *)rawURL : NMLCandidateURLFromString(rawString);
    if (NMLIsMenuURL(candidate)) {
        NMLNotifyExternalWebViewClosed(self);
        NMLPresentModLoader();
        return;
    }
    if (!NMLRunningWithoutMods()) {
        NSURL *access = nil;
        NSURL *file = NMLLocalModWebURL(rawString, &access);
        if (file) {
            NMLPresentLocalWebViewForExternalController(self, file, access);
            return;
        }
    }
    NSString *scheme = candidate.scheme.lowercaseString;
    BOOL isValidWebURL = ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) &&
        candidate.host.length > 0;
    if (isValidWebURL) {
        if (NMLOriginalExternalWebViewControllerLoadURL) {
            NMLOriginalExternalWebViewControllerLoadURL(self, selector, candidate.absoluteString);
        }
        return;
    }
    if (scheme.length > 0 && ![scheme isEqualToString:@"file"] &&
        [UIApplication.sharedApplication canOpenURL:candidate]) {
        [UIApplication.sharedApplication openURL:candidate options:@{} completionHandler:nil];
    } else {
        NMLLog(@"WARNING: blocked unsupported or malformed URL in ExternalWebViewController: %@", rawString);
    }
    NMLNotifyExternalWebViewClosed(self);
}

static void NMLInstallUIKitHooks(void) {
    Class application = UIApplication.class;
    Method canOpen = class_getInstanceMethod(application, @selector(canOpenURL:));
    if (canOpen) NMLOriginalCanOpenURL = (decltype(NMLOriginalCanOpenURL))method_setImplementation(canOpen, (IMP)NMLCanOpenURL);

    SEL modernSelector = @selector(openURL:options:completionHandler:);
    Method modern = class_getInstanceMethod(application, modernSelector);
    if (modern) NMLOriginalOpenURLModern = (decltype(NMLOriginalOpenURLModern))method_setImplementation(modern, (IMP)NMLOpenURLModern);

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    SEL legacySelector = @selector(openURL:);
#pragma clang diagnostic pop
    Method legacy = class_getInstanceMethod(application, legacySelector);
    if (legacy) NMLOriginalOpenURLLegacy = (decltype(NMLOriginalOpenURLLegacy))method_setImplementation(legacy, (IMP)NMLOpenURLLegacy);

    Class webViewCtrlClass = NSClassFromString(@"WebViewController");
    if (webViewCtrlClass) {
        SEL loadURLSel = @selector(loadURL:);
        Method m = class_getInstanceMethod(webViewCtrlClass, loadURLSel);
        if (m) {
            NMLOriginalWebViewControllerLoadURL = (decltype(NMLOriginalWebViewControllerLoadURL))method_setImplementation(
                m, (IMP)NMLHookWebViewControllerLoadURL);
            NMLLog(@"Installed WebViewController loadURL: hook for file URL support");
        }

        SEL decidePolicySel = @selector(webView:decidePolicyForNavigationAction:decisionHandler:);
        Method decidePolicyMethod = class_getInstanceMethod(webViewCtrlClass, decidePolicySel);
        if (decidePolicyMethod) {
            NMLOriginalWebViewControllerDecidePolicy = (decltype(NMLOriginalWebViewControllerDecidePolicy))
                method_setImplementation(decidePolicyMethod, (IMP)NMLHookWebViewControllerDecidePolicy);
        }

        SEL failProvSel = @selector(webView:didFailProvisionalNavigation:withError:);
        Method failProvMethod = class_getInstanceMethod(webViewCtrlClass, failProvSel);
        if (failProvMethod) {
            NMLOriginalWebViewControllerDidFailProvisionalNavigation = (decltype(NMLOriginalWebViewControllerDidFailProvisionalNavigation))
                method_setImplementation(failProvMethod, (IMP)NMLHookWebViewControllerDidFailProvisionalNavigation);
        }

        SEL failNavSel = @selector(webView:didFailNavigation:withError:);
        Method failNavMethod = class_getInstanceMethod(webViewCtrlClass, failNavSel);
        if (failNavMethod) {
            NMLOriginalWebViewControllerDidFailNavigation = (decltype(NMLOriginalWebViewControllerDidFailNavigation))
                method_setImplementation(failNavMethod, (IMP)NMLHookWebViewControllerDidFailNavigation);
        }

        SEL finishNavSel = @selector(webView:didFinishNavigation:);
        Method finishNavMethod = class_getInstanceMethod(webViewCtrlClass, finishNavSel);
        if (finishNavMethod) {
            NMLOriginalWebViewControllerDidFinishNavigation = (decltype(NMLOriginalWebViewControllerDidFinishNavigation))
                method_setImplementation(finishNavMethod, (IMP)NMLHookWebViewControllerDidFinishNavigation);
        }
    }

    Class extWebViewCtrlClass = NSClassFromString(@"ExternalWebViewController");
    if (extWebViewCtrlClass) {
        SEL loadURLSel = @selector(loadURL:);
        Method m = class_getInstanceMethod(extWebViewCtrlClass, loadURLSel);
        if (m) {
            NMLOriginalExternalWebViewControllerLoadURL = (decltype(NMLOriginalExternalWebViewControllerLoadURL))method_setImplementation(
                m, (IMP)NMLHookExternalWebViewControllerLoadURL);
            NMLLog(@"Installed ExternalWebViewController loadURL: hook");
        }
    }

    Class wkWebViewClass = NSClassFromString(@"WKWebView");
    if (!wkWebViewClass) {
        dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_NOW);
        wkWebViewClass = NSClassFromString(@"WKWebView");
    }
    if (wkWebViewClass) {
        SEL loadRequestSel = @selector(loadRequest:);
        Method loadRequestMethod = class_getInstanceMethod(wkWebViewClass, loadRequestSel);
        if (loadRequestMethod) {
            NMLOriginalWKWebViewLoadRequest = (decltype(NMLOriginalWKWebViewLoadRequest))method_setImplementation(
                loadRequestMethod, (IMP)NMLHookWKWebViewLoadRequest);
            NMLLog(@"Installed WKWebView loadRequest: hook for local mod URLs");
        }

        SEL loadFileURLSel = @selector(loadFileURL:allowingReadAccessToURL:);
        Method loadFileURLMethod = class_getInstanceMethod(wkWebViewClass, loadFileURLSel);
        if (loadFileURLMethod) {
            NMLOriginalWKWebViewLoadFileURL = (decltype(NMLOriginalWKWebViewLoadFileURL))method_setImplementation(
                loadFileURLMethod, (IMP)NMLHookWKWebViewLoadFileURL);
            NMLLog(@"Installed WKWebView loadFileURL:allowingReadAccessToURL: hook");
        }
    }

    NMLInstallIncomingURLHooks();
}

static BOOL (*NMLOriginalSetupGame)(id, SEL, UIApplication *);

BOOL NMLGameStartIsDeferred(void) {
    return NMLGameStartup != NMLGameStartupState::Normal;
}

BOOL NMLStartDeferredGame(NSError **error) {
    if (NMLGameStartup != NMLGameStartupState::Waiting) {
        if (error) *error = NMLRestartError(26, NMLText(@"Close and reopen the app to try again."));
        return NO;
    }

    NMLModManager *manager = NMLModManager.sharedManager;
    NSArray *selection = NMLRecordLaunchPaths(manager);
    UIApplication *application = UIApplication.sharedApplication;
    id<UIApplicationDelegate> controller = NMLDeferredGameController;
    NMLDeferredGameController = nil;
    NMLGameStartup = NMLGameStartupState::Starting;
    NMLGameSetupStarted.store(true, std::memory_order_release);
    NMLLog(@"Starting game after confirmation in the shortcut mod loader");
    BOOL started = NO;
    @try {
        started = NMLOriginalSetupGame(controller, NSSelectorFromString(@"setupGame:"), application);
    } @catch (NSException *exception) {
        NMLLog(@"ERROR starting deferred game: %@", exception.reason);
    }
    if (!started) {
        NMLGameStartup = NMLGameStartupState::Failed;
        [NMLLaunchMenuWindow makeKeyAndVisible];
        if (error) *error = NMLRestartError(26, NMLText(@"Close and reopen the app to try again."));
        return NO;
    }

    manager.appliedSelection = selection;
    NMLGameStartup = NMLGameStartupState::Normal;
    NMLLaunchMenuWindow.hidden = YES;
    NMLLaunchMenuWindow = nil;
    if (application.applicationState == UIApplicationStateActive) {
        [controller applicationDidBecomeActive:application];
    }
    return YES;
}

static UIWindow *NMLCreateLaunchMenuWindow(void) {
    UIWindowScene *targetScene = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        if (scene.activationState == UISceneActivationStateForegroundActive) {
            targetScene = (UIWindowScene *)scene;
            break;
        }
        if (!targetScene && scene.activationState == UISceneActivationStateForegroundInactive) {
            targetScene = (UIWindowScene *)scene;
        }
    }
    if (!targetScene) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:UIWindowScene.class]) {
                targetScene = (UIWindowScene *)scene;
                break;
            }
        }
    }
    if (targetScene) {
        UIWindow *window = [[UIWindow alloc] initWithWindowScene:targetScene];
        window.frame = targetScene.coordinateSpace.bounds;
        return window;
    }
    return [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
}

static BOOL NMLSetupGame(id self, SEL selector, UIApplication *application) {
    if (NMLGameStartup == NMLGameStartupState::Requested) {
        NMLGameStartup = NMLGameStartupState::Waiting;
        NMLDeferredGameController = self;
        NMLLaunchMenuWindow = NMLCreateLaunchMenuWindow();
        NMLLaunchMenuWindow.rootViewController = NMLCreateModLoaderNavigationController();
        [NMLLaunchMenuWindow makeKeyAndVisible];
        NMLLog(@"Deferred game setup for the Manage mods shortcut");
        return YES;
    }
    if (NMLGameStartIsDeferred()) return YES;
    NMLGameSetupStarted.store(true, std::memory_order_release);
    NMLModManager *manager = NMLModManager.sharedManager;
    NSArray *selection;
    @autoreleasepool {
        [manager preparePatchedResources];
        selection = NMLRecordLaunchPaths(manager);
        NMLPathHooksReady.store(true, std::memory_order_release);
        NMLLog(@"Resource path hooks ready before AppController setupGame:");
    }
    BOOL started = NMLOriginalSetupGame && NMLOriginalSetupGame(self, selector, application);
    if (started) manager.appliedSelection = selection;
    return started;
}

static BOOL NMLInstallGameSetupHook(void) {
    Class appController = NSClassFromString(@"AppController");
    SEL selector = NSSelectorFromString(@"setupGame:");
    Method method = appController ? class_getInstanceMethod(appController, selector) : NULL;
    if (!method) return NO;
    NMLOriginalSetupGame = (decltype(NMLOriginalSetupGame))method_setImplementation(method, (IMP)NMLSetupGame);
    return NMLOriginalSetupGame != NULL;
}

static BOOL NMLInstallDeferredGameLifecycleHooks(void) {
    Dl_info image = {};
    if (!dladdr((const void *)NMLOriginalSetupGame, &image) || !image.dli_fbase) return NO;

    Class appController = NSClassFromString(@"AppController");
    SEL selectors[] = {
        @selector(applicationDidBecomeActive:),
        @selector(applicationWillResignActive:),
        @selector(applicationWillEnterForeground:),
        @selector(applicationDidEnterBackground:),
        @selector(applicationWillTerminate:),
    };
    for (SEL selector : selectors) {
        if (!class_getInstanceMethod(appController, selector)) return NO;
    }
    for (SEL selector : selectors) {
        Method method = class_getInstanceMethod(appController, selector);
        using LifecycleMethod = void (*)(id, SEL, UIApplication *);
        auto original = (LifecycleMethod)method_getImplementation(method);
        IMP replacement = imp_implementationWithBlock(^(id controller, UIApplication *application) {
            if (!NMLGameStartIsDeferred()) original(controller, selector, application);
        });
        method_setImplementation(method, replacement);
    }
    return YES;
}

// Null's Brawl 70.877
static constexpr uintptr_t NMLGameMainSlotOffset = 0x1273510;
static constexpr uintptr_t NMLRequestReloadOffset = 0x4EA58C;
static constexpr uintptr_t NMLCSVLoadFunctionOffset = 0xA0997C;
static constexpr uintptr_t NMLAssetManagerSlotOffset = 0x12743A0;
static constexpr uintptr_t NMLAssetManagerLifetimeMutexOffset = 0x12743A8;
static constexpr uintptr_t NMLSoundManagerSlotOffset = 0x1274250;
static constexpr uintptr_t NMLStopMusicOffset = 0x9D2FC0;
static constexpr uintptr_t NMLStopAllSoundsOffset = 0x9D48E8;
static constexpr uintptr_t NMLAssetMapEraseNodeOffset = 0xA11A1C;
static constexpr uintptr_t NMLUnloadResourceOffset = 0xCA9728;
static constexpr uintptr_t NMLResourceExistsOffset = 0xCA998C;
static constexpr uintptr_t NMLAssetMapFirstNodeOffset = 16;
static constexpr uintptr_t NMLAssetMapSizeOffset = 24;
static constexpr uintptr_t NMLAssetMapMutexOffset = 40;
static constexpr uintptr_t NMLAssetMapNodeKeyOffset = 16;
static NSSet<NSString *> *NMLPendingInvalidationPaths;
static NSSet<NSString *> *NMLPendingNextPaths;
static NSSet<NSString *> *NMLRetryInvalidationPaths;
static BOOL NMLBoundaryTimedOut;
static NSArray *NMLPendingSelection;
static BOOL NMLPendingReloadWithoutMods;
static std::atomic_bool NMLReloadBoundaryArmed{false};
static std::atomic_bool NMLReloadTrackExit{false};
static BOOL NMLReloadBoundaryHookInstalled = NO;
static BOOL NMLNativeReloadQueued = NO;
static BOOL NMLReloadInFlight = NO;
static uint64_t NMLReloadSequence = 0;
static std::atomic<IMP> NMLOriginalSentryAddBreadcrumb{nullptr};

static BOOL NMLInvalidateResourceRegistryEntries(NSSet<NSString *> *paths, NSError **error);
static void NMLSentryAddBreadcrumb(id self, SEL selector, id breadcrumb);

NSErrorDomain const NMLRestartErrorDomain = @"nml.restart";

static uintptr_t NMLMainExecutableBase(void) {
    static std::atomic<uintptr_t> cachedBase{0};
    uintptr_t existing = cachedBase.load(std::memory_order_acquire);
    if (existing != 0) return existing;

    uintptr_t resolved = 0;
    Dl_info symbolInfo = {};
    if (NMLOriginalSetupGame && dladdr((const void *)NMLOriginalSetupGame, &symbolInfo) != 0 && symbolInfo.dli_fbase) {
        resolved = (uintptr_t)symbolInfo.dli_fbase;
    }
    if (resolved == 0) {
        Class appController = NSClassFromString(@"AppController");
        if (appController && dladdr((__bridge const void *)appController, &symbolInfo) != 0 && symbolInfo.dli_fbase) {
            resolved = (uintptr_t)symbolInfo.dli_fbase;
        }
    }
    if (resolved == 0) {
        NSString *executablePath = NSBundle.mainBundle.executablePath;
        if (executablePath.length) {
            const char *execPathStr = executablePath.UTF8String;
            char expectedReal[PATH_MAX];
            const char *expectedResolved = (execPathStr && realpath(execPathStr, expectedReal)) ? expectedReal : nullptr;
            uint32_t count = _dyld_image_count();
            for (uint32_t i = 0; i < count; i++) {
                const char *imageName = _dyld_get_image_name(i);
                if (!imageName) continue;
                if ((execPathStr && strcmp(imageName, execPathStr) == 0) ||
                    (expectedResolved && strcmp(imageName, expectedResolved) == 0)) {
                    resolved = (uintptr_t)_dyld_get_image_header(i);
                    break;
                }
                if (expectedResolved) {
                    char imageReal[PATH_MAX];
                    if (realpath(imageName, imageReal) && strcmp(imageReal, expectedResolved) == 0) {
                        resolved = (uintptr_t)_dyld_get_image_header(i);
                        break;
                    }
                }
            }
        }
    }
    BOOL isLiveContainer = dlsym(RTLD_DEFAULT, "litehook_rebind_symbol") != nullptr;
    if (resolved == 0 && !isLiveContainer) {
        uint32_t count = _dyld_image_count();
        for (uint32_t i = 0; i < count; i++) {
            const struct mach_header *header = _dyld_get_image_header(i);
            if (header && header->filetype == MH_EXECUTE) {
                resolved = (uintptr_t)header;
                break;
            }
        }
        if (resolved == 0) {
            resolved = (uintptr_t)_dyld_get_image_header(0);
        }
    }
    if (resolved != 0) {
        uintptr_t expected = 0;
        if (!cachedBase.compare_exchange_strong(expected, resolved, std::memory_order_acq_rel)) {
            return expected;
        }
    }
    return resolved;
}

static NSError *NMLRestartError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:NMLRestartErrorDomain code:code userInfo:@{
        NSLocalizedDescriptionKey: description
    }];
}

BOOL NMLIsNativeBuildMismatchError(NSError *error) {
    return [error.domain isEqualToString:NMLRestartErrorDomain] && error.code == 9;
}

static BOOL NMLImageContainsRange(uintptr_t base, uintptr_t offset, size_t length) {
    if (!base || !length || offset > UINTPTR_MAX - base || length - 1 > UINTPTR_MAX - (base + offset)) {
        return NO;
    }
    Dl_info first = {};
    Dl_info last = {};
    uintptr_t address = base + offset;
    return dladdr((const void *)address, &first) != 0 &&
        dladdr((const void *)(address + length - 1), &last) != 0 &&
        (uintptr_t)first.dli_fbase == base && (uintptr_t)last.dli_fbase == base;
}

static BOOL NMLInstallReloadBoundaryHook(NSError **error) {
    {
        std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
        if (NMLReloadBoundaryHookInstalled) return YES;

        Class sentrySDK = NSClassFromString(@"Sentry.SentrySDK");
        SEL selector = NSSelectorFromString(@"addBreadcrumb:");
        Method method = sentrySDK ? class_getClassMethod(sentrySDK, selector) : NULL;
        if (!method) {
            if (error) *error = NMLRestartError(15,
                NMLText(@"The pre-CSV Sentry boundary is unavailable in this client."));
            return NO;
        }

        IMP original = method_getImplementation(method);
        if (!original) {
            if (error) *error = NMLRestartError(16,
                NMLText(@"The pre-CSV Sentry boundary could not be installed."));
            return NO;
        }
        NMLOriginalSentryAddBreadcrumb.store(original, std::memory_order_release);
        method_setImplementation(method, (IMP)NMLSentryAddBreadcrumb);
        NMLReloadBoundaryHookInstalled = YES;
    }
    NMLLog(@"Installed code-signing-safe pre-CSV reload boundary through Sentry breadcrumb dispatch");
    return YES;
}

BOOL NMLCanRequestGameReload(NSError **error) {
    uintptr_t base = NMLMainExecutableBase();
    struct NativeFunctionPrefix {
        const char *name;
        uintptr_t offset;
        uint8_t bytes[16];
    };
    static const NativeFunctionPrefix expectedPrefixes[] = {
        { "GameMain reload", NMLRequestReloadOffset,
            { 0x28, 0x00, 0x80, 0x52, 0x08, 0x74, 0x06, 0x39,
              0x08, 0x44, 0x03, 0x39, 0x00, 0x00, 0x80, 0x52 } },
        { "asset-map erase", NMLAssetMapEraseNodeOffset,
            { 0xFF, 0x03, 0x01, 0xD1, 0xF4, 0x4F, 0x02, 0xA9,
              0xFD, 0x7B, 0x03, 0xA9, 0xFD, 0xC3, 0x00, 0x91 } },
        { "resource unload", NMLUnloadResourceOffset,
            { 0xFF, 0xC3, 0x00, 0xD1, 0xF4, 0x4F, 0x01, 0xA9,
              0xFD, 0x7B, 0x02, 0xA9, 0xFD, 0x83, 0x00, 0x91 } },
        { "resource lookup", NMLResourceExistsOffset,
            { 0xFF, 0xC3, 0x01, 0xD1, 0xF8, 0x5F, 0x03, 0xA9,
              0xF6, 0x57, 0x04, 0xA9, 0xF4, 0x4F, 0x05, 0xA9 } },
        { "stop music", NMLStopMusicOffset,
            { 0x08, 0x20, 0x40, 0xB9, 0x08, 0x02, 0x00, 0x34,
              0xF4, 0x4F, 0xBE, 0xA9, 0xFD, 0x7B, 0x01, 0xA9 } },
        { "stop sounds", NMLStopAllSoundsOffset,
            { 0xF8, 0x5F, 0xBC, 0xA9, 0xF6, 0x57, 0x01, 0xA9,
              0xF4, 0x4F, 0x02, 0xA9, 0xFD, 0x7B, 0x03, 0xA9 } },
        { "CSV loader", NMLCSVLoadFunctionOffset,
            { 0xFF, 0x03, 0x02, 0xD1, 0xFC, 0x6F, 0x02, 0xA9,
              0xFA, 0x67, 0x03, 0xA9, 0xF8, 0x5F, 0x04, 0xA9 } }
    };
    for (const NativeFunctionPrefix &expected : expectedPrefixes) {
        if (!NMLImageContainsRange(base, expected.offset, sizeof(expected.bytes)) ||
            memcmp((const void *)(base + expected.offset), expected.bytes, sizeof(expected.bytes)) != 0) {
            NMLLog(@"ERROR native function verification failed for %s at +0x%llX", expected.name,
                (unsigned long long)expected.offset);
            if (error) *error = NMLRestartError(9,
                NMLText(@"The native function verification failed. The Mod Loader may be running on an unsupported game version. Exit and reopen the game to apply your modifications."));
            return NO;
        }
    }
    if (!NMLInstallReloadBoundaryHook(error)) return NO;
    if (!*(void **)(base + NMLGameMainSlotOffset)) {
        if (error) *error = NMLRestartError(10, NMLText(@"GameMain is not ready yet."));
        return NO;
    }
    {
        auto *lifetimeMutex = reinterpret_cast<std::shared_mutex *>(base + NMLAssetManagerLifetimeMutexOffset);
        std::shared_lock<std::shared_mutex> guard(*lifetimeMutex);
        if (!*(void **)(base + NMLAssetManagerSlotOffset)) {
            if (error) *error = NMLRestartError(11, NMLText(@"GameAssetManager is not ready yet."));
            return NO;
        }
    }
    if (!*(void **)(base + NMLSoundManagerSlotOffset)) {
        if (error) *error = NMLRestartError(19, NMLText(@"SoundManager is not ready yet."));
        return NO;
    }
    return YES;
}

static NSString *NMLAssetMapKey(void *node) {
    const uint8_t *value = (const uint8_t *)node + NMLAssetMapNodeKeyOffset;
    int32_t length = 0;
    memcpy(&length, value + 4, sizeof(length));
    if (length < 0 || length > 1024 * 1024) return nil;
    const char *bytes = nullptr;
    if (length >= 8) memcpy(&bytes, value + 8, sizeof(bytes));
    else bytes = (const char *)(value + 8);
    if (!bytes && length != 0) return nil;
    return [[NSString alloc] initWithBytes:bytes length:(NSUInteger)length encoding:NSUTF8StringEncoding];
}

static BOOL NMLAssetKeyMatchesPaths(NSString *key, NSSet<NSString *> *paths) {
    NSString *relative = [key hasPrefix:@"asset:/"] ? [key substringFromIndex:7] : key;
    NSString *normalized = relative.precomposedStringWithCanonicalMapping.lowercaseString;
    if ([paths containsObject:normalized]) return YES;
    NSRange variant = [normalized rangeOfString:@"#"];
    return variant.location != NSNotFound &&
        [paths containsObject:[normalized substringToIndex:variant.location]];
}

static BOOL NMLInvalidateResourceRegistryEntries(NSSet<NSString *> *paths, NSError **error) {
    if (!paths.count) return YES;

    uintptr_t base = NMLMainExecutableBase();
    using ResourceExistsFunction = bool (*)(const char *);
    using UnloadResourceFunction = void (*)(const char *);
    ResourceExistsFunction resourceExists =
        (ResourceExistsFunction)(base + NMLResourceExistsOffset);
    UnloadResourceFunction unloadResource =
        (UnloadResourceFunction)(base + NMLUnloadResourceOffset);
    NSMutableArray<NSString *> *removed = [NSMutableArray array];

    NSArray<NSString *> *orderedPaths =
        [paths.allObjects sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *path in orderedPaths) {
        const char *utf8 = path.UTF8String;
        if (!utf8 || !resourceExists(utf8)) continue;
        unloadResource(utf8);
        if (resourceExists(utf8)) {
            if (error) {
                *error = NMLRestartError(18,
                    NMLFormat(@"The game resource registry retained '%@' after unloading it.", path));
            }
            return NO;
        }
        [removed addObject:path];
    }

    NMLLog(@"Invalidated %lu resource-registry entr%@ for %lu changed resource path(s): %@",
        (unsigned long)removed.count, removed.count == 1 ? @"y" : @"ies",
        (unsigned long)paths.count, removed.count ? [removed componentsJoinedByString:@", "] : @"none were resident");
    return YES;
}

static BOOL NMLInvalidateGameResources(NSMutableSet<NSString *> *paths, NSError **error) {
    if (!paths.count) {
        NMLLog(@"No changed resource paths require GameAssetManager cache invalidation");
        return YES;
    }

    uintptr_t base = NMLMainExecutableBase();
    auto *lifetimeMutex = reinterpret_cast<std::shared_mutex *>(base + NMLAssetManagerLifetimeMutexOffset);
    std::shared_lock<std::shared_mutex> lifetimeGuard(*lifetimeMutex);
    void *manager = *(void **)(base + NMLAssetManagerSlotOffset);
    if (!manager) {
        if (error) *error = NMLRestartError(11, NMLText(@"GameAssetManager is not ready yet."));
        return NO;
    }
    using EraseNodeFunction = void *(*)(void *, void *);
    EraseNodeFunction eraseNode = (EraseNodeFunction)(base + NMLAssetMapEraseNodeOffset);
    std::recursive_mutex *mutex = (std::recursive_mutex *)((uint8_t *)manager + NMLAssetMapMutexOffset);
    NSMutableArray<NSString *> *removed = [NSMutableArray array];

    {
        std::lock_guard<std::recursive_mutex> guard(*mutex);
        uint64_t declaredSize = 0;
        memcpy(&declaredSize, (uint8_t *)manager + NMLAssetMapSizeOffset, sizeof(declaredSize));
        if (declaredSize > 100000) {
            if (error) *error = NMLRestartError(13, NMLText(@"GameAssetManager cache metadata is invalid."));
            return NO;
        }
        void *node = *(void **)((uint8_t *)manager + NMLAssetMapFirstNodeOffset);
        uint64_t visited = 0;
        while (node && visited++ < declaredSize) {
            void *next = *(void **)node;
            NSString *key = NMLAssetMapKey(node);
            if (key && NMLAssetKeyMatchesPaths(key, paths)) {
                eraseNode(manager, node);
                [removed addObject:key];
                [paths addObject:key];
                NSRange variant = [key rangeOfString:@"#"];
                NSString *baseKey = variant.location != NSNotFound ? [key substringToIndex:variant.location] : key;
                [paths addObject:baseKey];
                if ([baseKey hasPrefix:@"asset:/"]) {
                    [paths addObject:[baseKey substringFromIndex:7]];
                }
            }
            node = next;
        }
        if (node) {
            if (error) *error = NMLRestartError(14, NMLText(@"GameAssetManager cache traversal did not terminate safely."));
            return NO;
        }
        if (!NMLInvalidateResourceRegistryEntries(paths, error)) return NO;
    }
    NMLLog(@"Invalidated %lu GameAssetManager cache entr%@ for %lu changed resource path(s): %@",
        (unsigned long)removed.count, removed.count == 1 ? @"y" : @"ies",
        (unsigned long)paths.count, removed.count ? [removed componentsJoinedByString:@", "] : @"none were resident");
    return YES;
}

static void NMLSentryAddBreadcrumb(id self, SEL selector, id breadcrumb) {
    if (NMLReloadBoundaryArmed.load(std::memory_order_acquire) ||
        NMLReloadTrackExit.load(std::memory_order_acquire)) {
        @autoreleasepool {
            NSString *message = nil;
            @try {
                if ([breadcrumb respondsToSelector:NSSelectorFromString(@"message")]) {
                    message = [breadcrumb valueForKey:@"message"];
                }
            } @catch (__unused NSException *exception) {}

            if ([message isEqualToString:@"CSV files loading started"]) {
                NSSet<NSString *> *paths = nil;
                NSSet<NSString *> *nextPaths = nil;
                NSArray *selection = nil;
                {
                    std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
                    if (NMLReloadBoundaryArmed.load(std::memory_order_relaxed)) {
                        paths = NMLPendingInvalidationPaths;
                        nextPaths = NMLPendingNextPaths;
                        selection = NMLPendingSelection;
                        NMLReloadBoundaryArmed.store(false, std::memory_order_release);
                    }
                }

                if (paths) {
                    NSError *error = nil;
                    NSMutableSet *registryPaths = [paths mutableCopy];
                    BOOL success = NMLInvalidateGameResources(registryPaths, &error);
                    BOOL shouldUpdateAppliedSelection = NO;
                    {
                        std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
                        if (NMLPendingInvalidationPaths == paths) {
                            if (success) NMLPublishedResourcePaths = nextPaths;
                            NMLRetryInvalidationPaths = success ? nil : [registryPaths copy];
                            NMLPendingNextPaths = nil;
                            NMLPendingSelection = nil;
                            NMLPendingInvalidationPaths = nil;
                            NMLPendingReloadWithoutMods = NO;
                            shouldUpdateAppliedSelection = YES;
                        }
                    }
                    if (shouldUpdateAppliedSelection) {
                        NMLModManager.sharedManager.appliedSelection = success ? selection : nil;
                    }
                    if (success) NMLLog(@"Invalidated changed resources at the safe pre-CSV boundary");
                    else NMLLog(@"ERROR invalidating resources at the pre-CSV boundary: %@", error);
                }
            } else if ([message isEqualToString:@"exit reloadGameInternal"]) {
                BOOL completedReload = NO;
                {
                    std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
                    if (NMLReloadTrackExit.exchange(false, std::memory_order_acq_rel)) {
                        NMLReloadBoundaryArmed.store(false, std::memory_order_release);
                        NMLReloadInFlight = NO;
                        completedReload = YES;
                    }
                }
                if (completedReload) {
                    NMLLog(@"Native GameMain reload finished at exit reloadGameInternal");
                }
            }
        }
    }

    IMP original = NMLOriginalSentryAddBreadcrumb.load(std::memory_order_acquire);
    if (original) reinterpret_cast<void (*)(id, SEL, id)>(original)(self, selector, breadcrumb);
}

static BOOL NMLPrepareGameReload(BOOL withoutMods, NSError **error) {
    if (![NSThread isMainThread]) {
        if (error) *error = NMLRestartError(5, NMLText(@"The game restart must be requested from the main thread."));
        return NO;
    }
    if (!NMLCanRequestGameReload(error)) return NO;
    {
        std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
        if (NMLNativeReloadQueued || NMLReloadInFlight) {
            if (error) *error = NMLRestartError(20, NMLText(@"A native game restart is already queued."));
            return NO;
        }
    }
    NMLModManager *manager = [NMLModManager sharedManager];
    [manager waitForPendingReloads];
    NSArray *selection = @[];
    NSSet<NSString *> *nextPaths = withoutMods ? [NSSet set] :
        [manager activeResourcePathsForCacheInvalidationWithSelection:&selection];
    std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
    if (NMLNativeReloadQueued || NMLReloadInFlight ||
        (NMLPendingInvalidationPaths &&
         !(NMLBoundaryTimedOut && NMLReloadBoundaryArmed.load(std::memory_order_relaxed)))) {
        if (error) *error = NMLRestartError(20, NMLText(@"A native game restart is already queued."));
        return NO;
    }
    NSMutableSet<NSString *> *changedPaths = [NSMutableSet setWithSet:NMLPublishedResourcePaths ?: [NSSet set]];
    if (NMLRetryInvalidationPaths) [changedPaths unionSet:NMLRetryInvalidationPaths];
    [changedPaths unionSet:nextPaths];
    NMLReloadBoundaryArmed.store(false, std::memory_order_release);
    NMLReloadTrackExit.store(false, std::memory_order_release);
    NMLBoundaryTimedOut = NO;
    NMLPendingInvalidationPaths = [changedPaths copy];
    NMLPendingNextPaths = nextPaths;
    NMLPendingSelection = selection;
    NMLPendingReloadWithoutMods = withoutMods;
    return YES;
}

BOOL NMLPrepareNativeGameReload(NSError **error) {
    return NMLPrepareGameReload(NO, error);
}

void NMLCancelGameReload(void) {
    std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
    NMLNativeReloadQueued = NO;
    if (!NMLReloadInFlight) {
        NMLPendingInvalidationPaths = nil;
        NMLPendingNextPaths = nil;
        NMLPendingSelection = nil;
        NMLPendingReloadWithoutMods = NO;
        NMLReloadBoundaryArmed.store(false, std::memory_order_release);
        NMLReloadTrackExit.store(false, std::memory_order_release);
    }
}

BOOL NMLBeginGameReloadDrain(dispatch_block_t completion, NSError **error) {
    if (![NSThread isMainThread]) {
        if (error) *error = NMLRestartError(5, NMLText(@"The game restart must be requested from the main thread."));
        return NO;
    }
    if (!NMLCanRequestGameReload(error)) return NO;

    {
        std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
        if (NMLNativeReloadQueued || NMLReloadInFlight) {
            if (error) *error = NMLRestartError(20, NMLText(@"A native game restart is already queued."));
            return NO;
        }
        NMLNativeReloadQueued = YES;
    }

    uintptr_t base = NMLMainExecutableBase();
    void *soundManager = *(void **)(base + NMLSoundManagerSlotOffset);
    using SoundManagerFunction = void (*)(void *);
    SoundManagerFunction stopMusic = (SoundManagerFunction)(base + NMLStopMusicOffset);
    SoundManagerFunction stopAllSounds = (SoundManagerFunction)(base + NMLStopAllSoundsOffset);
    stopMusic(soundManager);
    stopAllSounds(soundManager);

    NMLLog(@"Stopped music and sound effects; draining native audio callbacks before reload");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (completion) completion();
    });
    return YES;
}

BOOL NMLCommitGameReload(NSError **error) {
    if (![NSThread isMainThread]) {
        if (error) *error = NMLRestartError(5, NMLText(@"The game restart must be requested from the main thread."));
        return NO;
    }
    BOOL withoutMods = NO;
    {
        std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
        if (NMLReloadInFlight) {
            if (error) *error = NMLRestartError(20, NMLText(@"A native game restart is already queued."));
            return NO;
        }
        if (!NMLNativeReloadQueued) {
            if (error) *error = NMLRestartError(21, NMLText(@"The game restart has not finished preparing."));
            return NO;
        }
        withoutMods = NMLPendingReloadWithoutMods;
    }
    if (!NMLCanRequestGameReload(error)) {
        NMLCancelGameReload();
        return NO;
    }
    uintptr_t base = NMLMainExecutableBase();
    void *gameMain = *(void **)(base + NMLGameMainSlotOffset);
    if (!gameMain) {
        NMLCancelGameReload();
        if (error) *error = NMLRestartError(10, NMLText(@"GameMain is not ready yet."));
        return NO;
    }
    using RequestReloadFunction = void (*)(void *);
    RequestReloadFunction requestReload = (RequestReloadFunction)(base + NMLRequestReloadOffset);
    if (withoutMods) {
        NMLModManager *manager = NMLModManager.sharedManager;
        if (![manager prepareManagedUIResourcesWithMods:NO error:error]) {
            NMLCancelGameReload();
            return NO;
        }
        [manager startWithoutModsWaitingForIndex:NO];
    }
    NSSet *requestPaths = nil;
    uint64_t seq = 0;
    {
        std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
        requestPaths = NMLPendingInvalidationPaths;
        seq = ++NMLReloadSequence;
        NMLNativeReloadQueued = NO;
        NMLReloadInFlight = YES;
        NMLReloadBoundaryArmed.store(true, std::memory_order_release);
        NMLReloadTrackExit.store(true, std::memory_order_release);
    }
    requestReload(gameMain);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        BOOL timedOutCSV = NO;
        BOOL timedOutExit = NO;
        {
            std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
            if (NMLReloadSequence != seq || !NMLReloadInFlight) return;
            timedOutCSV = NMLReloadBoundaryArmed.exchange(false, std::memory_order_acq_rel);
            timedOutExit = NMLReloadTrackExit.exchange(false, std::memory_order_acq_rel);
            NMLReloadInFlight = NO;
            if (timedOutCSV) {
                NMLBoundaryTimedOut = YES;
                NMLRetryInvalidationPaths = requestPaths;
                NMLPendingInvalidationPaths = nil;
                NMLPendingNextPaths = nil;
                NMLPendingSelection = nil;
                NMLPendingReloadWithoutMods = NO;
            }
        }
        if (timedOutCSV) {
            NMLModManager.sharedManager.appliedSelection = nil;
            NMLLog(@"Timed out waiting for the CSV reload boundary; retaining paths for retry");
        } else if (timedOutExit) {
            NMLLog(@"Timed out waiting for exit reloadGameInternal; releasing reload lock");
        }
    });
    NMLLog(@"Queued native GameMain reload with font refresh; targeted invalidation is armed at the CSV boundary");
    return YES;
}

static BOOL NMLSafeModeReloadScheduled;
static id NMLSafeModeActivationObserver;

static void NMLFinishSafeModeReload(NSError *error) {
    NMLSafeModeReloadScheduled = NO;
    if (!error) {
        UIViewController *root = NMLKeyWindow().rootViewController;
        for (UIViewController *vc = root.presentedViewController; vc; vc = vc.presentedViewController) {
            if ([vc isKindOfClass:UINavigationController.class] &&
                [((UINavigationController *)vc).viewControllers.firstObject isKindOfClass:NMLMenuViewController.class]) {
                UIViewController *presenter = vc.presentingViewController ?: root;
                [presenter dismissViewControllerAnimated:YES completion:nil];
                break;
            }
        }
        return;
    }

    NMLLog(@"ERROR reloading the game without mods: %@", error);
    UIViewController *presenter = NMLTopController(NMLKeyWindow().rootViewController);
    if (NMLIsNativeBuildMismatchError(error)) {
        NMLModManager.sharedManager.skipModsOnNextLaunch = YES;
        if (presenter) NMLShowMessage(presenter, NMLText(@"Run without mods next time"),
            NMLText(@"Close and reopen the game to run without mods once. Your selection is saved."));
    } else if (presenter) {
        NMLShowGameReloadError(presenter, error);
    }
}

static void NMLRunSafeModeReload(NSUInteger retriesLeft) {
    NSError *error = nil;
    if (!NMLPrepareGameReload(YES, &error)) {
        BOOL waitingForGame = [error.domain isEqualToString:NMLRestartErrorDomain] &&
            (error.code == 10 || error.code == 11 || error.code == 19 || error.code == 20);
        if (waitingForGame && retriesLeft) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                NMLRunSafeModeReload(retriesLeft - 1);
            });
        } else {
            NMLFinishSafeModeReload(error);
        }
        return;
    }

    NMLLog(@"Preparing soft reload without mods from the Home Screen shortcut");
    BOOL drainStarted = NMLBeginGameReloadDrain(^{
        NSError *commitError = nil;
        @try {
            if (!NMLCommitGameReload(&commitError)) NMLCancelGameReload();
        } @catch (NSException *exception) {
            NMLCancelGameReload();
            commitError = NMLRestartError(3, exception.reason ?: NMLText(@"Unknown error"));
        }
        NMLFinishSafeModeReload(commitError);
    }, &error);
    if (!drainStarted) {
        NMLCancelGameReload();
        NMLFinishSafeModeReload(error);
    }
}

static void NMLQueueSafeModeReload(void) {
    NSArray *appliedSelection = NMLModManager.sharedManager.appliedSelection;
    if (NMLSafeModeReloadScheduled ||
        (NMLRunningWithoutMods() && appliedSelection && !appliedSelection.count)) return;
    {
        std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
        if (NMLPendingReloadWithoutMods && !NMLBoundaryTimedOut) return;
    }

    NMLSafeModeReloadScheduled = YES;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
        dispatch_async(dispatch_get_main_queue(), ^{ NMLRunSafeModeReload(60); });
    } else {
        NMLSafeModeActivationObserver = [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(__unused NSNotification *notification) {
                [NSNotificationCenter.defaultCenter removeObserver:NMLSafeModeActivationObserver];
                NMLSafeModeActivationObserver = nil;
                dispatch_async(dispatch_get_main_queue(), ^{ NMLRunSafeModeReload(60); });
            }];
    }
}

static thread_local BOOL NMLResolvingPath = NO;

static inline char NMLASCIILower(char c) {
    return (c >= 'A' && c <= 'Z') ? (char)(c + ('a' - 'A')) : c;
}

static BOOL NMLContainsASCIIInsensitive(const char *haystack, const char *needle) {
    if (!haystack || !needle || !needle[0]) return NO;
    char first = NMLASCIILower(needle[0]);
    size_t needleLen = strlen(needle);
    for (const char *p = haystack; *p; ++p) {
        if (NMLASCIILower(*p) != first) continue;
        size_t i = 1;
        while (i < needleLen && p[i] && NMLASCIILower(p[i]) == NMLASCIILower(needle[i])) {
            ++i;
        }
        if (i == needleLen) return YES;
    }
    return NO;
}

static BOOL NMLEndsWithASCIIInsensitive(const char *str, size_t strLen, const char *suffix) {
    size_t suffixLen = strlen(suffix);
    if (strLen < suffixLen) return NO;
    const char *tail = str + (strLen - suffixLen);
    for (size_t i = 0; i < suffixLen; ++i) {
        if (NMLASCIILower(tail[i]) != NMLASCIILower(suffix[i])) return NO;
    }
    return YES;
}

static BOOL NMLStartsWithASCIIInsensitive(const char *str, const char *prefix) {
    for (size_t i = 0; prefix[i]; ++i) {
        if (!str[i] || NMLASCIILower(str[i]) != NMLASCIILower(prefix[i])) return NO;
    }
    return YES;
}

static BOOL NMLPathIsInternalOrSystem(const char *path) {
    if (!path || !path[0]) return YES;
    if (path[0] == '/') {
        static const char *const systemPrefixes[] = {
            "/System/", "/usr/", "/Developer/", "/dev/", "/etc/", "/bin/", "/sbin/",
            "/private/etc/", "/private/var/db/", "/Library/Preferences/"
        };
        for (const char *prefix : systemPrefixes) {
            if (strncmp(path, prefix, strlen(prefix)) == 0) return YES;
        }
    }
    static const char *const internalSubstrings[] = {
        "/Documents/mods/", "/Documents/Inbox/", "/NullsModLoader/",
        "/NullsModLoaderCache/", "/NullsModLoaderIncoming/", "/gg.nulls.modloader/",
        "/.install-", "/.backup-"
    };
    for (const char *sub : internalSubstrings) {
        if (NMLContainsASCIIInsensitive(path, sub)) return YES;
    }
    static const char *const relativeInternalPrefixes[] = {
        "Documents/mods/", "Documents/Inbox/", "NullsModLoader/",
        "NullsModLoaderCache/", "NullsModLoaderIncoming/", "gg.nulls.modloader/"
    };
    const char *rel = path;
    while (rel[0] == '.' && rel[1] == '/') rel += 2;
    for (const char *prefix : relativeInternalPrefixes) {
        if (NMLStartsWithASCIIInsensitive(rel, prefix)) return YES;
    }
    size_t len = strlen(path);
    static const char *const internalSuffixes[] = {
        "/Documents/mods", "/Documents/Inbox", "/NullsModLoader",
        "/NullsModLoaderCache", "/NullsModLoaderIncoming", "/gg.nulls.modloader"
    };
    for (const char *suffix : internalSuffixes) {
        if (NMLEndsWithASCIIInsensitive(path, len, suffix)) return YES;
    }
    return NO;
}

static BOOL NMLPathMayBeOverridden(const char *path) {
    if (!path || NMLPathIsInternalOrSystem(path)) return NO;
    if (strstr(path, "/data/data/") || strstr(path, "/data/user/0/")) return YES;
    if (strchr(path, '\\') || NMLStartsWithASCIIInsensitive(path, "asset:") ||
        NMLStartsWithASCIIInsensitive(path, "/android_asset/")) return YES;
    if (path[0] == '/') {
        return strstr(path, "/update/") != nullptr ||
            strstr(path, "/updated/") != nullptr ||
            strstr(path, "/res/") != nullptr;
    }
    const char *p = path;
    while (p[0] == '.' && p[1] == '/') p += 2;
    if (!p[0] || p[0] == '.') return NO;
    if (strncmp(p, "../", 3) == 0 || strstr(p, "/../") != nullptr) return NO;
    size_t plen = strlen(p);
    if (plen >= 3 && strcmp(p + plen - 3, "/..") == 0) return NO;
    return YES;
}

static NSCache<NSString *, id> *NMLResolvedPathCache(void) {
    static NSCache<NSString *, id> *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [NSCache new];
        cache.countLimit = 8192;
    });
    return cache;
}

static const char *NMLResolvePath(const char *path, char resolved[PATH_MAX]) {
    if (!path || !NMLPathHooksReady.load(std::memory_order_acquire) ||
        NMLRunningWithoutMods() || NMLResolvingPath || NMLLoggingIsActive() || NMLModManagerIsInitializing() ||
        !NMLPathMayBeOverridden(path)) return path;
    NMLResolvingPath = YES;
    @autoreleasepool {
        NSString *original = [NSString stringWithUTF8String:path];
        static std::atomic<NSUInteger> cachedGeneration{0};
        NSUInteger generation = NMLModManagerResourceGeneration();
        NSUInteger previousGeneration = cachedGeneration.exchange(generation, std::memory_order_acq_rel);
        NSCache<NSString *, id> *cache = NMLResolvedPathCache();
        if (previousGeneration != generation) [cache removeAllObjects];
        NSString *cacheKey = original
            ? [original stringByAppendingFormat:@"|%lu", (unsigned long)generation] : nil;
        id cached = cacheKey ? [cache objectForKey:cacheKey] : nil;
        if (cached) {
            if (cached == NSNull.null) {
                NMLResolvingPath = NO;
                return path;
            }
            if ([(NSString *)cached getFileSystemRepresentation:resolved maxLength:PATH_MAX] &&
                access(resolved, R_OK) == 0) {
                NMLResolvingPath = NO;
                return resolved;
            }
            if (cacheKey) [cache removeObjectForKey:cacheKey];
        }
        BOOL transformed = NO;
        if (original && [original.lowercaseString hasPrefix:@"/android_asset/"]) {
            original = [@"asset:/" stringByAppendingString:[original substringFromIndex:15]];
            transformed = YES;
        } else if (original && ([original containsString:@"/data/data/"] || [original containsString:@"/data/user/0/"])) {
            original = NMLTransformAndroidPath(original, nil, [NMLModManager sharedManager].modsDirectoryURL);
            transformed = YES;
        } else if (original && [original hasPrefix:@"/"]) {
            if (!NMLIsGameResourceFilePath(original)) {
                if (cacheKey) [cache setObject:NSNull.null forKey:cacheKey];
                NMLResolvingPath = NO;
                return path;
            }
        }
        NSString *replacement = original ? [[NMLModManager sharedManager] replacementPathForOriginalPath:original] : nil;
        if (!replacement && transformed && original && [original hasPrefix:@"/"] &&
            [NSFileManager.defaultManager fileExistsAtPath:original]) {
            replacement = original;
        }
        BOOL stableMiss = !transformed &&
            [original.pathExtension caseInsensitiveCompare:@"csv"] != NSOrderedSame;
        if (cacheKey && (replacement || stableMiss)) {
            [cache setObject:replacement ?: NSNull.null forKey:cacheKey];
        }
        if (replacement && [replacement getFileSystemRepresentation:resolved maxLength:PATH_MAX]) path = resolved;
    }
    NMLResolvingPath = NO;
    return path;
}

static const char *NMLResolveRelativeToDirectoryFD(int fd, const char *path, char resolved[PATH_MAX]) {
    if (!path || !path[0]) return path;
    if (path[0] == '/' || fd == AT_FDCWD) {
        return NMLResolvePath(path, resolved);
    }
    if (!NMLPathHooksReady.load(std::memory_order_acquire) ||
        NMLRunningWithoutMods() || NMLResolvingPath || NMLLoggingIsActive() ||
        NMLModManagerIsInitializing()) {
        return path;
    }
    int savedErrno = errno;
    const char *actual = path;
    char directory[PATH_MAX];
    struct stat info;
    if (fstat(fd, &info) == 0 && S_ISDIR(info.st_mode) && fcntl(fd, F_GETPATH, directory) == 0) {
        char absolutePath[PATH_MAX];
        int length = snprintf(absolutePath, sizeof(absolutePath), "%s/%s", directory, path);
        if (length > 0 && (size_t)length < sizeof(absolutePath) && NMLPathMayBeOverridden(absolutePath)) {
            BOOL isResource = NO;
            NMLResolvingPath = YES;
            @try {
                @autoreleasepool {
                    NSString *absolute = [NSString stringWithUTF8String:absolutePath];
                    isResource = absolute && ![absolute.pathComponents containsObject:@".."] &&
                        NMLIsGameResourceFilePath(absolute);
                }
            } @finally {
                NMLResolvingPath = NO;
            }
            if (isResource && NMLResolvePath(absolutePath, resolved) == resolved) {
                actual = resolved;
            }
        }
    }
    errno = savedErrno;
    return actual;
}

static int NMLHookOpen(const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & O_CREAT) { va_list args; va_start(args, flags); mode = (mode_t)va_arg(args, int); va_end(args); }
    char resolved[PATH_MAX];
    const char *actual = (flags & (O_WRONLY | O_RDWR | O_CREAT | O_TRUNC)) ? path : NMLResolvePath(path, resolved);
    return (flags & O_CREAT) ? open(actual, flags, mode) : open(actual, flags);
}

static int NMLHookOpenAt(int fd, const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & O_CREAT) { va_list args; va_start(args, flags); mode = (mode_t)va_arg(args, int); va_end(args); }
    char resolved[PATH_MAX];
    const char *actual = (path && !(flags & (O_WRONLY | O_RDWR | O_CREAT | O_TRUNC)))
        ? NMLResolveRelativeToDirectoryFD(fd, path, resolved) : path;
    return (flags & O_CREAT) ? openat(fd, actual, flags, mode) : openat(fd, actual, flags);
}

static FILE *NMLHookFOpen(const char *path, const char *mode) {
    char resolved[PATH_MAX];
    const char *actual = mode && mode[0] == 'r' && !strchr(mode, '+') ? NMLResolvePath(path, resolved) : path;
    return fopen(actual, mode);
}

static int NMLHookAccess(const char *path, int mode) {
    char resolved[PATH_MAX];
    return access(NMLResolvePath(path, resolved), mode);
}

static int NMLHookStat(const char *path, struct stat *info) {
    char resolved[PATH_MAX];
    return stat(NMLResolvePath(path, resolved), info);
}

static int NMLHookLStat(const char *path, struct stat *info) {
    char resolved[PATH_MAX];
    return lstat(NMLResolvePath(path, resolved), info);
}

static int NMLHookFStatAt(int fd, const char *path, struct stat *info, int flag) {
    char resolved[PATH_MAX];
    const char *actual = NMLResolveRelativeToDirectoryFD(fd, path, resolved);
    return fstatat(fd, actual, info, flag);
}

using NMLFilebufOpenFunction = void *(*)(void *, const char *, unsigned int);
static NMLFilebufOpenFunction NMLOriginalFilebufOpen = nullptr;

static void *NMLHookFilebufOpen(void *self, const char *path, unsigned int mode) {
    char resolved[PATH_MAX];
    const unsigned int writeMask = (unsigned int)(std::ios_base::out | std::ios_base::app | std::ios_base::trunc);
    const char *actual = ((mode & (unsigned int)std::ios_base::in) != 0 && (mode & writeMask) == 0)
        ? NMLResolvePath(path, resolved) : path;
    return NMLOriginalFilebufOpen ? NMLOriginalFilebufOpen(self, actual, mode) : nullptr;
}

#define NML_DYLD_INTERPOSE(replacement, replacee) \
    __attribute__((used)) static struct { const void *replacement; const void *replacee; } \
    _nml_interpose_##replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(unsigned long)&replacement, (const void *)(unsigned long)&replacee \
    }

NML_DYLD_INTERPOSE(NMLHookOpen, open);
NML_DYLD_INTERPOSE(NMLHookOpenAt, openat);
NML_DYLD_INTERPOSE(NMLHookFOpen, fopen);
NML_DYLD_INTERPOSE(NMLHookAccess, access);
NML_DYLD_INTERPOSE(NMLHookStat, stat);
NML_DYLD_INTERPOSE(NMLHookLStat, lstat);
NML_DYLD_INTERPOSE(NMLHookFStatAt, fstatat);

typedef int (*litehook_rebind_symbol_t)(const struct mach_header *targetHeader, void *replacee, void *replacement, bool (*exceptionFilter)(const struct mach_header *header));

static void NMLLitehookRebindSymbol(litehook_rebind_symbol_t litehook,
                                    const struct mach_header *header,
                                    const char *symbolName,
                                    const char *altSymbolName,
                                    void *gotTarget,
                                    void *replacement) {
    if (!litehook || !header || !replacement) return;
    void *exported = dlsym(RTLD_DEFAULT, symbolName);
    if (!exported && altSymbolName) exported = dlsym(RTLD_DEFAULT, altSymbolName);
    if (exported && exported != replacement) {
        litehook(header, exported, replacement, NULL);
    }
    if (gotTarget && gotTarget != exported && gotTarget != replacement) {
        litehook(header, gotTarget, replacement, NULL);
    }
}

static void NMLLitehookApplyToImage(const struct mach_header *header, __unused intptr_t slide) {
    if (!header) return;
    if (header->filetype != MH_EXECUTE && header->filetype != MH_DYLIB) return;

    Dl_info info = {};
    if (dladdr(header, &info) == 0) return;
    if (info.dli_fname) {
        if (strstr(info.dli_fname, "NullsModLoader") ||
            strstr(info.dli_fname, "LiveContainerShared") ||
            strstr(info.dli_fname, "TweakLoader") ||
            strstr(info.dli_fname, "/usr/lib/") ||
            strstr(info.dli_fname, "/System/Library/")) {
            return;
        }
    }

    litehook_rebind_symbol_t litehook = (litehook_rebind_symbol_t)dlsym(RTLD_DEFAULT, "litehook_rebind_symbol");
    if (!litehook) return;

    NMLLitehookRebindSymbol(litehook, header, "open", NULL, (void *)&open, (void *)NMLHookOpen);
    NMLLitehookRebindSymbol(litehook, header, "openat", NULL, (void *)&openat, (void *)NMLHookOpenAt);
    NMLLitehookRebindSymbol(litehook, header, "fopen", NULL, (void *)&fopen, (void *)NMLHookFOpen);
    NMLLitehookRebindSymbol(litehook, header, "access", NULL, (void *)&access, (void *)NMLHookAccess);
    NMLLitehookRebindSymbol(litehook, header, "stat", "stat$INODE64", (void *)&stat, (void *)NMLHookStat);
    NMLLitehookRebindSymbol(litehook, header, "lstat", "lstat$INODE64", (void *)&lstat, (void *)NMLHookLStat);
    NMLLitehookRebindSymbol(litehook, header, "fstatat", "fstatat$INODE64", (void *)&fstatat, (void *)NMLHookFStatAt);

    if (!NMLOriginalFilebufOpen) {
        NMLOriginalFilebufOpen = (NMLFilebufOpenFunction)dlsym(
            RTLD_DEFAULT, "_ZNSt3__113basic_filebufIcNS_11char_traitsIcEEE4openEPKcj");
    }
    if (NMLOriginalFilebufOpen && NMLOriginalFilebufOpen != &NMLHookFilebufOpen) {
        litehook(header, (void *)NMLOriginalFilebufOpen, (void *)NMLHookFilebufOpen, NULL);
    }
}

static void NMLInstallLiveContainerHooks(void) {
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;

    litehook_rebind_symbol_t litehook = (litehook_rebind_symbol_t)dlsym(RTLD_DEFAULT, "litehook_rebind_symbol");
    if (litehook) {
        _dyld_register_func_for_add_image(NMLLitehookApplyToImage);
        NSLog(@"[NullsModLoader] Registered litehook_rebind_symbol for all dyld images in LiveContainer");
        NMLLog(@"Registered litehook_rebind_symbol for all dyld images in LiveContainer");
    }
}

__attribute__((constructor)) static void NMLInitialize(void) {
    @autoreleasepool {
        NMLInstallLiveContainerHooks();
        NMLInstallUIKitHooks();
        BOOL setupHookInstalled = NMLInstallGameSetupHook();
        NMLCanDeferGameStartup = setupHookInstalled && NMLInstallDeferredGameLifecycleHooks();
        NMLModManager *manager = [NMLModManager sharedManager];
        [manager preparePatchedResources];
        NMLPrepareManagedUIAtLaunch(manager);
        NMLRecordLaunchPaths(manager);
        NMLLog(@"Resource hooks ready in dylib constructor before game initializers%@",
            setupHookInstalled ? @"" : @" (setupGame: hook unavailable)");
        NSLog(@"[NullsModLoader] Loaded for game %@ (%ld)", NMLGameVersionString(), (long)NMLGameVersionCode());
        NMLPathHooksReady.store(true, std::memory_order_release);
    }
}