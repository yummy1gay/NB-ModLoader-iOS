#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <limits.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#include <atomic>
#include <mutex>
#import <stdarg.h>
#import <stdint.h>
#import <stdio.h>
#import <string.h>
#import <strings.h>
#import <sys/stat.h>
#import <unistd.h>
#import <errno.h>

#import "NMLHooks.h"
#import "NMLMenuViewController.h"
#import "NMLLogging.h"
#import "NMLModManager.h"

static std::atomic_bool NMLPathHooksReady{false};
static NSSet<NSString *> *NMLPublishedResourcePaths;

static BOOL NMLIsMenuURL(NSURL *url) {
    NSString *value = url.absoluteString.lowercaseString;
    return [value containsString:@"ext.nulls.gg/mods"] || [value containsString:@"nullsbrawlmods"];
}

static BOOL (*NMLOriginalCanOpenURL)(id, SEL, NSURL *);
static void (*NMLOriginalOpenURLModern)(id, SEL, NSURL *, NSDictionary *, void (^)(BOOL));
static BOOL (*NMLOriginalOpenURLLegacy)(id, SEL, NSURL *);
static BOOL (*NMLOriginalIncomingOpenURL)(id, SEL, UIApplication *, NSURL *, NSDictionary *);
static BOOL (*NMLOriginalIncomingOpenURLLegacy)(id, SEL, UIApplication *, NSURL *, NSString *, id);
static BOOL (*NMLOriginalIncomingHandleOpenURL)(id, SEL, UIApplication *, NSURL *);
static BOOL (*NMLOriginalDidFinishLaunching)(id, SEL, UIApplication *, NSDictionary *);
static NSMutableDictionary<NSString *, NSValue *> *NMLOriginalSceneURLImplementations;
static NSMutableSet<NSString *> *NMLHookedSceneClasses;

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
    if (NMLHandleIncomingModURL(url)) return YES;
    return NMLOriginalIncomingOpenURL ? NMLOriginalIncomingOpenURL(self, selector, application, url, options) : NO;
}

static BOOL NMLIncomingOpenURLLegacy(id self, SEL selector, UIApplication *application, NSURL *url,
                                     NSString *sourceApplication, id annotation) {
    if (NMLHandleIncomingModURL(url)) return YES;
    return NMLOriginalIncomingOpenURLLegacy
        ? NMLOriginalIncomingOpenURLLegacy(self, selector, application, url, sourceApplication, annotation) : NO;
}

