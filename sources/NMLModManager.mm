#import "NMLModManager.h"
#import "NMLArtworkPatcher.h"
#import "NMLJarSignatureVerifier.h"
#import "NMLLogging.h"
#import "NMLZipArchive.h"
#import <CommonCrypto/CommonDigest.h>
#include <atomic>

NSNotificationName const NMLModManagerDidReloadNotification = @"nml.notification.modManagerDidReload";
NSNotificationName const NMLLibraryIndexDidChangeNotification = @"nml.notification.libraryIndexDidChange";
NSNotificationName const NMLSortLibraryByPopularityDidChangeNotification = @"nml.notification.sortLibraryByPopularityDidChange";
NSString *const NMLDefaultLibraryIndexURLString = @"https://ext.nulls.gg/mods/index.json";
static NSString *const NMLManagerErrorDomain = @"nml.manager";
static NSString *const NMLAllowsUnsignedZIPKey = @"nml.settings.allowUnsignedZIP";
static NSString *const NMLSortLibraryByPopularityKey = @"nml.settings.sortLibraryByPopularity";
static NSString *const NMLLibraryIndexURLKey = @"nml.settings.libraryIndexURL";
static NSString *const NMLDeferredCleanupPathsKey = @"nml.internal.deferredCleanupPaths";
static NSString *const NMLModificationPriorityOrderKey = @"nml.settings.modPriorityOrder";
static NSString *const NMLPatchedCacheSchema = @"csv-patcher-v1";
static const NSUInteger NMLMaximumPersistentCacheConfigurations = 8;
static thread_local BOOL NMLManagerInitializing = NO;
static std::atomic<NSUInteger> NMLResourceGeneration{1};

BOOL NMLModManagerIsInitializing(void) {
    return NMLManagerInitializing;
}

NSUInteger NMLModManagerResourceGeneration(void) {
    return NMLResourceGeneration.load(std::memory_order_acquire);
}

static NSError *NMLManagerError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:NMLManagerErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: description}];
}

static NSString *NMLHexStringForSHA256Digest(const uint8_t digest[CC_SHA256_DIGEST_LENGTH]) {
    static const char hex[] = "0123456789abcdef";
    char result[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        result[i * 2] = hex[digest[i] >> 4];
        result[i * 2 + 1] = hex[digest[i] & 0x0f];
    }
    result[CC_SHA256_DIGEST_LENGTH * 2] = '\0';
    return [NSString stringWithUTF8String:result];
}

static NSString *NMLSHA256Hex(const void *bytes, NSUInteger length) {
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes, (CC_LONG)length, digest);
    return NMLHexStringForSHA256Digest(digest);
}

static NSString *NMLPatchConfigurationCacheKey(NSDictionary *patches) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:patches ?: @{}
        options:NSJSONWritingSortedKeys error:nil];
    if (!json) return nil;
    NSMutableData *identity = [NSMutableData data];
    NSString *prefix = [NSString stringWithFormat:@"%@\n%@\n", NMLPatchedCacheSchema, NMLGameVersionString()];
    [identity appendData:[prefix dataUsingEncoding:NSUTF8StringEncoding]];
    [identity appendData:json];
    return NMLSHA256Hex(identity.bytes, identity.length);
}

static NSString *NMLFileSHA256Hex(NSString *path, NSError **error) {
    NSInputStream *stream = [NSInputStream inputStreamWithFileAtPath:path];
    if (!stream) {
        if (error) *error = NMLManagerError(11, [NSString stringWithFormat:@"Could not hash %@.", path.lastPathComponent]);
        return nil;
    }
    [stream open];
    if (stream.streamStatus == NSStreamStatusError) {
        if (error) *error = stream.streamError;
        [stream close];
        return nil;
    }
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    uint8_t buffer[64 * 1024];
    NSInteger count = 0;
    while ((count = [stream read:buffer maxLength:sizeof(buffer)]) > 0) {
        CC_SHA256_Update(&context, buffer, (CC_LONG)count);
    }
    NSError *streamError = stream.streamError;
    [stream close];
    if (count < 0 || streamError) {
        if (error) *error = streamError ?: NMLManagerError(11,
            [NSString stringWithFormat:@"Could not hash %@.", path.lastPathComponent]);
        return nil;
    }
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    return NMLHexStringForSHA256Digest(digest);
}

static NSDictionary *NMLReadJSON(NSURL *url, NSError **error) {
    NSData *data = [NSData dataWithContentsOfURL:url options:0 error:error];
    if (!data) return nil;
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:error];
    if (![object isKindOfClass:NSDictionary.class]) {
        if (error && !*error) *error = NMLManagerError(1, @"Expected a JSON object.");
        return nil;
    }
    return object;
}


static NSString *NMLNormalizedResourceKey(NSString *path) {
    NSString *normalized = [[path stringByReplacingOccurrencesOfString:@"\\" withString:@"/"]
        precomposedStringWithCanonicalMapping].lowercaseString;
    while ([normalized hasPrefix:@"/"]) normalized = [normalized substringFromIndex:1];
    return normalized;
}

static NSString *NMLManifestValue(NSData *manifest, NSString *key) {
    NSString *text = [[NSString alloc] initWithData:manifest encoding:NSUTF8StringEncoding];
    if (!text) return nil;
    text = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSMutableArray<NSString *> *logicalLines = [NSMutableArray array];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@" "] && logicalLines.count) {
            logicalLines[logicalLines.count - 1] = [logicalLines.lastObject stringByAppendingString:[line substringFromIndex:1]];
        } else {
            [logicalLines addObject:line];
        }
    }
    NSString *prefix = [key stringByAppendingString:@":"];
    for (NSString *line in logicalLines) {
        if ([line hasPrefix:prefix]) return [[line substringFromIndex:prefix.length]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (line.length == 0) break;
    }
    return nil;
}

static NSString *NMLArchiveEntryNamed(NMLZipArchive *archive, NSString *wanted) {
    for (NSString *name in archive.entryNames) {
        if ([name caseInsensitiveCompare:wanted] == NSOrderedSame) return name;
    }
    return nil;
}

static NSString *NMLUnsignedIdentifier(NSDictionary *content, NSURL *archiveURL) {
    for (NSString *key in @[@"@id", @"id", @"identifier"]) {
        NSString *candidate = [content[key] isKindOfClass:NSString.class] ? content[key] : nil;
        NSUUID *uuid = candidate.length ? [[NSUUID alloc] initWithUUIDString:candidate] : nil;
        if (uuid) return uuid.UUIDString.lowercaseString;
    }

    NSMutableDictionary *identity = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"@title", @"@author", @"@root"]) {
        id value = content[key];
        if (value && [NSJSONSerialization isValidJSONObject:@[value]]) identity[key] = value;
    }
    identity[@"archiveName"] = archiveURL.lastPathComponent.stringByDeletingPathExtension.lowercaseString ?: @"mod";
    NSData *seed = [NSJSONSerialization dataWithJSONObject:(identity.count ? identity : content)
                                                   options:NSJSONWritingSortedKeys error:nil];
    if (!seed) seed = [archiveURL.lastPathComponent dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(seed.bytes, (CC_LONG)seed.length, digest);
    digest[6] = (digest[6] & 0x0f) | 0x50;
    digest[8] = (digest[8] & 0x3f) | 0x80;
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDBytes:digest];
    return uuid.UUIDString.lowercaseString;
}

@interface NMLModManager () <NSURLSessionDownloadDelegate>
@property(atomic, copy, readwrite) NSArray<NMLModification *> *modifications;
@property(nonatomic, readwrite) NSURL *modsDirectoryURL;
@property(nonatomic, strong) NSURL *cacheRootURL;
@property(nonatomic, strong) NSURL *cacheDirectoryURL;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *patchesByTable;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSURL *> *fileOverrides;
@property(nonatomic, strong) NSMutableSet<NSString *> *loggedOverridePaths;
@property(nonatomic, strong) NSMutableSet<NSString *> *loggedPatchedPaths;
@property(nonatomic, strong) NSMutableSet<NSString *> *deferredCleanupPaths;
@property(nonatomic, strong) NSRecursiveLock *lock;
@property(nonatomic, strong) NSLock *patchBuildLock;
@property(nonatomic, strong) dispatch_queue_t reloadQueue;
@property(nonatomic) BOOL reloadWorkerRunning;
@property(nonatomic) BOOL reloadRequested;
@property(nonatomic) BOOL persistentCacheCleanupScheduled;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, void (^)(double)> *downloadProgress;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, void (^)(NSURL *, NSError *)> *downloadCompletions;
@property(nonatomic, strong) NSURLSession *downloadSession;
- (NMLModification *)previewArchive:(NMLZipArchive *)archive sourceURL:(NSURL *)archiveURL
                               error:(NSError **)error;