static BOOL NMLIncomingHandleOpenURL(id self, SEL selector, UIApplication *application, NSURL *url) {
    if (NMLHandleIncomingModURL(url)) return YES;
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

static BOOL NMLHandleSceneURLContexts(NSSet *contexts) {
    BOOL handled = NO;
    for (UIOpenURLContext *context in contexts) {
        NSURL *url = context.URL;
        if (url && NMLHandleIncomingModURL(url)) handled = YES;
    }
    return handled;
}

static void NMLSceneOpenURLContexts(id self, SEL selector, UIScene *scene, NSSet *contexts) API_AVAILABLE(ios(13.0)) {
    if (NMLHandleSceneURLContexts(contexts)) return;
    IMP original = NMLOriginalSceneURLImplementation(self, selector);
    if (original) ((void (*)(id, SEL, UIScene *, NSSet *))original)(self, selector, scene, contexts);
}

static void NMLSceneWillConnect(id self, SEL selector, UIScene *scene, UISceneSession *session,
                                UISceneConnectionOptions *options) API_AVAILABLE(ios(13.0)) {
    NMLHandleSceneURLContexts(options.URLContexts);
    IMP original = NMLOriginalSceneURLImplementation(self, selector);
    if (original) {
        ((void (*)(id, SEL, UIScene *, UISceneSession *, UISceneConnectionOptions *))original)
            (self, selector, scene, session, options);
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
        { NSSelectorFromString(@"scene:willConnectToSession:options:"), (IMP)NMLSceneWillConnect, "v@:@@@" }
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
    NSURL *url = options[UIApplicationLaunchOptionsURLKey];
    if (url) NMLHandleIncomingModURL(url);
    BOOL result = NMLOriginalDidFinishLaunching
        ? NMLOriginalDidFinishLaunching(self, selector, application, options) : YES;
    dispatch_async(dispatch_get_main_queue(), ^{ NMLInstallConnectedSceneURLHooks(); });
    return result;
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

    NMLInstallSceneURLHooksForClass(appController);
    NMLInstallConfiguredSceneURLHooks();
}

#import <WebKit/WebKit.h>

@interface NMLConsoleLogHandler : NSObject <WKScriptMessageHandler>
@end

@implementation NMLConsoleLogHandler
- (void)userContentController:(WKUserContentController *)userContentController didReceiveScriptMessage:(WKScriptMessage *)message {
    NMLLog(@"[JS Console] %@", message.body);
}
@end

static void NMLConfigureWebViewForLocalFiles(WKWebView *webView) {
    if (!webView || ![webView isKindOfClass:NSClassFromString(@"WKWebView")]) return;

    @try {
        WKWebViewConfiguration *config = webView.configuration;
        WKPreferences *prefs = config.preferences;

        [prefs setValue:@YES forKey:@"allowFileAccessFromFileURLs"];
        @try { [prefs setValue:@YES forKey:@"_allowFileAccessFromFileURLs"]; } @catch (__unused id ex) {}
        @try { [config setValue:@YES forKey:@"allowUniversalAccessFromFileURLs"]; } @catch (__unused id ex) {}
        @try { [prefs setValue:@YES forKey:@"allowUniversalAccessFromFileURLs"]; } @catch (__unused id ex) {}
        @try { [prefs setValue:@YES forKey:@"_allowUniversalAccessFromFileURLs"]; } @catch (__unused id ex) {}

        WKUserContentController *ucc = config.userContentController;
        static NMLConsoleLogHandler *handler = nil;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            handler = [NMLConsoleLogHandler new];
        });
        @try { [ucc removeScriptMessageHandlerForName:@"nmlLog"]; } @catch (__unused id ex) {}
        @try { [ucc addScriptMessageHandler:handler name:@"nmlLog"]; } @catch (__unused id ex) {}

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
        [ucc removeAllUserScripts];
        [ucc addUserScript:script];
    } @catch (NSException *ex) {
        NMLLog(@"WARNING: failed to configure WKWebView preferences: %@", ex.reason);
    }
}

static id (*NMLOriginalWKWebViewLoadRequest)(id, SEL, NSURLRequest *);
static id (*NMLOriginalWKWebViewLoadFileURL)(id, SEL, NSURL *, NSURL *);
static void (*NMLOriginalWebViewControllerLoadURL)(id, SEL, id);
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

static id NMLHookWKWebViewLoadRequest(id self, SEL selector, NSURLRequest *request) {
    NSURL *url = request.URL;
    if (url) {
        NSString *urlString = url.absoluteString;
        if ([urlString containsString:@"/data/data/"] || [urlString containsString:@"/data/user/0/"]) {
            NSString *transformed = NMLTransformAndroidPath(urlString, nil, [NMLModManager sharedManager].modsDirectoryURL);
            NSURL *newURL = [NSURL URLWithString:transformed];
            if (newURL) {
                NSMutableURLRequest *mutableReq = [request mutableCopy];
                mutableReq.URL = newURL;
                request = mutableReq;
                url = newURL;
            }
        }
    }
    if (url.isFileURL) {
        NMLConfigureWebViewForLocalFiles((WKWebView *)self);
        NSURL *modsDir = [[NMLModManager sharedManager].modsDirectoryURL URLByResolvingSymlinksInPath];
        NSURL *appDocuments = [[modsDir URLByDeletingLastPathComponent] URLByResolvingSymlinksInPath];
        NSURL *readAccess = appDocuments ?: modsDir;
        SEL loadFileSelector = @selector(loadFileURL:allowingReadAccessToURL:);
        Method loadFileMethod = class_getInstanceMethod([self class], loadFileSelector);
        if (loadFileMethod) {
            NMLLog(@"WKWebView loadRequest redirected to loadFileURL: %@ (read access: %@)",
                   url.absoluteString, readAccess.path);
            typedef id (*LoadFileURLFunction)(id, SEL, NSURL *, NSURL *);
            LoadFileURLFunction loadFileFn = (LoadFileURLFunction)method_getImplementation(loadFileMethod);
            if (loadFileFn) return loadFileFn(self, loadFileSelector, url, readAccess);
        }
    }
    return NMLOriginalWKWebViewLoadRequest ? NMLOriginalWKWebViewLoadRequest(self, selector, request) : nil;
}

static id NMLHookWKWebViewLoadFileURL(id self, SEL selector, NSURL *url, NSURL *readAccessURL) {
    if (url) {
        NMLConfigureWebViewForLocalFiles((WKWebView *)self);
        url = [url URLByResolvingSymlinksInPath];
        NSURL *modsDir = [[NMLModManager sharedManager].modsDirectoryURL URLByResolvingSymlinksInPath];
        NSURL *appDocuments = [[modsDir URLByDeletingLastPathComponent] URLByResolvingSymlinksInPath];
        readAccessURL = appDocuments ?: (modsDir ?: [readAccessURL URLByResolvingSymlinksInPath]);
        NMLLog(@"WKWebView loadFileURL: %@ (allowingReadAccess: %@)", url.absoluteString, readAccessURL.path);
    }
    return NMLOriginalWKWebViewLoadFileURL ? NMLOriginalWKWebViewLoadFileURL(self, selector, url, readAccessURL) : nil;
}

static void NMLHookWebViewControllerLoadURL(id self, SEL selector, id rawURL) {
    if (!rawURL) return;

    NSString *urlString = [rawURL isKindOfClass:NSString.class] ? (NSString *)rawURL : [rawURL description];
    NMLLog(@"WebViewController loadURL: received '%@'", urlString);

    if ([urlString containsString:@"/data/data/"] || [urlString containsString:@"/data/user/0/"]) {
        urlString = NMLTransformAndroidPath(urlString, nil, [NMLModManager sharedManager].modsDirectoryURL);
        NMLLog(@"WebViewController loadURL: transformed Android path -> '%@'", urlString);
    }

    NSString *fragment = nil;
    NSString *cleanURL = urlString;
    NSRange hashRange = [cleanURL rangeOfString:@"#"];
    if (hashRange.location != NSNotFound) {
        fragment = [cleanURL substringFromIndex:hashRange.location + 1];
        cleanURL = [cleanURL substringToIndex:hashRange.location];
    }
    NSRange queryRange = [cleanURL rangeOfString:@"?"];
    if (queryRange.location != NSNotFound) {
        cleanURL = [cleanURL substringToIndex:queryRange.location];
    }

    BOOL isFile = NO;
    NSString *filePath = cleanURL;
    if ([filePath hasPrefix:@"file://"]) {
        isFile = YES;
        filePath = [filePath substringFromIndex:7];
    } else if ([filePath hasPrefix:@"file:/"]) {
        isFile = YES;
        filePath = [filePath substringFromIndex:6];
    } else if ([filePath hasPrefix:@"/"]) {
        isFile = YES;
    }

    if (isFile) {
        filePath = [filePath stringByStandardizingPath];
        NSURL *fileURL = [[NSURL fileURLWithPath:filePath] URLByResolvingSymlinksInPath];

        Ivar webViewIvar = class_getInstanceVariable([self class], "_webView");
        id webView = webViewIvar ? object_getIvar(self, webViewIvar) : nil;
        if (!webView) {
            @try { webView = [self valueForKey:@"webView"]; } @catch (__unused id ex) {}
        }

        if (webView) {
            NMLConfigureWebViewForLocalFiles((WKWebView *)webView);

            NSURL *modsDir = [[NMLModManager sharedManager].modsDirectoryURL URLByResolvingSymlinksInPath];
            NSURL *appDocuments = [[modsDir URLByDeletingLastPathComponent] URLByResolvingSymlinksInPath];
            NSURL *readAccess = appDocuments ?: modsDir;

            BOOL exists = [NSFileManager.defaultManager fileExistsAtPath:fileURL.path];
            NMLLog(@"WebViewController loadURL: loading local file URL: %@ (readAccess: %@, exists: %@, fragment: %@)",
                   fileURL.absoluteString, readAccess.path, exists ? @"YES" : @"NO", fragment ?: @"none");

            if ([webView respondsToSelector:@selector(loadFileURL:allowingReadAccessToURL:)]) {
                typedef id (*LoadFileURLFn)(id, SEL, NSURL *, NSURL *);
                SEL loadFileSel = @selector(loadFileURL:allowingReadAccessToURL:);
                Method m = class_getInstanceMethod([webView class], loadFileSel);
                if (m) {
                    LoadFileURLFn fn = (LoadFileURLFn)method_getImplementation(m);
                    fn(webView, loadFileSel, fileURL, readAccess);

                    if (fragment.length) {
                        NSString *hashToSet = [fragment hasPrefix:@"/"] ? fragment : [@"/" stringByAppendingString:fragment];
                        NSRange q = [hashToSet rangeOfString:@"?"];
                        if (q.location != NSNotFound) {
                            hashToSet = [hashToSet substringToIndex:q.location];
                        }
                        NSString *js = [NSString stringWithFormat:
                            @"setTimeout(function() {\n"
                            @"  if (window.location.hash !== '#%@') {\n"
                            @"    window.location.hash = '%@';\n"
                            @"  }\n"
                            @"}, 100);\n", hashToSet, hashToSet];
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            if ([webView respondsToSelector:@selector(evaluateJavaScript:completionHandler:)]) {
                                [webView performSelector:@selector(evaluateJavaScript:completionHandler:) withObject:js withObject:nil];
                            }
                        });
                    }
                    return;
                }
            }
        }
    }

    NSString *fullURL = urlString;
    if (NMLOriginalWebViewControllerLoadURL) {
        NMLOriginalWebViewControllerLoadURL(self, selector, fullURL);
    }
}