- (void)requestReload;
- (void)schedulePersistentCacheCleanupKeepingURL:(NSURL *)currentURL;
@end

@implementation NMLModManager

+ (instancetype)sharedManager {
    static NMLModManager *manager;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NMLManagerInitializing = YES;
        manager = [[NMLModManager alloc] initPrivate];
        NMLManagerInitializing = NO;
    });
    return manager;
}

- (instancetype)initPrivate {
    self = [super init];
    if (!self) return nil;
    _lock = [NSRecursiveLock new];
    _patchBuildLock = [NSLock new];
    _reloadQueue = dispatch_queue_create("gg.nulls.modloader.reload", DISPATCH_QUEUE_SERIAL);
    _patchesByTable = [NSMutableDictionary dictionary];
    _fileOverrides = [NSMutableDictionary dictionary];
    _loggedOverridePaths = [NSMutableSet set];
    _loggedPatchedPaths = [NSMutableSet set];
    _deferredCleanupPaths = [NSMutableSet set];
    _downloadProgress = [NSMutableDictionary dictionary];
    _downloadCompletions = [NSMutableDictionary dictionary];

    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *documents = [fm URLForDirectory:NSDocumentDirectory inDomain:NSUserDomainMask
                          appropriateForURL:nil create:YES error:nil];
    _modsDirectoryURL = [documents URLByAppendingPathComponent:@"mods" isDirectory:YES];
    NSURL *caches = [fm URLForDirectory:NSCachesDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:nil];
    NSURL *patchedRoot = [[caches URLByAppendingPathComponent:@"NullsModLoader" isDirectory:YES]
        URLByAppendingPathComponent:@"patched" isDirectory:YES];
    _cacheRootURL = [patchedRoot URLByAppendingPathComponent:@"persistent-v1" isDirectory:YES];
    [fm createDirectoryAtURL:_modsDirectoryURL withIntermediateDirectories:YES attributes:nil error:nil];
    NSArray *stalePaths = [NSUserDefaults.standardUserDefaults arrayForKey:NMLDeferredCleanupPathsKey];
    NSString *managedRoot = _modsDirectoryURL.URLByStandardizingPath.path;
    NSString *managedPrefix = [managedRoot stringByAppendingString:@"/"];
    NSMutableArray *failedPaths = [NSMutableArray array];
    for (id value in stalePaths ?: @[]) {
        if (![value isKindOfClass:NSString.class]) continue;
        NSString *path = [value stringByStandardizingPath];
        if (![path hasPrefix:managedPrefix]) {
            NMLLog(@"WARNING: ignored deferred cleanup path outside the mod directory: %@", path);
            continue;
        }
        NSError *cleanupError = nil;
        if ([fm fileExistsAtPath:path] && ![fm removeItemAtPath:path error:&cleanupError]) {
            [failedPaths addObject:path];
            NMLLog(@"WARNING: deferred cleanup failed for %@: %@", path,
                cleanupError.localizedDescription ?: @"unknown error");
        } else {
            NMLLog(@"Completed deferred mod cleanup: %@", path.lastPathComponent);
        }
    }
    if (failedPaths.count) {
        [NSUserDefaults.standardUserDefaults setObject:failedPaths forKey:NMLDeferredCleanupPathsKey];
    } else {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:NMLDeferredCleanupPathsKey];
    }
    [fm createDirectoryAtURL:_cacheRootURL withIntermediateDirectories:YES attributes:nil error:nil];
    NMLLog(@"Session started. Game %@ (%ld), mods directory: %@", NMLGameVersionString(),
        (long)NMLGameVersionCode(), _modsDirectoryURL.path);

    [self reload];
    return self;
}

- (NSURLSession *)downloadSession {
    @synchronized (self) {
        if (!_downloadSession) {
            NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
            configuration.timeoutIntervalForRequest = 30;
            configuration.timeoutIntervalForResource = 60 * 30;
            _downloadSession = [NSURLSession sessionWithConfiguration:configuration delegate:self delegateQueue:nil];
        }
        return _downloadSession;
    }
}

- (BOOL)allowsUnsignedZIPArchives {
    return [NSUserDefaults.standardUserDefaults boolForKey:NMLAllowsUnsignedZIPKey];
}

- (void)setAllowsUnsignedZIPArchives:(BOOL)allowsUnsignedZIPArchives {
    [NSUserDefaults.standardUserDefaults setBool:allowsUnsignedZIPArchives forKey:NMLAllowsUnsignedZIPKey];
    NMLLog(@"Unsigned ZIP installation %@", allowsUnsignedZIPArchives ? @"enabled" : @"disabled");
}

- (BOOL)sortLibraryByPopularity {
    if (![NSUserDefaults.standardUserDefaults objectForKey:NMLSortLibraryByPopularityKey]) return YES;
    return [NSUserDefaults.standardUserDefaults boolForKey:NMLSortLibraryByPopularityKey];
}

- (void)setSortLibraryByPopularity:(BOOL)sortLibraryByPopularity {
    [NSUserDefaults.standardUserDefaults setBool:sortLibraryByPopularity forKey:NMLSortLibraryByPopularityKey];
    [NSNotificationCenter.defaultCenter postNotificationName:NMLSortLibraryByPopularityDidChangeNotification object:self];
}

- (NSString *)libraryIndexURLString {
    NSString *stored = [NSUserDefaults.standardUserDefaults stringForKey:NMLLibraryIndexURLKey];
    return stored.length ? stored : NMLDefaultLibraryIndexURLString;
}

- (void)setLibraryIndexURLString:(NSString *)libraryIndexURLString {
    NSString *value = [libraryIndexURLString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (!value.length || [value isEqualToString:NMLDefaultLibraryIndexURLString]) {
        [defaults removeObjectForKey:NMLLibraryIndexURLKey];
        value = NMLDefaultLibraryIndexURLString;
    } else {
        [defaults setObject:value forKey:NMLLibraryIndexURLKey];
    }
    NMLLog(@"Library index changed to %@", value);
    [NSNotificationCenter.defaultCenter postNotificationName:NMLLibraryIndexDidChangeNotification object:self];
}

- (NSString *)modEnabledKey:(NMLModification *)mod {
    return [@"nml.enabled." stringByAppendingString:mod.identifier];
}

- (NSString *)featureKey:(NMLFeature *)feature mod:(NMLModification *)mod {
    return [NSString stringWithFormat:@"nml.feature.%@.%@", mod.identifier, feature.key];
}

- (void)persistDeferredCleanupPaths {
    @synchronized (self.deferredCleanupPaths) {
        NSArray<NSString *> *paths = [self.deferredCleanupPaths.allObjects
            sortedArrayUsingSelector:@selector(compare:)];
        if (paths.count) [NSUserDefaults.standardUserDefaults setObject:paths forKey:NMLDeferredCleanupPathsKey];
        else [NSUserDefaults.standardUserDefaults removeObjectForKey:NMLDeferredCleanupPathsKey];
    }
}

- (void)deferCleanupOfURL:(NSURL *)url {
    NSString *path = url.URLByStandardizingPath.path;
    if (!path.length) return;
    @synchronized (self.deferredCleanupPaths) {
        [self.deferredCleanupPaths addObject:path];
    }
    [self persistDeferredCleanupPaths];
}

- (void)cancelDeferredCleanupOfURL:(NSURL *)url {
    NSString *path = url.URLByStandardizingPath.path;
    if (!path.length) return;
    @synchronized (self.deferredCleanupPaths) {
        [self.deferredCleanupPaths removeObject:path];
    }
    [self persistDeferredCleanupPaths];
}

- (BOOL)isCleanupDeferredForURL:(NSURL *)url {
    NSString *path = url.URLByStandardizingPath.path;
    @synchronized (self.deferredCleanupPaths) {
        return path.length && [self.deferredCleanupPaths containsObject:path];
    }
}

- (BOOL)isModEnabled:(NMLModification *)mod {
    return [NSUserDefaults.standardUserDefaults integerForKey:[self modEnabledKey:mod]] == NMLGameVersionCode();
}

- (BOOL)isFeatureEnabled:(NMLFeature *)feature inModification:(NMLModification *)mod {
    NSString *key = [self featureKey:feature mod:mod];
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:key];
    return stored ? [stored boolValue] : feature.defaultEnabled;
}