static void NMLHookExternalWebViewControllerLoadURL(id self, SEL selector, id rawURL) {
    NSString *urlString = [rawURL isKindOfClass:NSString.class] ? (NSString *)rawURL : [rawURL description];
    NMLLog(@"ExternalWebViewController loadURL: '%@'", urlString);
    if ([urlString containsString:@"/data/data/"] || [urlString containsString:@"/data/user/0/"]) {
        urlString = NMLTransformAndroidPath(urlString, nil, [NMLModManager sharedManager].modsDirectoryURL);
    }
    if (NMLOriginalExternalWebViewControllerLoadURL) {
        NMLOriginalExternalWebViewControllerLoadURL(self, selector, urlString);
    }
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

static BOOL NMLSetupGame(id self, SEL selector, UIApplication *application) {
    @autoreleasepool {
        NMLModManager *manager = [NMLModManager sharedManager];
        [manager preparePatchedResources];
        NMLPublishedResourcePaths = [[manager activeResourcePathsForCacheInvalidation] copy];
        NMLPathHooksReady.store(true, std::memory_order_release);
        NMLLog(@"Resource path hooks ready before AppController setupGame:");
    }
    return NMLOriginalSetupGame ? NMLOriginalSetupGame(self, selector, application) : NO;
}

static BOOL NMLInstallGameSetupHook(void) {
    Class appController = NSClassFromString(@"AppController");
    SEL selector = NSSelectorFromString(@"setupGame:");
    Method method = appController ? class_getInstanceMethod(appController, selector) : NULL;
    if (!method) return NO;
    NMLOriginalSetupGame = (decltype(NMLOriginalSetupGame))method_setImplementation(method, (IMP)NMLSetupGame);
    return NMLOriginalSetupGame != NULL;
}

// Null's Brawl 68.279
static constexpr uintptr_t NMLGameMainSlotOffset = 0x114BF50;
static constexpr uintptr_t NMLRequestReloadOffset = 0x501B18;
static constexpr uintptr_t NMLCSVLoadFunctionOffset = 0x94B49C;
static constexpr uintptr_t NMLAssetManagerSlotOffset = 0x114CC68;
static constexpr uintptr_t NMLSoundManagerSlotOffset = 0x114CB10;
static constexpr uintptr_t NMLStopMusicOffset = 0x915B14;
static constexpr uintptr_t NMLStopAllSoundsOffset = 0x91723C;
static constexpr uintptr_t NMLAssetMapEraseNodeOffset = 0x950EB8;
static constexpr uintptr_t NMLUnloadResourceOffset = 0xB78B24;
static constexpr uintptr_t NMLResourceExistsOffset = 0xB78D84;
static constexpr uintptr_t NMLAssetMapFirstNodeOffset = 16;
static constexpr uintptr_t NMLAssetMapSizeOffset = 24;
static constexpr uintptr_t NMLAssetMapMutexOffset = 40;
static constexpr uintptr_t NMLAssetMapNodeKeyOffset = 16;
static std::mutex NMLReloadStateMutex;
static NSSet<NSString *> *NMLPendingInvalidationPaths;
static std::atomic_bool NMLReloadBoundaryArmed{false};
static BOOL NMLReloadBoundaryHookInstalled = NO;
static BOOL NMLNativeReloadQueued = NO;
static void (*NMLOriginalSentryAddBreadcrumb)(id, SEL, id);

static BOOL NMLInvalidateResourceRegistryEntries(NSSet<NSString *> *paths, NSError **error);
static BOOL NMLInvalidateAssetCacheEntries(NSSet<NSString *> *paths, NSError **error);
static void NMLSentryAddBreadcrumb(id self, SEL selector, id breadcrumb);

NSErrorDomain const NMLRestartErrorDomain = @"nml.restart";

static uintptr_t NMLMainExecutableBase(void) {
    static uintptr_t cachedBase = 0;
    if (cachedBase == 0) {
        NSString *executablePath = NSBundle.mainBundle.executablePath;
        if (executablePath) {
            const char *execPathStr = executablePath.UTF8String;
            uint32_t count = _dyld_image_count();
            for (uint32_t i = 0; i < count; i++) {
                const char *imageName = _dyld_get_image_name(i);
                if (imageName && strcmp(imageName, execPathStr) == 0) {
                    cachedBase = (uintptr_t)_dyld_get_image_header(i);
                    break;
                }
            }
        }
        if (cachedBase == 0) {
            uint32_t count = _dyld_image_count();
            for (uint32_t i = 0; i < count; i++) {
                const struct mach_header *header = _dyld_get_image_header(i);
                if (header && header->filetype == MH_EXECUTE) {
                    cachedBase = (uintptr_t)header;
                    break;
                }
            }
        }
        if (cachedBase == 0) {
            cachedBase = (uintptr_t)_dyld_get_image_header(0);
        }
    }
    return cachedBase;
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
                @"The pre-CSV Sentry boundary is unavailable in this client.");
            return NO;
        }

        IMP original = method_setImplementation(method, (IMP)NMLSentryAddBreadcrumb);
        if (!original) {
            if (error) *error = NMLRestartError(16,
                @"The pre-CSV Sentry boundary could not be installed.");
            return NO;
        }
        NMLOriginalSentryAddBreadcrumb =
            reinterpret_cast<decltype(NMLOriginalSentryAddBreadcrumb)>(original);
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
            { 0x28, 0x00, 0x80, 0x52, 0x08, 0x34, 0x07, 0x39,
              0x08, 0x04, 0x04, 0x39, 0x00, 0x00, 0x80, 0x52 } },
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
            { 0xF4, 0x4F, 0xBE, 0xA9, 0xFD, 0x7B, 0x01, 0xA9,
              0xFD, 0x43, 0x00, 0x91, 0xF3, 0x03, 0x00, 0xAA } }
    };
    for (const NativeFunctionPrefix &expected : expectedPrefixes) {
        if (!NMLImageContainsRange(base, expected.offset, sizeof(expected.bytes)) ||
            memcmp((const void *)(base + expected.offset), expected.bytes, sizeof(expected.bytes)) != 0) {
            NMLLog(@"ERROR native function verification failed for %s at +0x%llX", expected.name,
                (unsigned long long)expected.offset);
            if (error) *error = NMLRestartError(9,
                @"The native function verification failed. The Mod Loader may be running on an unsupported game version. Exit and reopen the game to apply your modifications.");
            return NO;
        }
    }
    if (!NMLInstallReloadBoundaryHook(error)) return NO;
    if (!*(void **)(base + NMLGameMainSlotOffset)) {
        if (error) *error = NMLRestartError(10, @"GameMain is not ready yet.");
        return NO;
    }
    if (!*(void **)(base + NMLAssetManagerSlotOffset)) {
        if (error) *error = NMLRestartError(11, @"GameAssetManager is not ready yet.");
        return NO;
    }
    if (!*(void **)(base + NMLSoundManagerSlotOffset)) {
        if (error) *error = NMLRestartError(19, @"SoundManager is not ready yet.");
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
    NSString *normalized = key.lowercaseString;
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
                    [NSString stringWithFormat:@"The game resource registry retained '%@' after unloading it.", path]);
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

static BOOL NMLInvalidateAssetCacheEntries(NSSet<NSString *> *paths, NSError **error) {
    if (!paths.count) {
        NMLLog(@"No changed resource paths require GameAssetManager cache invalidation");
        return YES;
    }

    uintptr_t base = NMLMainExecutableBase();
    void *manager = *(void **)(base + NMLAssetManagerSlotOffset);
    if (!manager) {
        if (error) *error = NMLRestartError(11, @"GameAssetManager is not ready yet.");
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
            if (error) *error = NMLRestartError(13, @"GameAssetManager cache metadata is invalid.");
            return NO;
        }
        void *node = *(void **)((uint8_t *)manager + NMLAssetMapFirstNodeOffset);
        uint64_t visited = 0;
        while (node && visited++ <= declaredSize) {
            void *next = *(void **)node;
            NSString *key = NMLAssetMapKey(node);
            if (key && NMLAssetKeyMatchesPaths(key, paths)) {
                eraseNode(manager, node);
                [removed addObject:key];
            }
            node = next;
        }
        if (node) {
            if (error) *error = NMLRestartError(14, @"GameAssetManager cache traversal did not terminate safely.");
            return NO;
        }
    }
    NMLLog(@"Invalidated %lu GameAssetManager cache entr%@ for %lu changed resource path(s): %@",
        (unsigned long)removed.count, removed.count == 1 ? @"y" : @"ies",
        (unsigned long)paths.count, removed.count ? [removed componentsJoinedByString:@", "] : @"none were resident");
    return YES;
}