- (void)setModification:(NMLModification *)mod enabled:(BOOL)enabled {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *key = [self modEnabledKey:mod];
    if (enabled) [defaults setInteger:NMLGameVersionCode() forKey:key];
    else [defaults removeObjectForKey:key];
    NMLLog(@"Modification %@ (%@) %@", mod.title, mod.identifier, enabled ? @"enabled" : @"disabled");
    [self requestReload];
}

- (void)setModificationPriorityOrder:(NSArray<NSString *> *)identifiers {
    NSMutableArray<NSString *> *order = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id value in identifiers) {
        if (![value isKindOfClass:NSString.class]) continue;
        NSString *identifier = [value lowercaseString];
        if (!identifier.length || [seen containsObject:identifier]) continue;
        [seen addObject:identifier];
        [order addObject:identifier];
    }
    [NSUserDefaults.standardUserDefaults setObject:order forKey:NMLModificationPriorityOrderKey];
    NMLLog(@"Saved modification priority (highest first): %@", [order componentsJoinedByString:@", "]);
    [self requestReload];
}

- (void)setFeature:(NMLFeature *)feature enabled:(BOOL)enabled inModification:(NMLModification *)mod {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setBool:enabled forKey:[self featureKey:feature mod:mod]];
    NMLLog(@"Feature %@/%@ %@", mod.title, feature.key, enabled ? @"enabled" : @"disabled");
    if (enabled) {
        NSMutableSet<NSString *> *conflicts = [NSMutableSet setWithArray:feature.conflicts];
        for (NMLFeatureGroup *group in mod.featureGroups) {
            if (group.radioGroup && [group.featureKeys containsObject:feature.key]) {
                [conflicts addObjectsFromArray:group.featureKeys];
                [conflicts removeObject:feature.key];
            }
        }
        for (NSString *conflictKey in conflicts) {
            for (NMLFeature *candidate in mod.features) {
                if ([candidate.key isEqualToString:conflictKey]) {
                    [defaults setBool:NO forKey:[self featureKey:candidate mod:mod]];
                }
            }
        }
    }
    [self requestReload];
}

- (void)requestReload {
    BOOL startWorker = NO;
    @synchronized (self) {
        self.reloadRequested = YES;
        if (!self.reloadWorkerRunning) {
            self.reloadWorkerRunning = YES;
            startWorker = YES;
        }
    }
    if (!startWorker) return;
    dispatch_async(self.reloadQueue, ^{
        while (YES) {
            @synchronized (self) { self.reloadRequested = NO; }
            @try {
                [self reload];
            } @catch (NSException *exception) {
                NMLLog(@"ERROR reloading modification index: %@", exception.reason ?: exception.name);
                @synchronized (self) {
                    self.reloadRequested = NO;
                    self.reloadWorkerRunning = NO;
                }
                break;
            }
            @synchronized (self) {
                if (!self.reloadRequested) {
                    self.reloadWorkerRunning = NO;
                    break;
                }
            }
        }
    });
}

- (void)waitForPendingReloads {
    dispatch_sync(self.reloadQueue, ^{});
}

- (void)schedulePersistentCacheCleanupKeepingURL:(NSURL *)currentURL {
    NSURL *rootURL = self.cacheRootURL;
    static dispatch_queue_t cleanupQueue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cleanupQueue = dispatch_queue_create("gg.nulls.modloader.cache-cleanup", DISPATCH_QUEUE_SERIAL);
    });
    dispatch_async(cleanupQueue, ^{
        NSFileManager *manager = NSFileManager.defaultManager;
        NSURL *legacyRootURL = rootURL.URLByDeletingLastPathComponent;
        NSString *legacyRootPath = legacyRootURL.URLByStandardizingPath.path;
        NSString *legacyPrefix = [legacyRootPath stringByAppendingString:@"/"];
        NSArray<NSURL *> *legacyEntries = [manager contentsOfDirectoryAtURL:legacyRootURL
            includingPropertiesForKeys:@[NSURLIsDirectoryKey]
                               options:NSDirectoryEnumerationSkipsHiddenFiles error:nil] ?: @[];
        for (NSURL *url in legacyEntries) {
            NSNumber *isDirectory = nil;
            [url getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:nil];
            NSString *path = url.URLByStandardizingPath.path;
            if (!isDirectory.boolValue || ![[NSUUID alloc] initWithUUIDString:url.lastPathComponent] ||
                ![path hasPrefix:legacyPrefix]) continue;
            [manager removeItemAtURL:url error:nil];
        }
        NSArray<NSURL *> *directories = [manager contentsOfDirectoryAtURL:rootURL
            includingPropertiesForKeys:@[NSURLIsDirectoryKey, NSURLContentModificationDateKey]
                               options:NSDirectoryEnumerationSkipsHiddenFiles error:nil] ?: @[];
        NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
        NSCharacterSet *nonHex = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet];
        for (NSURL *url in directories) {
            NSNumber *isDirectory = nil;
            NSDate *modified = nil;
            [url getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:nil];
            [url getResourceValue:&modified forKey:NSURLContentModificationDateKey error:nil];
            NSString *name = url.lastPathComponent.lowercaseString;
            if (!isDirectory.boolValue || name.length != CC_SHA256_DIGEST_LENGTH * 2 ||
                [name rangeOfCharacterFromSet:nonHex].location != NSNotFound) continue;
            [candidates addObject:@{@"url": url, @"date": modified ?: NSDate.distantPast}];
        }
        [candidates sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [b[@"date"] compare:a[@"date"]];
        }];
        NSString *rootPath = rootURL.URLByStandardizingPath.path;
        NSString *rootPrefix = [rootPath stringByAppendingString:@"/"];
        NSString *currentPath = currentURL.URLByStandardizingPath.path;
        NSUInteger retainedOtherConfigurations = 0;
        NSUInteger maximumOthers = NMLMaximumPersistentCacheConfigurations > 0
            ? NMLMaximumPersistentCacheConfigurations - 1 : 0;
        for (NSDictionary *candidate in candidates) {
            NSURL *url = candidate[@"url"];
            NSString *path = url.URLByStandardizingPath.path;
            if ([path isEqualToString:currentPath]) continue;
            if (retainedOtherConfigurations < maximumOthers) {
                retainedOtherConfigurations++;
                continue;
            }
            if (![path hasPrefix:rootPrefix]) continue;
            NSError *cleanupError = nil;
            if ([manager removeItemAtURL:url error:&cleanupError]) {
                NMLLog(@"Removed stale persistent CSV cache %@", url.lastPathComponent);
            } else if (cleanupError) {
                NMLLog(@"WARNING: could not remove persistent CSV cache %@: %@",
                    url.lastPathComponent, cleanupError.localizedDescription);
            }
        }
    });
}