static void NMLSentryAddBreadcrumb(id self, SEL selector, id breadcrumb) {
    if (NMLReloadBoundaryArmed.load(std::memory_order_acquire)) {
        @autoreleasepool {
            NSString *message = nil;
            @try {
                if ([breadcrumb respondsToSelector:NSSelectorFromString(@"message")]) {
                    message = [breadcrumb valueForKey:@"message"];
                }
            } @catch (__unused NSException *exception) {}

            if ([message isEqualToString:@"CSV files loading started"]) {
                NSSet<NSString *> *paths = nil;
                {
                    std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
                    if (NMLReloadBoundaryArmed.load(std::memory_order_relaxed)) {
                        paths = NMLPendingInvalidationPaths;
                        NMLPendingInvalidationPaths = nil;
                        NMLReloadBoundaryArmed.store(false, std::memory_order_release);
                    }
                }

                if (paths) {
                    NSError *registryError = nil;
                    NSError *assetError = nil;
                    BOOL registryOK = NMLInvalidateResourceRegistryEntries(paths, &registryError);
                    BOOL assetOK = NMLInvalidateAssetCacheEntries(paths, &assetError);
                    if (registryOK && assetOK) {
                        NMLLog(@"Invalidated changed resources at the safe pre-CSV boundary");
                    } else {
                        NMLLog(@"ERROR at pre-CSV boundary: resource registry=%@; asset cache=%@",
                            registryError.localizedDescription ?: (registryOK ? @"ok" : @"unknown error"),
                            assetError.localizedDescription ?: (assetOK ? @"ok" : @"unknown error"));
                    }
                }
            }
        }
    }

    if (NMLOriginalSentryAddBreadcrumb) {
        NMLOriginalSentryAddBreadcrumb(self, selector, breadcrumb);
    }
}