NSString *NMLTransformAndroidPath(NSString *string, NSURL *modDirectoryURL, NSURL *modsDirectoryURL) {
    if (!string.length) return string;
    if (![string containsString:@"/data/data/"] && ![string containsString:@"/data/user/0/"]) {
        return string;
    }

    static NSRegularExpression *modRegex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *pattern = @"(file://(?:localhost)?/|file:///)?/data/(?:data|user/0)/[^/]+/(mods|files)(?:/([^/#?\"'\\s]+))?(/[^#?\"'\\s]*)?([#?][^\"'\\s]*)?";
        modRegex = [NSRegularExpression regularExpressionWithPattern:pattern
                                                             options:NSRegularExpressionCaseInsensitive
                                                               error:nil];
    });

    NSMutableString *result = [string mutableCopy];
    NSArray<NSTextCheckingResult *> *matches = [modRegex matchesInString:result options:0 range:NSMakeRange(0, result.length)];
    for (NSTextCheckingResult *match in [matches reverseObjectEnumerator]) {
        NSRange fullRange = [match rangeAtIndex:0];
        BOOL hasFileScheme = [match rangeAtIndex:1].location != NSNotFound;
        NSString *folderType = [result substringWithRange:[match rangeAtIndex:2]];
        NSString *idOrFirstSegment = [match rangeAtIndex:3].location != NSNotFound ? [result substringWithRange:[match rangeAtIndex:3]] : @"";
        NSString *subpath = [match rangeAtIndex:4].location != NSNotFound ? [result substringWithRange:[match rangeAtIndex:4]] : @"";
        NSString *trailing = [match rangeAtIndex:5].location != NSNotFound ? [result substringWithRange:[match rangeAtIndex:5]] : @"";

        NSString *resolvedPath = nil;
        if ([folderType caseInsensitiveCompare:@"mods"] == NSOrderedSame) {
            NSString *modId = idOrFirstSegment;
            NSString *rel = [subpath hasPrefix:@"/"] ? [subpath substringFromIndex:1] : subpath;

            if (modDirectoryURL) {
                BOOL isSameId = [modDirectoryURL.lastPathComponent caseInsensitiveCompare:modId] == NSOrderedSame;
                BOOL fileExistsInCurrentMod = rel.length && [NSFileManager.defaultManager fileExistsAtPath:[modDirectoryURL URLByAppendingPathComponent:rel].path];
                if (isSameId || fileExistsInCurrentMod) {
                    resolvedPath = rel.length ? [modDirectoryURL URLByAppendingPathComponent:rel].path : modDirectoryURL.path;
                }
            }
            if (!resolvedPath) {
                NSURL *baseModsURL = modsDirectoryURL ?: [modDirectoryURL URLByDeletingLastPathComponent];
                if (baseModsURL) {
                    NSURL *targetModURL = [baseModsURL URLByAppendingPathComponent:modId];
                    resolvedPath = rel.length ? [targetModURL URLByAppendingPathComponent:rel].path : targetModURL.path;
                }
            }
        } else {
            NSString *rel = idOrFirstSegment;
            if (subpath.length) rel = [rel stringByAppendingPathComponent:subpath];
            NSURL *documentsURL = [NSFileManager.defaultManager URLForDirectory:NSDocumentDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:nil];
            resolvedPath = rel.length ? [documentsURL URLByAppendingPathComponent:rel].path : documentsURL.path;
        }

        if (resolvedPath.length) {
            NSString *replacement = hasFileScheme
                ? [NSString stringWithFormat:@"file://%@%@", resolvedPath, trailing ?: @""]
                : [NSString stringWithFormat:@"%@%@", resolvedPath, trailing ?: @""];
            [result replaceCharactersInRange:fullRange withString:replacement];
        }
    }
    return [result copy];
}

static id NMLSanitizePatchObject(id object, NSURL *modDirectoryURL, NSURL *modsDirectoryURL) {
    if ([object isKindOfClass:NSString.class]) {
        return NMLTransformAndroidPath((NSString *)object, modDirectoryURL, modsDirectoryURL);
    }
    if ([object isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *transformed = [NSMutableDictionary dictionaryWithCapacity:[object count]];
        for (id key in (NSDictionary *)object) {
            transformed[key] = NMLSanitizePatchObject(object[key], modDirectoryURL, modsDirectoryURL);
        }
        return transformed;
    }
    if ([object isKindOfClass:NSArray.class]) {
        NSMutableArray *transformed = [NSMutableArray arrayWithCapacity:[object count]];
        for (id item in (NSArray *)object) {
            [transformed addObject:NMLSanitizePatchObject(item, modDirectoryURL, modsDirectoryURL)];
        }
        return transformed;
    }
    return object;
}

- (void)addPatchContent:(NSDictionary *)content fromDirectory:(NSURL *)directory {
    NSArray<NSString *> *patchPaths;
    id rawPatches = content[@"@patches"];
    if ([rawPatches isKindOfClass:NSString.class]) patchPaths = @[rawPatches];
    else if ([rawPatches isKindOfClass:NSArray.class]) patchPaths = rawPatches;
    else patchPaths = @[];

    NSMutableArray<NSDictionary *> *patchObjects = [NSMutableArray array];
    if (patchPaths.count) {
        for (id path in patchPaths) {
            if (![path isKindOfClass:NSString.class]) {
                NMLLog(@"Ignored a non-string @patches entry in %@", directory.lastPathComponent);
                continue;
            }
            NSURL *patchURL = [directory URLByAppendingPathComponent:path];
            NSError *patchError = nil;
            NSDictionary *patch = NMLReadJSON(patchURL, &patchError);
            if (patch) {
                [patchObjects addObject:patch];
                NMLLog(@"Loaded patch JSON %@", patchURL.path);
            } else {
                NMLLog(@"ERROR reading patch JSON %@: %@", patchURL.path,
                    patchError.localizedDescription ?: @"unknown error");
            }
        }
    } else {
        [patchObjects addObject:content];
    }
    for (NSDictionary *patch in patchObjects) {
        [patch enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
            if (![key isKindOfClass:NSString.class] || [key hasPrefix:@"@"] || [key isEqualToString:@"$schema"] ||
                ![value isKindOfClass:NSDictionary.class]) return;
            NSString *normalizedKey = [key lowercaseString];
            NSMutableDictionary *table = [self.patchesByTable[normalizedKey] mutableCopy] ?: [NSMutableDictionary dictionary];
            NSDictionary *sanitizedValue = NMLSanitizePatchObject(value, directory, self.modsDirectoryURL);
            [NMLArtworkPatcher mergeDictionary:table withDictionary:sanitizedValue];
            self.patchesByTable[normalizedKey] = table;
            NMLLog(@"Registered %lu patch target(s) for table %@", (unsigned long)[value count], key);
        }];
    }
}

- (void)registerFilesAtRoot:(NSURL *)root {
    NSNumber *isDirectory = nil;
    [root getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:nil];
    if (!isDirectory.boolValue) return;
    NSDirectoryEnumerator<NSURL *> *enumerator = [NSFileManager.defaultManager enumeratorAtURL:root
        includingPropertiesForKeys:@[NSURLIsRegularFileKey] options:NSDirectoryEnumerationSkipsHiddenFiles
        errorHandler:^BOOL(NSURL *url, NSError *error) { return YES; }];
    NSString *prefix = [root.path hasSuffix:@"/"] ? root.path : [root.path stringByAppendingString:@"/"];
    NSUInteger count = 0;
    for (NSURL *file in enumerator) {
        NSNumber *regular = nil;
        [file getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil];
        if (!regular.boolValue) continue;
        NSString *relative = [file.path substringFromIndex:prefix.length];
        relative = [relative stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
        if ([relative.pathExtension.lowercaseString isEqualToString:@"csv"]) continue;
        NSString *name = relative.lastPathComponent.lowercaseString;
        if (![relative containsString:@"/"] && [name hasPrefix:@"icon"] && [name hasSuffix:@".png"]) continue;
        self.fileOverrides[NMLNormalizedResourceKey(relative)] = file;
        count++;
    }
    if (count) NMLLog(@"Registered %lu file override(s) from %@", (unsigned long)count, root.path);
}

- (void)loadContent:(NSDictionary *)content rootName:(NSString *)rootName directory:(NSURL *)directory {
    [self addPatchContent:content fromDirectory:directory];
    NSString *root = [content[@"@root"] isKindOfClass:NSString.class] ? content[@"@root"] : rootName;
    NSURL *assetRoot = root.length ? [directory URLByAppendingPathComponent:root isDirectory:YES] : directory;
    [self registerFilesAtRoot:assetRoot];
}

- (void)reload {
    NSURL *activeCacheDirectory = nil;
    BOOL scheduleCacheCleanup = NO;
    [self.patchBuildLock lock];
    @try {
        [self.lock lock];
        @try {
            NMLLog(@"Reloading modification index");
    [self.patchesByTable removeAllObjects];
    [self.fileOverrides removeAllObjects];
    [self.loggedOverridePaths removeAllObjects];
    [self.loggedPatchedPaths removeAllObjects];
    NSMutableArray<NMLModification *> *mods = [NSMutableArray array];
    NSArray<NSURL *> *directories = [NSFileManager.defaultManager contentsOfDirectoryAtURL:self.modsDirectoryURL
        includingPropertiesForKeys:@[NSURLIsDirectoryKey] options:NSDirectoryEnumerationSkipsHiddenFiles error:nil] ?: @[];
    directories = [directories sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
        return [a.lastPathComponent compare:b.lastPathComponent];
    }];
    for (NSURL *directory in directories) {
        if ([directory.lastPathComponent hasPrefix:@"."] || [self isCleanupDeferredForURL:directory]) continue;
        NSError *contentError = nil;
        NSDictionary *content = NMLReadJSON([directory URLByAppendingPathComponent:@"content.json"], &contentError);
        if (!content) {
            NMLLog(@"ERROR loading %@/content.json: %@", directory.lastPathComponent,
                contentError.localizedDescription ?: @"unknown error");
            continue;
        }
        NSError *modelError = nil;
        NMLModification *mod = [NMLModification modificationWithContent:content identifier:directory.lastPathComponent
                                                            directoryURL:directory error:&modelError];
        if (!mod) {
            NMLLog(@"ERROR parsing modification %@: %@", directory.lastPathComponent,
                modelError.localizedDescription ?: @"unknown error");
            continue;
        }
        NSURL *iconURL = [directory URLByAppendingPathComponent:@"icon.png"];
        NSData *iconData = [NSData dataWithContentsOfURL:iconURL options:NSDataReadingMappedIfSafe error:nil];
        mod.icon = NMLIconImageFromData(iconData);
        mod.enabled = [self isModEnabled:mod];
        [mods addObject:mod];
        NMLLog(@"Found mod %@ (%@): enabled=%@ compatible=%@, %lu feature(s)", mod.title, mod.identifier,
            mod.enabled ? @"yes" : @"no", mod.compatible ? @"yes" : @"no", (unsigned long)mod.features.count);
    }
    NSArray<NSString *> *savedOrder = [NSUserDefaults.standardUserDefaults arrayForKey:NMLModificationPriorityOrderKey] ?: @[];
    NSMutableDictionary<NSString *, NSNumber *> *savedRanks = [NSMutableDictionary dictionary];
    [savedOrder enumerateObjectsUsingBlock:^(id value, NSUInteger index, BOOL *stop) {
        if ([value isKindOfClass:NSString.class] && !savedRanks[[value lowercaseString]]) {
            savedRanks[[value lowercaseString]] = @(index);
        }
    }];
    [mods sortUsingComparator:^NSComparisonResult(NMLModification *a, NMLModification *b) {
        NSNumber *aRank = savedRanks[a.identifier.lowercaseString];
        NSNumber *bRank = savedRanks[b.identifier.lowercaseString];
        if (aRank && bRank) return [aRank compare:bRank];
        if (aRank) return NSOrderedAscending;
        if (bRank) return NSOrderedDescending;
        return [a.title localizedCaseInsensitiveCompare:b.title];
    }];
    for (NMLModification *mod in mods.reverseObjectEnumerator) {
        if (!mod.enabled) continue;
        [self loadContent:mod.content rootName:mod.root directory:mod.directoryURL];
        for (NMLFeature *feature in mod.features) {
            if ([self isFeatureEnabled:feature inModification:mod]) {
                [self loadContent:feature.content rootName:feature.root directory:mod.directoryURL];
            }
        }
    }
    NSString *configurationKey = NMLPatchConfigurationCacheKey(self.patchesByTable);
    if (!configurationKey.length) {
        NSData *nonce = [NSUUID.UUID.UUIDString dataUsingEncoding:NSUTF8StringEncoding];
        configurationKey = NMLSHA256Hex(nonce.bytes, nonce.length);
        NMLLog(@"WARNING: patch configuration was not JSON-serializable; using a non-reusable cache key");
    }
    self.cacheDirectoryURL = [self.cacheRootURL URLByAppendingPathComponent:configurationKey isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:self.cacheDirectoryURL
                           withIntermediateDirectories:YES attributes:nil error:nil];
    [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate: NSDate.date}
                                    ofItemAtPath:self.cacheDirectoryURL.path error:nil];
    NMLLog(@"Persistent CSV cache configuration: %@", [configurationKey substringToIndex:12]);
    activeCacheDirectory = self.cacheDirectoryURL;
    if (!self.persistentCacheCleanupScheduled) {
        self.persistentCacheCleanupScheduled = YES;
        scheduleCacheCleanup = YES;
    }
    self.modifications = mods;
    NMLLog(@"Reload complete: %lu mod(s), %lu patched table(s), %lu file override(s)",
        (unsigned long)mods.count, (unsigned long)self.patchesByTable.count,
        (unsigned long)self.fileOverrides.count);
            NMLResourceGeneration.fetch_add(1, std::memory_order_release);
        } @finally {
            [self.lock unlock];
        }
    } @finally {
        [self.patchBuildLock unlock];
    }
    if (scheduleCacheCleanup && activeCacheDirectory) {
        [self schedulePersistentCacheCleanupKeepingURL:activeCacheDirectory];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:NMLModManagerDidReloadNotification object:self];
    });
}

- (NSSet<NSString *> *)activeResourcePathsForCacheInvalidation {
    [self.lock lock];
    NSMutableSet<NSString *> *paths = [NSMutableSet setWithCapacity:
        self.fileOverrides.count + self.patchesByTable.count * 3];
    for (NSString *relative in self.fileOverrides) {
        NSString *normalized = NMLNormalizedResourceKey(relative);
        if (normalized.length) [paths addObject:normalized];
    }
    for (NSString *table in self.patchesByTable) {
        if (![table isKindOfClass:NSString.class] || !table.length ||
            ![table isEqualToString:table.lastPathComponent]) continue;
        NSString *filename = [table.pathExtension.lowercaseString isEqualToString:@"csv"]
            ? table : [table stringByAppendingPathExtension:@"csv"];
        for (NSString *directory in @[@"csv_logic", @"csv_client", @"localization"]) {
            [paths addObject:[[directory stringByAppendingPathComponent:filename] lowercaseString]];
        }
    }
    [self.lock unlock];
    return [paths copy];
}

- (NSString *)relativeResourcePath:(NSString *)path {
    NSString *normalized = [path stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    if ([normalized.lowercaseString hasPrefix:@"asset:"]) {
        normalized = [normalized substringFromIndex:6];
        while ([normalized hasPrefix:@"/"]) normalized = [normalized substringFromIndex:1];
        return normalized.length ? normalized : nil;
    }
    for (NSString *marker in @[@"/update/", @"/updated/", @"/res/"]) {
        NSRange range = [normalized rangeOfString:marker options:NSBackwardsSearch];
        if (range.location != NSNotFound) return [normalized substringFromIndex:NSMaxRange(range)];
    }
    for (NSString *prefix in @[@"update/", @"updated/", @"res/"]) {
        if ([normalized hasPrefix:prefix]) return [normalized substringFromIndex:prefix.length];
    }
    NSString *first = [normalized componentsSeparatedByString:@"/"].firstObject.lowercaseString;
    static NSSet<NSString *> *resourceRoots;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        resourceRoots = [NSSet setWithArray:@[@"badge", @"csv_client", @"csv_logic", @"ecc", @"font", @"image",
            @"json", @"laserbox", @"localization", @"migration", @"movie", @"music", @"sc", @"sc3d",
            @"sfx", @"shader", @"toml"]];
    });
    if (![normalized hasPrefix:@"/"] && [resourceRoots containsObject:first]) return normalized;
    return nil;
}