BOOL NMLPrepareNativeGameReload(NSError **error) {
    if (!NMLCanRequestGameReload(error)) return NO;
    if (NMLNativeReloadQueued) {
        if (error) *error = NMLRestartError(20, @"A native game restart is already queued.");
        return NO;
    }
    NMLModManager *manager = [NMLModManager sharedManager];
    [manager waitForPendingReloads];
    NSSet<NSString *> *nextPaths = [manager activeResourcePathsForCacheInvalidation];
    NSMutableSet<NSString *> *changedPaths = [NSMutableSet setWithSet:NMLPublishedResourcePaths ?: [NSSet set]];
    [changedPaths unionSet:nextPaths];
    {
        std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
        NMLPendingInvalidationPaths = [changedPaths copy];
        NMLReloadBoundaryArmed.store(true, std::memory_order_release);
        NMLPublishedResourcePaths = [nextPaths copy];
    }
    NMLLog(@"Armed safe reload-boundary invalidation for %lu old/new mod resource path(s)",
        (unsigned long)changedPaths.count);
    return YES;
}

void NMLCancelGameReload(void) {
    NMLNativeReloadQueued = NO;
    std::lock_guard<std::mutex> guard(NMLReloadStateMutex);
    NMLPendingInvalidationPaths = nil;
    NMLReloadBoundaryArmed.store(false, std::memory_order_release);
}

BOOL NMLBeginGameReloadDrain(dispatch_block_t completion, NSError **error) {
    if (!NMLCanRequestGameReload(error)) return NO;
    if (![NSThread isMainThread]) {
        if (error) *error = NMLRestartError(5, @"The game restart must be requested from the main thread.");
        return NO;
    }

    if (NMLNativeReloadQueued) {
        if (error) *error = NMLRestartError(20, @"A native game restart is already queued.");
        return NO;
    }

    uintptr_t base = NMLMainExecutableBase();
    void *soundManager = *(void **)(base + NMLSoundManagerSlotOffset);
    using SoundManagerFunction = void (*)(void *);
    SoundManagerFunction stopMusic = (SoundManagerFunction)(base + NMLStopMusicOffset);
    SoundManagerFunction stopAllSounds = (SoundManagerFunction)(base + NMLStopAllSoundsOffset);
    stopMusic(soundManager);
    stopAllSounds(soundManager);

    NMLNativeReloadQueued = YES;
    NMLLog(@"Stopped music and sound effects; draining native audio callbacks before reload");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (completion) completion();
    });
    return YES;
}

BOOL NMLCommitGameReload(NSError **error) {
    if (![NSThread isMainThread]) {
        if (error) *error = NMLRestartError(5, @"The game restart must be requested from the main thread.");
        return NO;
    }
    if (!NMLNativeReloadQueued) {
        if (error) *error = NMLRestartError(21, @"The game restart has not finished preparing.");
        return NO;
    }
    if (!NMLCanRequestGameReload(error)) {
        NMLCancelGameReload();
        return NO;
    }
    uintptr_t base = NMLMainExecutableBase();
    void *gameMain = *(void **)(base + NMLGameMainSlotOffset);
    if (!gameMain) {
        NMLCancelGameReload();
        if (error) *error = NMLRestartError(10, @"GameMain is not ready yet.");
        return NO;
    }
    using RequestReloadFunction = void (*)(void *);
    RequestReloadFunction requestReload = (RequestReloadFunction)(base + NMLRequestReloadOffset);
    requestReload(gameMain);
    NMLNativeReloadQueued = NO;
    NMLLog(@"Queued native GameMain reload with font refresh; targeted invalidation is armed at the CSV boundary");
    return YES;
}

static thread_local BOOL NMLResolvingPath = NO;