- (NSString *)originalPathForRelativeResourcePath:(NSString *)relative {
    if (!relative.length) return nil;
    NSString *home = NSHomeDirectory();
    NSURL *homeURL = [NSURL fileURLWithPath:home isDirectory:YES];
    NSMutableArray<NSURL *> *roots = [NSMutableArray arrayWithArray:@[
        [[homeURL URLByAppendingPathComponent:@"Documents" isDirectory:YES]
            URLByAppendingPathComponent:@"update" isDirectory:YES],
        [[homeURL URLByAppendingPathComponent:@"Documents" isDirectory:YES]
            URLByAppendingPathComponent:@"updated" isDirectory:YES],
        [[[homeURL URLByAppendingPathComponent:@"Library" isDirectory:YES]
            URLByAppendingPathComponent:@"Application Support" isDirectory:YES]
            URLByAppendingPathComponent:@"update" isDirectory:YES],
        [[[homeURL URLByAppendingPathComponent:@"Library" isDirectory:YES]
            URLByAppendingPathComponent:@"Caches" isDirectory:YES]
            URLByAppendingPathComponent:@"update" isDirectory:YES]
    ]];
    NSURL *bundleResources = NSBundle.mainBundle.resourceURL;
    if (bundleResources) [roots addObject:[bundleResources URLByAppendingPathComponent:@"res" isDirectory:YES]];
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSURL *root in roots) {
        NSURL *candidate = [root URLByAppendingPathComponent:relative];
        if ([fm fileExistsAtPath:candidate.path]) return candidate.path;
        candidate = [[root URLByAppendingPathComponent:@"res" isDirectory:YES]
            URLByAppendingPathComponent:relative];
        if ([fm fileExistsAtPath:candidate.path]) return candidate.path;
    }
    return nil;
}

- (NSString *)bundledPathForRelativeResourcePath:(NSString *)relative {
    NSURL *resources = NSBundle.mainBundle.resourceURL;
    if (!resources || !relative.length) return nil;
    NSString *path = [[resources URLByAppendingPathComponent:@"res" isDirectory:YES]
        URLByAppendingPathComponent:relative].path;
    return [NSFileManager.defaultManager fileExistsAtPath:path] ? path : nil;
}

- (void)preparePatchedResources {
    BOOL previousInitializing = NMLManagerInitializing;
    NMLManagerInitializing = YES;
    @try {
        [self.lock lock];
        NSArray<NSString *> *tables = [self.patchesByTable.allKeys
            sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
        [self.lock unlock];
        if (!tables.count) return;
        NMLLog(@"Preparing %lu patched CSV table(s) before the next game data load", (unsigned long)tables.count);
        NSUInteger prepared = 0;
        for (NSString *table in tables) {
            if (![table isEqualToString:table.lastPathComponent]) {
                NMLLog(@"WARNING: ignored unsafe CSV table name '%@'", table);
                continue;
            }
            BOOL tablePrepared = NO;
            for (NSString *directory in @[@"csv_logic", @"csv_client", @"localization"]) {
                NSString *relative = [NSString stringWithFormat:@"%@/%@.csv", directory, table];
                NSString *sourcePath = [self originalPathForRelativeResourcePath:relative];
                if (!sourcePath.length) continue;
                if ([self replacementPathForOriginalPath:sourcePath].length) {
                    tablePrepared = YES;
                    prepared++;
                    break;
                }
            }
            if (!tablePrepared) NMLLog(@"WARNING: no usable source CSV found for patch table %@", table);
        }
        NMLLog(@"Prepared %lu/%lu patched CSV table(s)",
            (unsigned long)prepared, (unsigned long)tables.count);
    } @finally {
        NMLManagerInitializing = previousInitializing;
    }
}

- (NSString *)replacementPathForOriginalPath:(NSString *)path {
    if (!path.length) return nil;
    [self.lock lock];
    NSString *relative = [self relativeResourcePath:path];
    if (!relative.length) { [self.lock unlock]; return nil; }

    NSString *resourceKey = NMLNormalizedResourceKey(relative);
    NSURL *override = self.fileOverrides[resourceKey];
    if (override) {
        NSString *replacement = override.path;
        BOOL shouldLog = ![self.loggedOverridePaths containsObject:resourceKey];
        if (shouldLog) {
            [self.loggedOverridePaths addObject:resourceKey];
        }
        [self.lock unlock];
        if (shouldLog) NMLLog(@"Override hit: %@ -> %@", relative, replacement);
        return replacement;
    }
    if (![[relative.pathExtension lowercaseString] isEqualToString:@"csv"]) {
        [self.lock unlock];
        return nil;
    }
    NSString *tableName = relative.lastPathComponent.stringByDeletingPathExtension.lowercaseString;
    NSDictionary *patch = self.patchesByTable[tableName];
    if (!patch) {
        [self.lock unlock];
        return nil;
    }
    NSURL *cacheDirectoryURL = self.cacheDirectoryURL;
    [self.lock unlock];

    NSString *safeRelative = [relative stringByReplacingOccurrencesOfString:@".." withString:@"_"];
    [self.patchBuildLock lock];
    @try {
        NSError *error = nil;
        NSString *sourcePath = [NSFileManager.defaultManager fileExistsAtPath:path]
            ? path : [self originalPathForRelativeResourcePath:relative];
        if (!sourcePath.length) {
            error = NMLManagerError(9, [NSString stringWithFormat:@"Original resource was not found for %@.", relative]);
        }
        NSString *sourceHash = sourcePath.length ? NMLFileSHA256Hex(sourcePath, nil) : nil;
        NSURL *destination = sourceHash.length
            ? [[cacheDirectoryURL URLByAppendingPathComponent:sourceHash isDirectory:YES]
                URLByAppendingPathComponent:safeRelative] : nil;
        if (destination && [NSFileManager.defaultManager fileExistsAtPath:destination.path]) {
            NSString *replacement = destination.path;
            [self.lock lock];
            BOOL shouldLog = ![self.loggedPatchedPaths containsObject:relative];
            if (shouldLog) [self.loggedPatchedPaths addObject:relative];
            [self.lock unlock];
            if (shouldLog) NMLLog(@"Persistent patched CSV cache hit: %@ -> %@", relative, replacement);
            return replacement;
        }
        NMLLog(@"Applying %lu patch target(s) to %@", (unsigned long)patch.count, relative);
        NSData *source = sourcePath.length
            ? [NSData dataWithContentsOfFile:sourcePath options:NSDataReadingMappedIfSafe error:&error] : nil;
        if (source && !sourceHash.length) {
            sourceHash = NMLSHA256Hex(source.bytes, source.length);
            destination = [[cacheDirectoryURL URLByAppendingPathComponent:sourceHash isDirectory:YES]
                URLByAppendingPathComponent:safeRelative];
            if ([NSFileManager.defaultManager fileExistsAtPath:destination.path]) return destination.path;
        }
        NSData *patched = source ? [NMLArtworkPatcher patchCSVData:source patch:patch error:&error] : nil;
        if (!patched) {
            NSString *bundledPath = [self bundledPathForRelativeResourcePath:relative];
            if (bundledPath.length && ![bundledPath isEqualToString:sourcePath]) {
                NMLLog(@"WARNING: %@ could not be patched from %@ (%@); trying bundled CSV",
                    relative, sourcePath ?: @"missing source", error.localizedDescription ?: @"unknown error");
                NSError *fallbackError = nil;
                NSData *bundledSource = [NSData dataWithContentsOfFile:bundledPath
                    options:NSDataReadingMappedIfSafe error:&fallbackError];
                NSString *bundledHash = bundledSource ? NMLSHA256Hex(bundledSource.bytes, bundledSource.length) : nil;
                NSURL *bundledDestination = bundledHash.length
                    ? [[cacheDirectoryURL URLByAppendingPathComponent:bundledHash isDirectory:YES]
                        URLByAppendingPathComponent:safeRelative] : nil;
                if (bundledDestination && [NSFileManager.defaultManager fileExistsAtPath:bundledDestination.path]) {
                    NMLLog(@"Persistent bundled CSV cache hit for %@", relative);
                    return bundledDestination.path;
                }
                NSData *bundledPatched = bundledSource ?
                    [NMLArtworkPatcher patchCSVData:bundledSource patch:patch error:&fallbackError] : nil;
                if (bundledPatched) {
                    source = bundledSource;
                    patched = bundledPatched;
                    destination = bundledDestination;
                    error = nil;
                    NMLLog(@"Using bundled CSV fallback for %@", relative);
                } else {
                    error = fallbackError ?: error;
                }
            }
        }
        if (patched && destination) {
            [NSFileManager.defaultManager createDirectoryAtURL:destination.URLByDeletingLastPathComponent
                                   withIntermediateDirectories:YES attributes:nil error:nil];
            if (![patched writeToURL:destination options:NSDataWritingAtomic error:&error]) patched = nil;
        } else if (patched) {
            error = NMLManagerError(11, [NSString stringWithFormat:@"Could not identify cache source for %@.", relative]);
            patched = nil;
        }
        if (error || !patched) {
            NMLLog(@"ERROR patching %@: %@", relative, error.localizedDescription ?: @"unknown error");
        } else {
            NMLLog(@"Patched %@ successfully (%lu -> %lu bytes)", relative,
                (unsigned long)source.length, (unsigned long)patched.length);
        }
        return patched && !error ? destination.path : nil;
    } @finally {
        [self.patchBuildLock unlock];
    }
}

- (BOOL)removeModification:(NMLModification *)mod error:(NSError **)error {
    if (!mod.directoryURL) return NO;
    NSString *root = self.modsDirectoryURL.URLByStandardizingPath.path;
    NSString *target = mod.directoryURL.URLByStandardizingPath.path;
    if (![target hasPrefix:[root stringByAppendingString:@"/"]]) {
        if (error) *error = NMLManagerError(2, @"Refusing to remove a path outside the mod directory.");
        return NO;
    }
    if (![NSFileManager.defaultManager fileExistsAtPath:target]) {
        if (error) *error = NMLManagerError(10, @"The modification directory no longer exists.");
        return NO;
    }
    [self deferCleanupOfURL:mod.directoryURL];
    NMLLog(@"Uninstalled %@ (%@); files retained safely until the next cold launch", mod.title, mod.identifier);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:[self modEnabledKey:mod]];
    for (NMLFeature *feature in mod.features) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:[self featureKey:feature mod:mod]];
    }
    [self reload];
    return YES;
}

- (NMLModification *)previewArchive:(NMLZipArchive *)archive sourceURL:(NSURL *)archiveURL
                               error:(NSError **)error {
    BOOL unsignedZIP = self.allowsUnsignedZIPArchives &&
        [archiveURL.pathExtension caseInsensitiveCompare:@"zip"] == NSOrderedSame;

    NSString *manifestName = NMLArchiveEntryNamed(archive, @"META-INF/MANIFEST.MF");
    NSData *manifest = manifestName ? [archive dataForEntry:manifestName maximumSize:1024 * 1024 error:error] : nil;
    NSString *identifier = manifest ? NMLManifestValue(manifest, @"Modification-Id") : nil;
    if ((!identifier.length || ![[NSUUID alloc] initWithUUIDString:identifier]) && !unsignedZIP) {
        if (error) *error = NMLManagerError(manifestName ? 4 : 3,
            manifestName ? @"JAR manifest has no valid Modification-Id." : @"Archive has no JAR manifest.");
        return nil;
    }

    NSString *contentName = [archive.entryNames containsObject:@"content.json"] ? @"content.json" : nil;
    if (!contentName) {
        if (error) *error = NMLManagerError(8, @"Archive has no content.json at its root.");
        return nil;
    }
    NSData *contentData = [archive dataForEntry:contentName maximumSize:5 * 1024 * 1024 error:error];
    NSDictionary *content = contentData ? [NSJSONSerialization JSONObjectWithData:contentData options:0 error:error] : nil;
    if (![content isKindOfClass:NSDictionary.class]) return nil;
    if (!identifier.length || ![[NSUUID alloc] initWithUUIDString:identifier]) {
        identifier = NMLUnsignedIdentifier(content, archiveURL);
    }

    NMLModification *preview = [NMLModification modificationWithContent:content identifier:identifier
                                                            directoryURL:nil error:error];
    if (!preview) return nil;
    NSNumber *archiveSize = nil;
    [archiveURL getResourceValue:&archiveSize forKey:NSURLFileSizeKey error:nil];
    preview.archiveSize = archiveSize.unsignedLongLongValue;
    NSString *iconName = NMLArchiveEntryNamed(archive, @"icon.png");
    NSData *iconData = iconName ? [archive dataForEntry:iconName maximumSize:8 * 1024 * 1024 error:nil] : nil;
    preview.icon = iconData ? NMLIconImageFromData(iconData) : nil;
    NMLLog(@"Archive metadata OK: %@ (%@), unsigned ZIP mode=%@", preview.title, preview.identifier,
        unsignedZIP ? @"yes" : @"no");
    return preview;
}

- (NMLModification *)previewArchiveAtURL:(NSURL *)archiveURL error:(NSError **)error {
    NMLLog(@"Inspecting archive %@", archiveURL.lastPathComponent);
    NMLZipArchive *archive = [NMLZipArchive archiveWithURL:archiveURL error:error];
    if (!archive) {
        NMLLog(@"ERROR opening archive %@: %@", archiveURL.lastPathComponent,
            error && *error ? (*error).localizedDescription : @"unknown error");
        return nil;
    }
    return [self previewArchive:archive sourceURL:archiveURL error:error];
}