static BOOL NMLPathMayBeOverridden(const char *path) {
    if (!path) return NO;
    if (strstr(path, "/data/data/") || strstr(path, "/data/user/0/") ||
        strstr(path, "/update/") || strstr(path, "/updated/") || strstr(path, "/res/")) return YES;
    if (strchr(path, '\\') || strncasecmp(path, "asset:", 6) == 0) return YES;
    if (path[0] == '/') return NO;
    static const char *const roots[] = {
        "badge/", "csv_client/", "csv_logic/", "ecc/", "font/", "image/", "json/",
        "laserbox/", "localization/", "migration/", "movie/", "music/", "sc/", "sc3d/",
        "sfx/", "shader/", "toml/", "update/", "updated/", "res/"
    };
    for (const char *root : roots) {
        size_t length = strlen(root);
        if (strncasecmp(path, root, length) == 0) return YES;
    }
    return NO;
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
        NMLResolvingPath || NMLLoggingIsActive() || NMLModManagerIsInitializing() ||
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
            if (cached != NSNull.null && [(NSString *)cached getFileSystemRepresentation:resolved maxLength:PATH_MAX]) {
                path = resolved;
            }
            NMLResolvingPath = NO;
            return path;
        }
        BOOL transformed = NO;
        if (original && ([original containsString:@"/data/data/"] || [original containsString:@"/data/user/0/"])) {
            original = NMLTransformAndroidPath(original, nil, [NMLModManager sharedManager].modsDirectoryURL);
            transformed = YES;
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

static BOOL NMLIsLiveContainer(void) {
    static BOOL isLC = NO;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        uint32_t count = _dyld_image_count();
        for (uint32_t i = 0; i < count; i++) {
            const char *name = _dyld_get_image_name(i);
            if (name && (strstr(name, "LiveContainerShared") || strstr(name, "LiveContainer.app") || strstr(name, "TweakLoader.dylib"))) {
                isLC = YES;
                return;
            }
        }
        NSString *bundleID = NSBundle.mainBundle.bundleIdentifier;
        if ([bundleID containsString:@"livecontainer"] || [bundleID containsString:@"com.kdt.livecontainer"]) {
            isLC = YES;
            return;
        }
    });
    return isLC;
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
    const char *actual = (flags & (O_WRONLY | O_RDWR | O_CREAT | O_TRUNC)) ? path : NMLResolvePath(path, resolved);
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

typedef int (*litehook_rebind_symbol_t)(const struct mach_header *targetHeader, void *replacee, void *replacement, bool (*exceptionFilter)(const struct mach_header *header));

static void NMLLitehookApplyToImage(const struct mach_header *header, intptr_t slide) {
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

    void *p_open = dlsym(RTLD_DEFAULT, "open");
    void *p_openat = dlsym(RTLD_DEFAULT, "openat");
    void *p_fopen = dlsym(RTLD_DEFAULT, "fopen");
    void *p_access = dlsym(RTLD_DEFAULT, "access");
    void *p_stat = dlsym(RTLD_DEFAULT, "stat");
    if (!p_stat) p_stat = dlsym(RTLD_DEFAULT, "stat$INODE64");
    void *p_lstat = dlsym(RTLD_DEFAULT, "lstat");
    if (!p_lstat) p_lstat = dlsym(RTLD_DEFAULT, "lstat$INODE64");

    if (p_open) litehook(header, p_open, (void *)NMLHookOpen, NULL);
    if (p_openat) litehook(header, p_openat, (void *)NMLHookOpenAt, NULL);
    if (p_fopen) litehook(header, p_fopen, (void *)NMLHookFOpen, NULL);
    if (p_access) litehook(header, p_access, (void *)NMLHookAccess, NULL);
    if (p_stat) litehook(header, p_stat, (void *)NMLHookStat, NULL);
    if (p_lstat) litehook(header, p_lstat, (void *)NMLHookLStat, NULL);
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
        NMLModManager *manager = [NMLModManager sharedManager];
        [manager preparePatchedResources];
        NMLPublishedResourcePaths = [[manager activeResourcePathsForCacheInvalidation] copy];
        NMLLog(@"Resource hooks ready in dylib constructor before game initializers%@",
            setupHookInstalled ? @"" : @" (setupGame: hook unavailable)");
        NSLog(@"[NullsModLoader] Loaded for game %@ (%ld)", NMLGameVersionString(), (long)NMLGameVersionCode());
        NMLPathHooksReady.store(true, std::memory_order_release);
    }
}