- (NMLModification *)installArchiveAtURL:(NSURL *)archiveURL
                                  progress:(void (^)(unsigned long long, unsigned long long))progress
                                     error:(NSError **)error {
    NMLLog(@"Inspecting archive %@ for installation", archiveURL.lastPathComponent);
    NMLZipArchive *archive = [NMLZipArchive archiveWithURL:archiveURL error:error];
    if (!archive) {
        NMLLog(@"ERROR opening archive %@: %@", archiveURL.lastPathComponent,
            error && *error ? (*error).localizedDescription : @"unknown error");
        return nil;
    }
    NMLModification *preview = [self previewArchive:archive sourceURL:archiveURL error:error];
    if (!preview) return nil;
    NSString *identifier = preview.identifier;
    NSDictionary *content = preview.content;
    BOOL unsignedZIP = self.allowsUnsignedZIPArchives &&
        [archiveURL.pathExtension caseInsensitiveCompare:@"zip"] == NSOrderedSame;

    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *lowerID = identifier.lowercaseString;
    NSURL *staging = [self.modsDirectoryURL URLByAppendingPathComponent:
        [@".install-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    if (![archive extractToDirectory:staging skippingRoots:[NSSet setWithObject:@"META-INF"]
                            progress:progress error:error]) {
        NMLLog(@"ERROR extracting %@: %@", archiveURL.lastPathComponent,
            error && *error ? (*error).localizedDescription : @"unknown error");
        [fm removeItemAtURL:staging error:nil];
        return nil;
    }
    if (!unsignedZIP && ![NMLJarSignatureVerifier verifyArchive:archive extractedDirectory:staging error:error]) {
        NMLLog(@"ERROR verifying signature for %@: %@", archiveURL.lastPathComponent,
            error && *error ? (*error).localizedDescription : @"unknown error");
        [fm removeItemAtURL:staging error:nil];
        return nil;
    }
    [fm removeItemAtURL:[staging URLByAppendingPathComponent:@"build" isDirectory:YES] error:nil];
    NSURL *target = [self.modsDirectoryURL URLByAppendingPathComponent:lowerID isDirectory:YES];
    NSURL *backup = [self.modsDirectoryURL URLByAppendingPathComponent:
        [@".backup-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    BOOL hadOld = [fm fileExistsAtPath:target.path];
    if (hadOld && ![fm moveItemAtURL:target toURL:backup error:error]) {
        NMLLog(@"ERROR backing up existing mod %@: %@", identifier,
            error && *error ? (*error).localizedDescription : @"unknown error");
        [fm removeItemAtURL:staging error:nil];
        return nil;
    }
    if (hadOld) [self deferCleanupOfURL:backup];
    if (![fm moveItemAtURL:staging toURL:target error:error]) {
        NMLLog(@"ERROR committing installation %@: %@", identifier,
            error && *error ? (*error).localizedDescription : @"unknown error");
        if (hadOld) {
            [fm moveItemAtURL:backup toURL:target error:nil];
            [self cancelDeferredCleanupOfURL:backup];
        }
        [fm removeItemAtURL:staging error:nil];
        return nil;
    }
    [self cancelDeferredCleanupOfURL:target];
    NMLModification *installedPreview = [NMLModification modificationWithContent:content identifier:identifier
                                                                      directoryURL:target error:error];
    if (!installedPreview) return nil;
    if (installedPreview.compatible) {
        [NSUserDefaults.standardUserDefaults setInteger:NMLGameVersionCode() forKey:[self modEnabledKey:installedPreview]];
    } else {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:[self modEnabledKey:installedPreview]];
    }
    for (NMLFeature *feature in installedPreview.features) {
        if (!feature.defaultEnabled) {
            NSString *key = [self featureKey:feature mod:installedPreview];
            if (![NSUserDefaults.standardUserDefaults objectForKey:key]) {
                [NSUserDefaults.standardUserDefaults setBool:NO forKey:key];
            }
        }
    }
    [self reload];
    NMLLog(@"Installed %@ (%@), enabled=%@", installedPreview.title, installedPreview.identifier,
        installedPreview.compatible ? @"yes" : @"no");
    for (NMLModification *mod in self.modifications) {
        if ([mod.identifier isEqualToString:lowerID]) return mod;
    }
    return installedPreview;
}

- (void)fetchRemoteLibraryWithCompletion:(void (^)(NSArray<NMLRemoteModification *> *, NSDictionary<NSString *, NSString *> *, NSError *))completion {
    NSURL *indexURL = [NSURL URLWithString:self.libraryIndexURLString];
    if (![indexURL.scheme.lowercaseString isEqualToString:@"https"] || !indexURL.host.length) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, nil, NMLManagerError(5, @"The Library index URL must be a valid HTTPS address."));
        });
        return;
    }
    NMLLog(@"Fetching modification library from %@", indexURL.absoluteString);
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:indexURL];
    [request setValue:NMLGameVersionString() forHTTPHeaderField:@"X-Game-Version"];
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSMutableArray<NMLRemoteModification *> *mods = [NSMutableArray array];
        NSMutableDictionary<NSString *, NSString *> *categories = [NSMutableDictionary dictionary];
        if (!error && [response isKindOfClass:NSHTTPURLResponse.class]) {
            NSInteger status = ((NSHTTPURLResponse *)response).statusCode;
            if (status < 200 || status >= 300) {
                error = NMLManagerError(5, [NSString stringWithFormat:@"Remote library returned HTTP %ld.", (long)status]);
            }
        }
        if (!error && !data.length) error = NMLManagerError(5, @"Remote library returned an empty response.");
        if (!error) {
            id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
            NSArray *library = [object isKindOfClass:NSDictionary.class] && [object[@"library"] isKindOfClass:NSArray.class]
                ? object[@"library"] : nil;
            if (!library && !error) error = NMLManagerError(5, @"Remote library response is invalid.");
            NSDictionary *categoryJSON = [object isKindOfClass:NSDictionary.class] && [object[@"categories"] isKindOfClass:NSDictionary.class]
                ? object[@"categories"] : @{};
            [categoryJSON enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
                if ([key isKindOfClass:NSString.class]) categories[key] = NMLLocalizedString(value, key);
            }];
            for (NSDictionary *item in library ?: @[]) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                NSString *identifier = [item[@"id"] isKindOfClass:NSString.class] ? item[@"id"] : @"";
                NSDictionary *meta = [item[@"meta"] isKindOfClass:NSDictionary.class] ? item[@"meta"] : nil;
                NMLModification *base = meta ? [NMLModification modificationWithContent:meta identifier:identifier directoryURL:nil error:nil] : nil;
                NSString *download = [item[@"download_url"] isKindOfClass:NSString.class] ? item[@"download_url"] : nil;
                NSURL *downloadURL = download.length ? [[NSURL URLWithString:download relativeToURL:indexURL] absoluteURL] : nil;
                if (!base || ![downloadURL.scheme.lowercaseString isEqualToString:@"https"]) continue;
                NMLRemoteModification *remote = [NMLRemoteModification new];
                remote.identifier = base.identifier;
                remote.title = base.title; remote.titleHTML = base.titleHTML;
                remote.author = base.author; remote.authorHTML = base.authorHTML;
                remote.modDescription = base.modDescription; remote.modDescriptionHTML = base.modDescriptionHTML;
                remote.version = base.version; remote.versionHTML = base.versionHTML; remote.root = base.root;
                remote.patches = base.patches;
                remote.features = base.features; remote.featureGroups = base.featureGroups;
                remote.content = base.content;
                remote.compatible = base.compatible;
                remote.archiveSize = [item[@"size"] respondsToSelector:@selector(unsignedLongLongValue)]
                    ? [item[@"size"] unsignedLongLongValue] : 0;
                remote.downloads = [item[@"downloads"] respondsToSelector:@selector(integerValue)]
                    ? [item[@"downloads"] integerValue] : 0;
                remote.downloadURL = downloadURL;
                NSArray *categoryValues = [meta[@"@categories"] isKindOfClass:NSArray.class] ? meta[@"@categories"] : @[];
                NSMutableArray<NSString *> *itemCategories = [NSMutableArray array];
                for (id category in categoryValues) {
                    if ([category isKindOfClass:NSString.class] && [category length]) {
                        [itemCategories addObject:category];
                        if (!categories[category]) categories[category] = [category capitalizedString];
                    }
                }
                remote.categories = itemCategories;
                if ([item[@"icon_url"] isKindOfClass:NSString.class]) {
                    NSURL *iconURL = [[NSURL URLWithString:item[@"icon_url"] relativeToURL:indexURL] absoluteURL];
                    if ([iconURL.scheme.lowercaseString isEqualToString:@"https"]) remote.iconURL = iconURL;
                }
                [mods addObject:remote];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(error ? nil : mods, error ? nil : categories, error); });
    }] resume];
}

- (void)downloadRemoteModification:(NMLRemoteModification *)mod
                           progress:(void (^)(double))progress
                         completion:(void (^)(NSURL *, NSError *))completion {
    if (!mod.downloadURL) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, NMLManagerError(6, @"Modification has no valid download URL.")); });
        return;
    }
    NSURLSessionDownloadTask *task = [self.downloadSession downloadTaskWithURL:mod.downloadURL];
    @synchronized (self) {
        if (progress) self.downloadProgress[@(task.taskIdentifier)] = [progress copy];
        self.downloadCompletions[@(task.taskIdentifier)] = [completion copy];
    }
    [task resume];
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask
 didWriteData:(int64_t)bytesWritten totalBytesWritten:(int64_t)totalBytesWritten
 totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    void (^callback)(double) = nil;
    @synchronized (self) { callback = self.downloadProgress[@(downloadTask.taskIdentifier)]; }
    if (callback && totalBytesExpectedToWrite > 0) {
        double value = (double)totalBytesWritten / (double)totalBytesExpectedToWrite;
        dispatch_async(dispatch_get_main_queue(), ^{ callback(value); });
    }
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask
 didFinishDownloadingToURL:(NSURL *)location {
    NSError *copyError = nil;
    if ([downloadTask.response isKindOfClass:NSHTTPURLResponse.class]) {
        NSInteger status = ((NSHTTPURLResponse *)downloadTask.response).statusCode;
        if (status < 200 || status >= 300) {
            copyError = NMLManagerError(7, [NSString stringWithFormat:@"Modification download returned HTTP %ld.", (long)status]);
        }
    }
    NSURL *destination = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%@.NullsBrawlAssets", NSUUID.UUID.UUIDString]]];
    if (!copyError) [NSFileManager.defaultManager copyItemAtURL:location toURL:destination error:&copyError];
    void (^completion)(NSURL *, NSError *) = nil;
    @synchronized (self) { completion = self.downloadCompletions[@(downloadTask.taskIdentifier)]; }
    if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(copyError ? nil : destination, copyError); });
    @synchronized (self) {
        [self.downloadProgress removeObjectForKey:@(downloadTask.taskIdentifier)];
        [self.downloadCompletions removeObjectForKey:@(downloadTask.taskIdentifier)];
    }
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (!error) return;
    void (^completion)(NSURL *, NSError *) = nil;
    @synchronized (self) { completion = self.downloadCompletions[@(task.taskIdentifier)]; }
    if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, error); });
    @synchronized (self) {
        [self.downloadProgress removeObjectForKey:@(task.taskIdentifier)];
        [self.downloadCompletions removeObjectForKey:@(task.taskIdentifier)];
    }
}

@end