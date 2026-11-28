#import "NMLModManager.h"
#import "NMLArtworkPatcher.h"
#import "NMLJarSignatureVerifier.h"
#import "NMLLocalization.h"
#import "NMLLogging.h"
#import "NMLZipArchive.h"
#import <CommonCrypto/CommonDigest.h>
#include <atomic>
#include <climits>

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
static NSString *const NMLLaunchWithoutModsKey = @"nml.settings.launchWithoutMods";
static NSString *const NMLSkipModsOnNextLaunchKey = @"nml.settings.skipModsOnNextLaunch";
static NSString *const NMLPatchedCacheSchema = @"csv-patcher-v2";
static const NSUInteger NMLMaximumPersistentCacheConfigurations = 8;
static thread_local BOOL NMLManagerInitializing = NO;
static std::atomic<NSUInteger> NMLResourceGeneration{1};
static std::atomic_bool NMLModsDisabledForLaunch{false};

BOOL NMLModManagerIsInitializing(void) {
    return NMLManagerInitializing;
}

BOOL NMLRunningWithoutMods(void) {
    return NMLModsDisabledForLaunch.load(std::memory_order_acquire);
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
        if (error) *error = NMLManagerError(11, NMLFormat(@"Could not hash %@.", path.lastPathComponent));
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
            NMLFormat(@"Could not hash %@.", path.lastPathComponent));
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
        if (error && !*error) *error = NMLManagerError(1, NMLText(@"Expected a JSON object."));
        return nil;
    }
    return object;
}

static BOOL NMLASCIIEqualsIgnoreCase(NSString *a, NSString *b) {
    if (!a || !b || a.length != b.length) return NO;
    NSUInteger length = a.length;
    for (NSUInteger i = 0; i < length; i++) {
        unichar ca = [a characterAtIndex:i];
        unichar cb = [b characterAtIndex:i];
        if (ca >= 'A' && ca <= 'Z') ca = (unichar)(ca + ('a' - 'A'));
        if (cb >= 'A' && cb <= 'Z') cb = (unichar)(cb + ('a' - 'A'));
        if (ca != cb) return NO;
    }
    return YES;
}

static BOOL NMLASCIIHasPrefixIgnoreCase(NSString *value, NSString *prefix) {
    if (!value || !prefix || value.length < prefix.length) return NO;
    return NMLASCIIEqualsIgnoreCase([value substringToIndex:prefix.length], prefix);
}

static NSString *NMLCanonicalPathWithDepth(NSString *rawPath, NSUInteger depth) {
    if (!rawPath.length || depth > 16) return @"";
    NSURL *standardized = [NSURL fileURLWithPath:rawPath].URLByStandardizingPath;
    NSString *stdPath = standardized.path;
    if (!stdPath.length) return @"";
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDictionary *itemAttrs = [fm attributesOfItemAtPath:stdPath error:nil];
    if (itemAttrs) {
        if ([itemAttrs[NSFileType] isEqualToString:NSFileTypeSymbolicLink]) {
            NSString *dest = [fm destinationOfSymbolicLinkAtPath:stdPath error:nil];
            if (!dest.length) return @"";
            NSString *next = [dest hasPrefix:@"/"]
                ? dest
                : [stdPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:dest];
            return NMLCanonicalPathWithDepth(next, depth + 1);
        }
        return standardized.URLByResolvingSymlinksInPath.URLByStandardizingPath.path ?: stdPath;
    }
    NSMutableArray<NSString *> *tail = [NSMutableArray array];
    NSURL *cursor = standardized;
    while (cursor.path.length > 1) {
        NSDictionary *cursorAttrs = [fm attributesOfItemAtPath:cursor.path error:nil];
        if (cursorAttrs) {
            NSString *resolvedCursor = nil;
            if ([cursorAttrs[NSFileType] isEqualToString:NSFileTypeSymbolicLink]) {
                NSString *dest = [fm destinationOfSymbolicLinkAtPath:cursor.path error:nil];
                if (!dest.length) return @"";
                NSString *next = [dest hasPrefix:@"/"]
                    ? dest
                    : [cursor.path.stringByDeletingLastPathComponent stringByAppendingPathComponent:dest];
                resolvedCursor = NMLCanonicalPathWithDepth(next, depth + 1);
            } else {
                resolvedCursor = cursor.URLByResolvingSymlinksInPath.URLByStandardizingPath.path ?: cursor.path;
            }
            if (!resolvedCursor.length) return @"";
            NSURL *rebuilt = [NSURL fileURLWithPath:resolvedCursor];
            for (NSString *component in tail) {
                rebuilt = [rebuilt URLByAppendingPathComponent:component];
            }
            return rebuilt.URLByStandardizingPath.path ?: @"";
        }
        if (cursor.lastPathComponent.length) [tail insertObject:cursor.lastPathComponent atIndex:0];
        NSURL *parent = cursor.URLByDeletingLastPathComponent;
        if ([parent.path isEqualToString:cursor.path]) break;
        cursor = parent;
    }
    return stdPath;
}

static NSString *NMLCanonicalPath(NSString *rawPath) {
    return NMLCanonicalPathWithDepth(rawPath, 0);
}

static NSString *NMLCanonicalURLPath(NSURL *url) {
    return url ? NMLCanonicalPath(url.path) : @"";
}

static BOOL NMLPathIsWithinDirectoryPath(NSString *canonicalPath, NSString *canonicalDirectory) {
    if (!canonicalPath.length || !canonicalDirectory.length) return NO;
    if ([canonicalDirectory isEqualToString:@"/"]) return [canonicalPath hasPrefix:@"/"];
    return [canonicalPath isEqualToString:canonicalDirectory] ||
        [canonicalPath hasPrefix:[canonicalDirectory stringByAppendingString:@"/"]];
}

static NSString *NMLSanitizeRelativeResourcePath(NSString *rawPath) {
    if (!rawPath.length) return nil;
    NSString *normalized = [rawPath stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    NSMutableArray<NSString *> *cleanParts = [NSMutableArray array];
    for (NSString *segment in [normalized componentsSeparatedByString:@"/"]) {
        if (!segment.length || [segment isEqualToString:@"."]) continue;
        if ([segment isEqualToString:@".."]) return nil;
        [cleanParts addObject:segment];
    }
    return cleanParts.count ? [cleanParts componentsJoinedByString:@"/"] : nil;
}

static NSString *NMLNormalizedResourceKey(NSString *path) {
    NSString *normalized = [[path stringByReplacingOccurrencesOfString:@"\\" withString:@"/"]
        precomposedStringWithCanonicalMapping].lowercaseString;
    while ([normalized hasPrefix:@"/"]) normalized = [normalized substringFromIndex:1];
    return normalized;
}

static NSString *NMLManifestValue(NSData *manifest, NSString *key) {
    if (!manifest.length || !key.length) return nil;
    const uint8_t *bytes = (const uint8_t *)manifest.bytes;
    NSUInteger length = manifest.length;
    NSMutableArray<NSMutableData *> *logicalLines = [NSMutableArray array];
    BOOL hasPrevious = NO;
    BOOL previousWasBlank = NO;
    NSUInteger index = 0;
    while (index < length) {
        NSUInteger lineStart = index;
        while (index < length && bytes[index] != '\r' && bytes[index] != '\n') {
            index++;
        }
        NSUInteger lineLength = index - lineStart;
        if (index < length) {
            if (bytes[index] == '\r' && index + 1 < length && bytes[index + 1] == '\n') index += 2;
            else index += 1;
        }
        if (lineLength > 0 && bytes[lineStart] == ' ') {
            if (!hasPrevious || previousWasBlank) return nil;
            [logicalLines.lastObject appendBytes:(bytes + lineStart + 1) length:(lineLength - 1)];
        } else {
            previousWasBlank = (lineLength == 0);
            hasPrevious = YES;
            [logicalLines addObject:[NSMutableData dataWithBytes:(bytes + lineStart) length:lineLength]];
        }
    }
    NSString *prefix = [key stringByAppendingString:@":"];
    for (NSData *lineData in logicalLines) {
        if (lineData.length == 0) break;
        NSString *line = [[NSString alloc] initWithData:lineData encoding:NSUTF8StringEncoding];
        if (!line) return nil;
        if (NMLASCIIHasPrefixIgnoreCase(line, prefix)) {
            return [[line substringFromIndex:prefix.length]
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        }
    }
    return nil;
}

static NSArray<NSString *> *NMLArchiveEntriesNamed(NMLZipArchive *archive, NSString *wanted) {
    NSMutableArray<NSString *> *matches = [NSMutableArray array];
    for (NSString *name in archive.entryNames) {
        if (NMLASCIIEqualsIgnoreCase(name, wanted)) [matches addObject:name];
    }
    return matches;
}

static NSString *NMLArchiveEntryNamed(NMLZipArchive *archive, NSString *wanted) {
    return NMLArchiveEntriesNamed(archive, wanted).firstObject;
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
@property(nonatomic, strong) NSURL *managedUIRootURL;
@property(atomic, copy, readwrite) NSArray *resourceSelection;
@property(nonatomic, strong) NSObject *installationLock;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *patchesByTable;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSURL *> *fileOverrides;
@property(nonatomic, strong) NSMutableSet<NSURL *> *managedUISources;
@property(nonatomic, strong) NSMutableSet<NSString *> *loggedOverridePaths;
@property(nonatomic, strong) NSMutableSet<NSString *> *loggedPatchedPaths;
@property(nonatomic, strong) NSMutableSet<NSString *> *deferredCleanupPaths;
@property(nonatomic, strong) NSRecursiveLock *lock;
@property(nonatomic, strong) NSLock *patchBuildLock;
@property(nonatomic, strong) dispatch_queue_t reloadQueue;
@property(nonatomic, strong) NSMutableSet<NSString *> *registryPaths;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *observedPathSpellings;
@property(nonatomic) BOOL reloadRequested;
@property(nonatomic) BOOL persistentCacheCleanupScheduled;
@property(nonatomic, copy, nullable) NSString *lastCleanedCacheKey;
@property(nonatomic, copy) NSString *canonicalModsDirectoryPath;
@property(nonatomic, copy) NSString *canonicalLoaderCacheRootPath;
@property(nonatomic, copy) NSString *canonicalManagedUIRootPath;
@property(atomic, copy) NSDictionary<NSString *, NMLRemoteModification *> *cachedRemoteModsByID;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, void (^)(int64_t, int64_t)> *downloadProgress;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, void (^)(NSURL *, NSError *)> *downloadCompletions;
@property(nonatomic, strong) NSURLSession *downloadSession;
- (NMLModification *)previewArchive:(NMLZipArchive *)archive sourceURL:(NSURL *)archiveURL
                               error:(NSError **)error;
- (void)schedulePersistentCacheCleanupKeepingURL:(NSURL *)currentURL;
- (nullable NSString *)replacementPathForOriginalPath:(NSString *)path
                               allowWhileInitializing:(BOOL)allowWhileInitializing;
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
    _installationLock = [NSObject new];
    _patchBuildLock = [NSLock new];
    _reloadQueue = dispatch_queue_create("gg.nulls.modloader.reload", DISPATCH_QUEUE_SERIAL);
    _patchesByTable = [NSMutableDictionary dictionary];
    _registryPaths = [NSMutableSet set];
    _observedPathSpellings = [NSMutableDictionary dictionary];
    _fileOverrides = [NSMutableDictionary dictionary];
    _managedUISources = [NSMutableSet set];
    _loggedOverridePaths = [NSMutableSet set];
    _loggedPatchedPaths = [NSMutableSet set];
    _deferredCleanupPaths = [NSMutableSet set];
    _cachedRemoteModsByID = @{};
    _downloadProgress = [NSMutableDictionary dictionary];
    _downloadCompletions = [NSMutableDictionary dictionary];

    BOOL skipOnce = self.skipModsOnNextLaunch;
    if (skipOnce) self.skipModsOnNextLaunch = NO;
    if (self.launchWithoutMods || skipOnce) {
        NMLModsDisabledForLaunch.store(true, std::memory_order_release);
    }

    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *documents = [fm URLForDirectory:NSDocumentDirectory inDomain:NSUserDomainMask
                          appropriateForURL:nil create:YES error:nil];
    _modsDirectoryURL = [documents URLByAppendingPathComponent:@"mods" isDirectory:YES];
    NSURL *caches = [fm URLForDirectory:NSCachesDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:nil];
    _managedUIRootURL = [[caches URLByAppendingPathComponent:@"events" isDirectory:YES]
        URLByAppendingPathComponent:@"gg.nulls.modloader" isDirectory:YES];
    NSURL *patchedRoot = [[caches URLByAppendingPathComponent:@"NullsModLoader" isDirectory:YES]
        URLByAppendingPathComponent:@"patched" isDirectory:YES];
    _cacheRootURL = [patchedRoot URLByAppendingPathComponent:@"persistent-v1" isDirectory:YES];
    [fm createDirectoryAtURL:_modsDirectoryURL withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtURL:_cacheRootURL withIntermediateDirectories:YES attributes:nil error:nil];
    _canonicalModsDirectoryPath = NMLCanonicalURLPath(_modsDirectoryURL);
    _canonicalLoaderCacheRootPath = NMLCanonicalURLPath(patchedRoot.URLByDeletingLastPathComponent);
    _canonicalManagedUIRootPath = NMLCanonicalURLPath(_managedUIRootURL);

    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSArray *stalePaths = [defaults arrayForKey:NMLDeferredCleanupPathsKey];
    NSString *managedRoot = _canonicalModsDirectoryPath;
    NSString *managedPrefix = managedRoot.length ? [managedRoot stringByAppendingString:@"/"] : @"";
    NSMutableSet<NSString *> *failedPathSet = [NSMutableSet set];
    for (id value in stalePaths ?: @[]) {
        if (![value isKindOfClass:NSString.class]) continue;
        NSString *path = NMLCanonicalPath(value);
        if (!managedPrefix.length || ![path hasPrefix:managedPrefix]) {
            NMLLog(@"WARNING: ignored deferred cleanup path outside the mod directory: %@", value);
            continue;
        }
        NSError *cleanupError = nil;
        BOOL exists = [fm attributesOfItemAtPath:path error:nil] != nil || [fm fileExistsAtPath:path];
        if (exists && ![fm removeItemAtPath:path error:&cleanupError]) {
            [failedPathSet addObject:path];
            NMLLog(@"WARNING: deferred cleanup failed for %@: %@", path,
                cleanupError.localizedDescription ?: @"unknown error");
        } else {
            NMLLog(@"Completed deferred mod cleanup: %@", path.lastPathComponent);
        }
    }

    NSMutableSet<NSString *> *referencedRollbackPaths = [NSMutableSet set];
    NSDictionary<NSString *, id> *allDefaults = [defaults dictionaryRepresentation];
    for (NSString *key in allDefaults) {
        if (![key hasPrefix:@"nml.rollback."]) continue;
        NSString *modID = [[key substringFromIndex:@"nml.rollback.".length] lowercaseString];
        id rawBackup = allDefaults[key];
        NSString *backupName = [rawBackup isKindOfClass:NSString.class] ? rawBackup : nil;
        BOOL validBackupName = [backupName hasPrefix:@".backup-"] &&
            [[NSUUID alloc] initWithUUIDString:[backupName substringFromIndex:8]] != nil;
        NSURL *modURL = modID.length ? [_modsDirectoryURL URLByAppendingPathComponent:modID isDirectory:YES] : nil;
        NSString *modCanonical = NMLCanonicalURLPath(modURL);
        BOOL modExists = modURL && [fm fileExistsAtPath:modURL.path] && ![failedPathSet containsObject:modCanonical];
        if (validBackupName && modExists) {
            NSURL *backupURL = [_modsDirectoryURL URLByAppendingPathComponent:backupName isDirectory:YES];
            NSString *backupCanonical = NMLCanonicalURLPath(backupURL);
            if (backupCanonical.length) [referencedRollbackPaths addObject:backupCanonical];
        } else {
            [defaults removeObjectForKey:key];
        }
    }

    NSArray<NSURL *> *allModEntries = [fm contentsOfDirectoryAtURL:_modsDirectoryURL
        includingPropertiesForKeys:nil options:0 error:nil] ?: @[];
    for (NSURL *entry in allModEntries) {
        NSString *name = entry.lastPathComponent;
        BOOL isOrphanInstall = [name hasPrefix:@".install-"];
        NSString *canonicalEntry = NMLCanonicalURLPath(entry);
        BOOL isOrphanBackup = [name hasPrefix:@".backup-"] && ![referencedRollbackPaths containsObject:canonicalEntry];
        if (!isOrphanInstall && !isOrphanBackup) continue;
        if (!managedPrefix.length || ![canonicalEntry hasPrefix:managedPrefix]) continue;
        if ([failedPathSet containsObject:canonicalEntry]) continue;
        NSError *sweepError = nil;
        if ([fm removeItemAtPath:canonicalEntry error:&sweepError]) {
            NMLLog(@"Swept orphaned staging/backup directory: %@", name);
        } else {
            [failedPathSet addObject:canonicalEntry];
            NMLLog(@"WARNING: could not sweep orphaned directory %@: %@", name,
                sweepError.localizedDescription ?: @"unknown error");
        }
    }

    @synchronized (self.deferredCleanupPaths) {
        [self.deferredCleanupPaths addObjectsFromArray:failedPathSet.allObjects];
    }
    [self persistDeferredCleanupPaths];
    [fm createDirectoryAtURL:_cacheRootURL withIntermediateDirectories:YES attributes:nil error:nil];
    NMLLog(@"Session started. Game %@ (%ld), mods directory: %@", NMLGameVersionString(),
        (long)NMLGameVersionCode(), _modsDirectoryURL.path);

    [self reload];
    self.appliedSelection = self.resourceSelection;
    return self;
}

- (BOOL)launchWithoutMods {
    return [NSUserDefaults.standardUserDefaults boolForKey:NMLLaunchWithoutModsKey];
}

- (void)setLaunchWithoutMods:(BOOL)launchWithoutMods {
    [NSUserDefaults.standardUserDefaults setBool:launchWithoutMods forKey:NMLLaunchWithoutModsKey];
}

- (BOOL)skipModsOnNextLaunch {
    return [NSUserDefaults.standardUserDefaults boolForKey:NMLSkipModsOnNextLaunchKey];
}

- (void)setSkipModsOnNextLaunch:(BOOL)skipModsOnNextLaunch {
    [NSUserDefaults.standardUserDefaults setBool:skipModsOnNextLaunch forKey:NMLSkipModsOnNextLaunchKey];
}

- (void)startWithoutModsWaitingForIndex:(BOOL)wait {
    if (NMLModsDisabledForLaunch.exchange(true, std::memory_order_acq_rel)) return;
    self.skipModsOnNextLaunch = NO;
    if (wait) [self reload];
    else [self requestReload];
    NMLLog(@"Starting without modifications");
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
    self.cachedRemoteModsByID = @{};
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
    NSString *path = NMLCanonicalURLPath(url);
    if (!path.length) return;
    @synchronized (self.deferredCleanupPaths) {
        [self.deferredCleanupPaths addObject:path];
    }
    [self persistDeferredCleanupPaths];
}

- (void)cancelDeferredCleanupOfURL:(NSURL *)url {
    NSString *path = NMLCanonicalURLPath(url);
    if (!path.length) return;
    @synchronized (self.deferredCleanupPaths) {
        [self.deferredCleanupPaths removeObject:path];
    }
    [self persistDeferredCleanupPaths];
}

- (BOOL)isCleanupDeferredForURL:(NSURL *)url {
    NSString *path = NMLCanonicalURLPath(url);
    @synchronized (self.deferredCleanupPaths) {
        return path.length && [self.deferredCleanupPaths containsObject:path];
    }
}

- (BOOL)isModEnabled:(NMLModification *)mod {
    return [NSUserDefaults.standardUserDefaults integerForKey:[self modEnabledKey:mod]] == NMLGameVersionCode();
}

static BOOL NMLParseModVersion(NSString *version, int components[3]) {
    NSArray<NSString *> *parts = [version componentsSeparatedByString:@"."];
    if (parts.count != 3) return NO;
    for (NSUInteger index = 0; index < 3; index++) {
        NSScanner *scanner = [NSScanner scannerWithString:parts[index]];
        scanner.charactersToBeSkipped = nil;
        long long value = 0;
        if (![scanner scanLongLong:&value] || !scanner.isAtEnd || value < 0 || value > INT_MAX) return NO;
        components[index] = (int)value;
    }
    return YES;
}

static BOOL NMLVersionIsNewer(NSString *candidate, NSString *installed) {
    int candidateParts[3], installedParts[3];
    if (!NMLParseModVersion(candidate, candidateParts) || !NMLParseModVersion(installed, installedParts)) {
        return NO;
    }
    for (NSUInteger index = 0; index < 3; index++) {
        if (candidateParts[index] != installedParts[index]) return candidateParts[index] > installedParts[index];
    }
    return NO;
}

- (NSString *)installationActionForModification:(NMLModification *)mod {
    NSString *identifier = mod.identifier.lowercaseString;
    for (NMLModification *installed in self.modifications) {
        if (![installed.identifier.lowercaseString isEqualToString:identifier]) continue;
        if (!mod.directoryURL && NMLVersionIsNewer(mod.version, installed.version)) {
            return @"Update";
        }
        return @"Reinstall";
    }
    return @"Install";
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
    [self storeFeature:feature enabled:enabled inModification:mod];
    [self requestReload];
}

- (void)storeFeature:(NMLFeature *)feature enabled:(BOOL)enabled inModification:(NMLModification *)mod {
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
        for (NMLFeature *candidate in mod.features) {
            if ([candidate.key isEqualToString:feature.key]) continue;
            if ([conflicts containsObject:candidate.key] || [candidate.conflicts containsObject:feature.key]) {
                [defaults setBool:NO forKey:[self featureKey:candidate mod:mod]];
            }
        }
    }
}

- (void)requestReload {
    @synchronized (self) {
        if (self.reloadRequested) return;
        dispatch_async(self.reloadQueue, ^{
            @synchronized (self) { self.reloadRequested = NO; }
            @try {
                [self reload];
            } @catch (NSException *exception) {
                NMLLog(@"ERROR reloading modification index: %@", exception.reason ?: exception.name);
            }
        });
        self.reloadRequested = YES;
    }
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
        [self.patchBuildLock lock];
        @try {
            NSURL *activeURL = nil;
            [self.lock lock];
            activeURL = self.cacheDirectoryURL;
            [self.lock unlock];

            NSFileManager *manager = NSFileManager.defaultManager;
            NSURL *legacyRootURL = rootURL.URLByDeletingLastPathComponent;
            NSString *legacyRootPath = NMLCanonicalURLPath(legacyRootURL);
            NSString *legacyPrefix = legacyRootPath.length ? [legacyRootPath stringByAppendingString:@"/"] : @"";
            NSArray<NSURL *> *legacyEntries = [manager contentsOfDirectoryAtURL:legacyRootURL
                includingPropertiesForKeys:@[NSURLIsDirectoryKey]
                                   options:NSDirectoryEnumerationSkipsHiddenFiles error:nil] ?: @[];
            for (NSURL *url in legacyEntries) {
                NSNumber *isDirectory = nil;
                [url getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:nil];
                NSString *path = NMLCanonicalURLPath(url);
                if (!isDirectory.boolValue || ![[NSUUID alloc] initWithUUIDString:url.lastPathComponent] ||
                    !legacyPrefix.length || ![path hasPrefix:legacyPrefix]) continue;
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
            NSString *rootPath = NMLCanonicalURLPath(rootURL);
            NSString *rootPrefix = rootPath.length ? [rootPath stringByAppendingString:@"/"] : @"";
            NSString *currentPath = NMLCanonicalURLPath(currentURL);
            NSString *liveActivePath = NMLCanonicalURLPath(activeURL);
            NSUInteger retainedOtherConfigurations = 0;
            NSUInteger maximumOthers = NMLMaximumPersistentCacheConfigurations > 0
                ? NMLMaximumPersistentCacheConfigurations - 1 : 0;
            for (NSDictionary *candidate in candidates) {
                NSURL *url = candidate[@"url"];
                NSString *path = NMLCanonicalURLPath(url);
                if ([path isEqualToString:currentPath] ||
                    (liveActivePath.length && [path isEqualToString:liveActivePath])) continue;
                if (retainedOtherConfigurations < maximumOthers) {
                    retainedOtherConfigurations++;
                    continue;
                }
                if (!rootPrefix.length || ![path hasPrefix:rootPrefix]) continue;
                NSError *cleanupError = nil;
                if ([manager removeItemAtURL:url error:&cleanupError]) {
                    NMLLog(@"Removed stale persistent CSV cache %@", url.lastPathComponent);
                } else if (cleanupError) {
                    NMLLog(@"WARNING: could not remove persistent CSV cache %@: %@",
                        url.lastPathComponent, cleanupError.localizedDescription);
                }
            }
        } @finally {
            [self.patchBuildLock unlock];
        }
    });
}

static NSURL *NMLAndroidFileURL(NSString *folder, NSString *first, NSString *relative,
                                NSURL *currentMod, NSURL *mods) {
    if ([folder caseInsensitiveCompare:@"mods"] == NSOrderedSame) {
        NSURL *root = [(mods ?: currentMod.URLByDeletingLastPathComponent) URLByAppendingPathComponent:first];
        if (currentMod && ([currentMod.lastPathComponent caseInsensitiveCompare:first] == NSOrderedSame ||
            (relative.length && [NSFileManager.defaultManager fileExistsAtPath:
                [currentMod URLByAppendingPathComponent:relative].path]))) root = currentMod;
        return relative.length ? [root URLByAppendingPathComponent:relative] : root;
    }
    NSURL *documents = [NSFileManager.defaultManager URLForDirectory:NSDocumentDirectory inDomain:NSUserDomainMask
        appropriateForURL:nil create:NO error:nil];
    NSURL *root = first.length ? [documents URLByAppendingPathComponent:first] : documents;
    return relative.length ? [root URLByAppendingPathComponent:relative] : root;
}

static BOOL NMLFileIsWithinDirectory(NSURL *url, NSURL *directory) {
    return NMLPathIsWithinDirectoryPath(NMLCanonicalURLPath(url), NMLCanonicalURLPath(directory));
}

static NSArray<NSURL *> *NMLGameResourceRoots(void) {
    static NSArray<NSURL *> *roots;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURL *homeURL = [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES];
        NSMutableArray<NSURL *> *built = [NSMutableArray arrayWithArray:@[
            [[homeURL URLByAppendingPathComponent:@"Documents" isDirectory:YES]
                URLByAppendingPathComponent:@"update" isDirectory:YES],
            [[homeURL URLByAppendingPathComponent:@"Documents" isDirectory:YES]
                URLByAppendingPathComponent:@"updated" isDirectory:YES],
            [[[homeURL URLByAppendingPathComponent:@"Library" isDirectory:YES]
                URLByAppendingPathComponent:@"Application Support" isDirectory:YES]
                URLByAppendingPathComponent:@"update" isDirectory:YES],
            [[[homeURL URLByAppendingPathComponent:@"Library" isDirectory:YES]
                URLByAppendingPathComponent:@"Application Support" isDirectory:YES]
                URLByAppendingPathComponent:@"updated" isDirectory:YES],
            [[[homeURL URLByAppendingPathComponent:@"Library" isDirectory:YES]
                URLByAppendingPathComponent:@"Caches" isDirectory:YES]
                URLByAppendingPathComponent:@"update" isDirectory:YES],
            [[[homeURL URLByAppendingPathComponent:@"Library" isDirectory:YES]
                URLByAppendingPathComponent:@"Caches" isDirectory:YES]
                URLByAppendingPathComponent:@"updated" isDirectory:YES]
        ]];
        NSURL *bundleResources = NSBundle.mainBundle.resourceURL;
        if (bundleResources) [built addObject:[bundleResources URLByAppendingPathComponent:@"res" isDirectory:YES]];
        roots = [built copy];
    });
    return roots;
}

static NSArray<NSString *> *NMLGameResourceRootCanonicalPaths(void) {
    static NSArray<NSString *> *canonicalRoots;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableArray<NSString *> *resolved = [NSMutableArray array];
        for (NSURL *root in NMLGameResourceRoots()) {
            NSString *canonical = NMLCanonicalURLPath(root);
            if (canonical.length) [resolved addObject:canonical];
        }
        canonicalRoots = [resolved copy];
    });
    return canonicalRoots;
}

static NSArray<NSString *> *NMLInternalModLoaderCanonicalRootPaths(void) {
    static NSArray<NSString *> *internalPaths;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURL *homeURL = [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES];
        NSURL *tempURL = [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
        NSArray<NSURL *> *internalRoots = @[
            [[homeURL URLByAppendingPathComponent:@"Documents" isDirectory:YES]
                URLByAppendingPathComponent:@"mods" isDirectory:YES],
            [[[homeURL URLByAppendingPathComponent:@"Library" isDirectory:YES]
                URLByAppendingPathComponent:@"Caches" isDirectory:YES]
                URLByAppendingPathComponent:@"NullsModLoader" isDirectory:YES],
            [[[[homeURL URLByAppendingPathComponent:@"Library" isDirectory:YES]
                URLByAppendingPathComponent:@"Caches" isDirectory:YES]
                URLByAppendingPathComponent:@"events" isDirectory:YES]
                URLByAppendingPathComponent:@"gg.nulls.modloader" isDirectory:YES],
            [tempURL URLByAppendingPathComponent:@"NullsModLoaderIncoming" isDirectory:YES],
            [tempURL URLByAppendingPathComponent:@"NullsModLoaderCache" isDirectory:YES]
        ];
        NSMutableArray<NSString *> *resolved = [NSMutableArray array];
        for (NSURL *root in internalRoots) {
            NSString *canonical = NMLCanonicalURLPath(root);
            if (canonical.length) [resolved addObject:canonical];
        }
        internalPaths = [resolved copy];
    });
    return internalPaths;
}

static BOOL NMLIsInternalModLoaderCanonicalPath(NSString *canonicalPath) {
    if (!canonicalPath.length) return NO;
    for (NSString *rootPath in NMLInternalModLoaderCanonicalRootPaths()) {
        if (NMLPathIsWithinDirectoryPath(canonicalPath, rootPath)) return YES;
    }
    return NO;
}

BOOL NMLIsGameResourceFilePath(NSString *path) {
    if (!path.length || ![path hasPrefix:@"/"]) return NO;
    NSString *canonical = NMLCanonicalPath(path);
    if (!canonical.length || NMLIsInternalModLoaderCanonicalPath(canonical)) return NO;
    for (NSString *rootPath in NMLGameResourceRootCanonicalPaths()) {
        if (NMLPathIsWithinDirectoryPath(canonical, rootPath)) return YES;
    }
    return NO;
}

static NSMutableSet<NSString *> *NMLTranslatedWebDirectoryScopes(void) {
    static NSMutableSet<NSString *> *scopes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ scopes = [NSMutableSet set]; });
    return scopes;
}

static NSMutableSet<NSString *> *NMLTranslatedWebExactFileScopes(void) {
    static NSMutableSet<NSString *> *files;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ files = [NSMutableSet set]; });
    return files;
}

static NSURL *NMLRegisterTranslatedWebScope(NSURL *file, NSURL *documents) {
    if (!file || !documents) return nil;
    NSString *canonicalDocs = NMLCanonicalURLPath(documents);
    NSString *canonicalFile = NMLCanonicalURLPath(file);
    if (!canonicalDocs.length || !canonicalFile.length ||
        !NMLPathIsWithinDirectoryPath(canonicalFile, canonicalDocs) ||
        [canonicalFile isEqualToString:canonicalDocs]) {
        return nil;
    }
    BOOL isDir = NO;
    BOOL exists = [NSFileManager.defaultManager fileExistsAtPath:canonicalFile isDirectory:&isDir];
    if (!exists && [file.path hasSuffix:@"/"]) isDir = YES;
    NSURL *scopeURL = isDir ? file : file.URLByDeletingLastPathComponent;
    NSString *scopePath = NMLCanonicalURLPath(scopeURL);
    if (!scopePath.length || !NMLPathIsWithinDirectoryPath(scopePath, canonicalDocs)) {
        scopePath = canonicalDocs;
    }
    if ([scopePath isEqualToString:canonicalDocs] && !isDir) {
        NSMutableSet<NSString *> *exactFiles = NMLTranslatedWebExactFileScopes();
        @synchronized (exactFiles) {
            [exactFiles addObject:canonicalFile];
        }
        return [NSURL fileURLWithPath:canonicalFile isDirectory:NO];
    }
    if ([scopePath isEqualToString:canonicalDocs]) {
        return nil;
    }
    NSMutableSet<NSString *> *scopes = NMLTranslatedWebDirectoryScopes();
    @synchronized (scopes) {
        [scopes addObject:scopePath];
    }
    return [NSURL fileURLWithPath:scopePath isDirectory:YES];
}

static NSURL *NMLMatchingTranslatedWebScope(NSURL *file, NSURL *documents) {
    if (!file || !documents) return nil;
    NSString *canonicalDocs = NMLCanonicalURLPath(documents);
    NSString *canonicalFile = NMLCanonicalURLPath(file);
    if (!canonicalDocs.length || !canonicalFile.length ||
        !NMLPathIsWithinDirectoryPath(canonicalFile, canonicalDocs) ||
        [canonicalFile isEqualToString:canonicalDocs]) {
        return nil;
    }
    NSMutableSet<NSString *> *scopes = NMLTranslatedWebDirectoryScopes();
    NSString *matchedScope = nil;
    @synchronized (scopes) {
        for (NSString *scope in scopes) {
            if (NMLPathIsWithinDirectoryPath(canonicalFile, scope)) {
                if (!matchedScope || scope.length < matchedScope.length) matchedScope = scope;
            }
        }
    }
    if (matchedScope.length) {
        return [NSURL fileURLWithPath:matchedScope isDirectory:YES];
    }
    NSMutableSet<NSString *> *exactFiles = NMLTranslatedWebExactFileScopes();
    BOOL matchedExact = NO;
    @synchronized (exactFiles) {
        matchedExact = [exactFiles containsObject:canonicalFile];
    }
    return matchedExact ? [NSURL fileURLWithPath:canonicalFile isDirectory:NO] : nil;
}

static NSURL *NMLBuildWebOutputURL(NSURL *targetFile, NSURL *accessDirectory,
                                   NSString *encodedQuery, NSString *encodedFragment, NSURL **readAccess) {
    if (!targetFile) return nil;
    NSURLComponents *output = [NSURLComponents componentsWithURL:targetFile resolvingAgainstBaseURL:NO];
    if (!output) return nil;
    output.percentEncodedQuery = encodedQuery;
    output.percentEncodedFragment = encodedFragment;
    NSURL *finalURL = output.URL;
    if (finalURL && readAccess) *readAccess = accessDirectory;
    return finalURL;
}

NSURL *NMLModWebURL(NSString *value, NSURL *modDirectoryURL, NSURL *mods, NSURL **readAccess) {
    if (!value.length) return nil;
    if (![value hasPrefix:@"/"] && ![value.lowercaseString hasPrefix:@"file:"]) return nil;
    static NSCharacterSet *pathAllowed;
    static NSCharacterSet *queryAllowed;
    static NSCharacterSet *fragmentAllowed;
    static NSRegularExpression *invalidEscape;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *pathChars = [NSCharacterSet.URLPathAllowedCharacterSet mutableCopy];
        [pathChars addCharactersInString:@"%:"];
        pathAllowed = [pathChars copy];

        NSMutableCharacterSet *queryChars = [NSCharacterSet.URLQueryAllowedCharacterSet mutableCopy];
        [queryChars addCharactersInString:@"%"];
        queryAllowed = [queryChars copy];

        NSMutableCharacterSet *fragmentChars = [NSCharacterSet.URLFragmentAllowedCharacterSet mutableCopy];
        [fragmentChars addCharactersInString:@"%"];
        [fragmentChars removeCharactersInString:@"#"];
        fragmentAllowed = [fragmentChars copy];

        invalidEscape = [NSRegularExpression regularExpressionWithPattern:@"%(?![0-9a-fA-F]{2})" options:0 error:nil];
    });

    auto encodePart = ^NSString *(NSString *part, NSCharacterSet *allowedSet) {
        if (!part) return nil;
        NSString *safePercent = [invalidEscape stringByReplacingMatchesInString:part options:0
            range:NSMakeRange(0, part.length) withTemplate:@"%25"];
        return [safePercent stringByAddingPercentEncodingWithAllowedCharacters:allowedSet];
    };

    NSString *beforeFragment = value;
    NSString *rawFragment = nil;
    NSRange hashRange = [value rangeOfString:@"#"];
    if (hashRange.location != NSNotFound) {
        beforeFragment = [value substringToIndex:hashRange.location];
        rawFragment = [value substringFromIndex:NSMaxRange(hashRange)];
    }

    NSString *beforeQuery = beforeFragment;
    NSString *rawQuery = nil;
    NSRange queryRange = [beforeFragment rangeOfString:@"?"];
    if (queryRange.location != NSNotFound) {
        beforeQuery = [beforeFragment substringToIndex:queryRange.location];
        rawQuery = [beforeFragment substringFromIndex:NSMaxRange(queryRange)];
    }

    NSString *uriCandidate = [beforeQuery hasPrefix:@"/"]
        ? [@"file://" stringByAppendingString:beforeQuery] : beforeQuery;
    NSString *encodedURI = encodePart(uriCandidate, pathAllowed);
    if (!encodedURI.length) return nil;
    NSURLComponents *input = [NSURLComponents componentsWithString:encodedURI];
    if (!input || ![input.scheme.lowercaseString isEqualToString:@"file"] ||
        input.user || input.password || input.port) return nil;

    BOOL isAndroidAssetHost = input.host.length &&
        [input.host caseInsensitiveCompare:@"android_asset"] == NSOrderedSame;
    if (input.host.length && !isAndroidAssetHost &&
        [input.host caseInsensitiveCompare:@"localhost"] != NSOrderedSame) return nil;

    NSString *path = input.path;
    if (!input.host.length && path.length && ![path hasPrefix:@"/"] &&
        NMLASCIIHasPrefixIgnoreCase(path, @"android_asset/")) {
        path = [@"/" stringByAppendingString:path];
    }
    if (![path hasPrefix:@"/"]) return nil;

    if (!mods) mods = modDirectoryURL.URLByDeletingLastPathComponent ?: NMLModManager.sharedManager.modsDirectoryURL;
    NSURL *documents = mods.URLByDeletingLastPathComponent;

    NSString *encodedQuery = rawQuery ? encodePart(rawQuery, queryAllowed) : nil;
    NSString *encodedFragment = rawFragment ? encodePart(rawFragment, fragmentAllowed) : nil;

    if (isAndroidAssetHost || NMLASCIIHasPrefixIgnoreCase(path, @"/android_asset/")) {
        NSString *rawAssetRel = isAndroidAssetHost
            ? [path substringFromIndex:1]
            : [path substringFromIndex:@"/android_asset/".length];
        NSString *assetRel = NMLSanitizeRelativeResourcePath(rawAssetRel);
        if (!assetRel.length) return nil;
        NMLModManager *manager = NMLModManager.sharedManager;
        NSString *overridePath = [manager replacementPathForOriginalPath:[@"asset:" stringByAppendingString:assetRel]];
        if (overridePath.length) {
            NSURL *overrideFile = [NSURL fileURLWithPath:overridePath];
            NSURL *accessDir = overrideFile.URLByDeletingLastPathComponent;
            if (mods && NMLFileIsWithinDirectory(overrideFile, mods)) accessDir = mods;
            else if (manager.cacheRootURL && NMLFileIsWithinDirectory(overrideFile, manager.cacheRootURL)) accessDir = manager.cacheRootURL;
            return NMLBuildWebOutputURL(overrideFile, accessDir, encodedQuery, encodedFragment, readAccess);
        }
        for (NSURL *gameRoot in NMLGameResourceRoots()) {
            NSURL *directCandidate = [gameRoot URLByAppendingPathComponent:assetRel];
            if (NMLFileIsWithinDirectory(directCandidate, gameRoot) &&
                [NSFileManager.defaultManager fileExistsAtPath:directCandidate.path]) {
                return NMLBuildWebOutputURL(directCandidate, gameRoot, encodedQuery, encodedFragment, readAccess);
            }
            NSURL *resRoot = [gameRoot URLByAppendingPathComponent:@"res" isDirectory:YES];
            NSURL *resCandidate = [resRoot URLByAppendingPathComponent:assetRel];
            if (NMLFileIsWithinDirectory(resCandidate, resRoot) &&
                [NSFileManager.defaultManager fileExistsAtPath:resCandidate.path]) {
                return NMLBuildWebOutputURL(resCandidate, resRoot, encodedQuery, encodedFragment, readAccess);
            }
        }
        NSURL *bundleRes = NSBundle.mainBundle.resourceURL
            ? [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"res" isDirectory:YES] : nil;
        NSURL *fallbackFile = bundleRes ? [bundleRes URLByAppendingPathComponent:assetRel] : nil;
        if (!bundleRes || !fallbackFile || !NMLFileIsWithinDirectory(fallbackFile, bundleRes)) return nil;
        return NMLBuildWebOutputURL(fallbackFile, bundleRes, encodedQuery, encodedFragment, readAccess);
    }

    NSURL *file = [NSURL fileURLWithPath:path];
    NSArray<NSString *> *parts = path.pathComponents;
    BOOL fromAndroidFiles = NO;
    NSUInteger folder = NSNotFound;
    if ([path hasPrefix:@"/data/data/"]) folder = 4;
    else if ([path hasPrefix:@"/data/user/0/"]) folder = 5;
    if (folder != NSNotFound) {
        if (parts.count <= folder) return nil;
        NSString *folderName = [parts[folder] lowercaseString];
        fromAndroidFiles = [folderName isEqualToString:@"files"];
        if (!fromAndroidFiles && ![folderName isEqualToString:@"mods"]) return nil;
        NSString *first = parts.count > folder + 1 ? parts[folder + 1] : @"";
        NSString *relative = @"";
        if (parts.count > folder + 2) {
            NSRange range = NSMakeRange(folder + 2, parts.count - folder - 2);
            relative = [NSString pathWithComponents:[parts subarrayWithRange:range]];
        }
        file = NMLAndroidFileURL(folderName, first, relative, modDirectoryURL, mods);
        NSURL *allowedRoot = fromAndroidFiles ? documents : mods;
        if (!allowedRoot || !NMLFileIsWithinDirectory(file, allowedRoot)) return nil;
        NSURL *accessTarget = fromAndroidFiles ? NMLRegisterTranslatedWebScope(file, documents) : mods;
        if (!accessTarget) return nil;
        return NMLBuildWebOutputURL(file, accessTarget, encodedQuery, encodedFragment, readAccess);
    }

    if (mods && NMLFileIsWithinDirectory(file, mods)) {
        return NMLBuildWebOutputURL(file, mods, encodedQuery, encodedFragment, readAccess);
    }
    NSURL *matchedFilesScope = NMLMatchingTranslatedWebScope(file, documents);
    if (matchedFilesScope) {
        return NMLBuildWebOutputURL(file, matchedFilesScope, encodedQuery, encodedFragment, readAccess);
    }
    return nil;
}

NSString *NMLTransformAndroidPath(NSString *string, NSURL *modDirectoryURL, NSURL *modsDirectoryURL) {
    if (!string.length) return string;
    NSString *lower = string.lowercaseString;
    if (![string containsString:@"/data/data/"] &&
        ![string containsString:@"/data/user/0/"] &&
        ![lower containsString:@"android_asset/"]) {
        return string;
    }

    NSURL *mods = modsDirectoryURL ?: modDirectoryURL.URLByDeletingLastPathComponent ?: NMLModManager.sharedManager.modsDirectoryURL;
    NSURL *documents = mods.URLByDeletingLastPathComponent;

    if ([lower hasPrefix:@"file:"]) {
        NSURL *file = NMLModWebURL(string, modDirectoryURL, mods, nullptr);
        if (file) return file.absoluteString;
    }

    static NSRegularExpression *assetRegex;
    static NSRegularExpression *modRegex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        assetRegex = [NSRegularExpression regularExpressionWithPattern:@"file:(?://(?:localhost)?)?/?android_asset/[^\"'<>\\s]*"
                                                               options:NSRegularExpressionCaseInsensitive
                                                                 error:nil];
        NSString *pattern = @"(file:(?://(?:localhost)?)?/?)?/data/(?:data|user/0)/[^/\"'<>\\s]+/(mods|files)(?:/([^/#?\"'<>\\s]+))?(/[^#?\"'<>\\s]*)?([#?][^\"'<>\\s]*)?";
        modRegex = [NSRegularExpression regularExpressionWithPattern:pattern
                                                             options:NSRegularExpressionCaseInsensitive
                                                               error:nil];
    });

    NSMutableString *result = [string mutableCopy];
    NSArray<NSTextCheckingResult *> *assetMatches = [assetRegex matchesInString:result options:0 range:NSMakeRange(0, result.length)];
    for (NSTextCheckingResult *match in [assetMatches reverseObjectEnumerator]) {
        NSRange fullRange = [match rangeAtIndex:0];
        NSString *matched = [result substringWithRange:fullRange];
        NSString *replacement = NMLModWebURL(matched, modDirectoryURL, mods, nullptr).absoluteString;
        if (replacement) [result replaceCharactersInRange:fullRange withString:replacement];
    }

    NSArray<NSTextCheckingResult *> *matches = [modRegex matchesInString:result options:0 range:NSMakeRange(0, result.length)];
    for (NSTextCheckingResult *match in [matches reverseObjectEnumerator]) {
        NSRange fullRange = [match rangeAtIndex:0];
        BOOL hasFileScheme = [match rangeAtIndex:1].location != NSNotFound;
        NSString *folderType = [result substringWithRange:[match rangeAtIndex:2]];
        NSString *idOrFirstSegment = [match rangeAtIndex:3].location != NSNotFound ? [result substringWithRange:[match rangeAtIndex:3]] : @"";
        NSString *subpath = [match rangeAtIndex:4].location != NSNotFound ? [result substringWithRange:[match rangeAtIndex:4]] : @"";
        NSString *trailing = [match rangeAtIndex:5].location != NSNotFound ? [result substringWithRange:[match rangeAtIndex:5]] : @"";

        NSString *replacement = nil;
        if (hasFileScheme) {
            replacement = NMLModWebURL([result substringWithRange:fullRange], modDirectoryURL, mods, nullptr).absoluteString;
        } else {
            NSString *relative = [subpath hasPrefix:@"/"] ? [subpath substringFromIndex:1] : subpath;
            NSURL *file = NMLAndroidFileURL(folderType, idOrFirstSegment, relative, modDirectoryURL, mods);
            BOOL isFiles = [folderType caseInsensitiveCompare:@"files"] == NSOrderedSame;
            NSURL *allowedRoot = isFiles ? documents : mods;
            if (file && allowedRoot && NMLFileIsWithinDirectory(file, allowedRoot)) {
                if (isFiles) NMLRegisterTranslatedWebScope(file, documents);
                replacement = file.path ? [file.path stringByAppendingString:trailing] : nil;
            }
        }
        if (replacement) {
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
            if (![path isKindOfClass:NSString.class] || ![path length]) {
                NMLLog(@"Ignored a non-string @patches entry in %@", directory.lastPathComponent);
                continue;
            }
            NSURL *patchURL = [directory URLByAppendingPathComponent:path];
            if (!NMLFileIsWithinDirectory(patchURL, directory)) {
                NMLLog(@"WARNING: ignored @patches path outside modification directory: %@", path);
                continue;
            }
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
        NSArray<NSString *> *keys = [patch.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            BOOL aHasExtension = [a.pathExtension.lowercaseString isEqualToString:@"csv"];
            BOOL bHasExtension = [b.pathExtension.lowercaseString isEqualToString:@"csv"];
            if (aHasExtension != bHasExtension) return aHasExtension ? NSOrderedAscending : NSOrderedDescending;
            return [a compare:b options:NSLiteralSearch];
        }];
        for (NSString *key in keys) {
            id value = patch[key];
            if ([key hasPrefix:@"@"] || [key isEqualToString:@"$schema"] ||
                ![value isKindOfClass:NSDictionary.class]) continue;
            BOOL hasExtension = [key.pathExtension.lowercaseString isEqualToString:@"csv"];
            NSString *tableName = hasExtension ? key.stringByDeletingPathExtension : key;
            NSString *normalizedKey = tableName.lowercaseString;
            if (tableName.length && [tableName isEqualToString:tableName.lastPathComponent]) {
                NSString *filename = hasExtension ? key : [tableName stringByAppendingPathExtension:@"csv"];
                for (NSString *directoryName in @[@"csv_logic", @"csv_client", @"localization"]) {
                    NSString *relative = [directoryName stringByAppendingPathComponent:filename];
                    NSString *normalizedRelative = NMLNormalizedResourceKey(relative);
                    [self.registryPaths addObject:relative];
                    [self.registryPaths addObject:normalizedRelative];
                    [self.registryPaths addObject:[@"asset:/" stringByAppendingString:relative]];
                    [self.registryPaths addObject:[@"asset:/" stringByAppendingString:normalizedRelative]];
                }
            }
            NSMutableDictionary *table = [self.patchesByTable[normalizedKey] mutableCopy] ?: [NSMutableDictionary dictionary];
            NSDictionary *sanitizedValue = NMLSanitizePatchObject(value, directory, self.modsDirectoryURL);
            [NMLArtworkPatcher mergeDictionary:table withDictionary:sanitizedValue];
            self.patchesByTable[normalizedKey] = table;
            NMLLog(@"Registered %lu patch target(s) for table %@", (unsigned long)[value count], key);
        }
    }
}

- (void)registerFilesAtRoot:(NSURL *)root {
    NSNumber *isDirectory = nil;
    [root getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:nil];
    if (!isDirectory.boolValue) return;
    NSDirectoryEnumerator<NSURL *> *enumerator = [NSFileManager.defaultManager enumeratorAtURL:root
        includingPropertiesForKeys:@[NSURLIsRegularFileKey] options:NSDirectoryEnumerationSkipsHiddenFiles
        errorHandler:^BOOL(__unused NSURL *url, __unused NSError *error) { return YES; }];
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
        if (![relative containsString:@"/"] &&
            ([name isEqualToString:@"content.json"] || ([name hasPrefix:@"icon"] && [name hasSuffix:@".png"]))) continue;
        if ([relative.pathExtension.lowercaseString isEqualToString:@"ui"]) [self.managedUISources addObject:file];
        NSString *key = NMLNormalizedResourceKey(relative);
        self.fileOverrides[key] = file;
        [self.registryPaths addObject:relative];
        [self.registryPaths addObject:key];
        [self.registryPaths addObject:[@"asset:/" stringByAppendingString:relative]];
        [self.registryPaths addObject:[@"asset:/" stringByAppendingString:key]];
        count++;
    }
    if (count) NMLLog(@"Registered %lu file override(s) from %@", (unsigned long)count, root.path);
}

- (nullable NSURL *)resolvedAssetRootForContent:(NSDictionary *)content
                                       rootName:(NSString *)rootName
                                      directory:(NSURL *)directory {
    NSString *root = [content[@"@root"] isKindOfClass:NSString.class] ? content[@"@root"] : rootName;
    NSURL *assetRoot = root.length ? [directory URLByAppendingPathComponent:root isDirectory:YES] : directory;
    if (!NMLFileIsWithinDirectory(assetRoot, directory)) {
        NMLLog(@"WARNING: ignored @root path outside modification directory: %@", root);
        return nil;
    }
    return assetRoot;
}

- (void)loadContent:(NSDictionary *)content rootName:(NSString *)rootName directory:(NSURL *)directory {
    [self addPatchContent:content fromDirectory:directory];
    NSURL *assetRoot = [self resolvedAssetRootForContent:content rootName:rootName directory:directory];
    if (assetRoot) [self registerFilesAtRoot:assetRoot];
}

- (void)reload {
    BOOL previousInitializing = NMLManagerInitializing;
    NMLManagerInitializing = YES;
    NSURL *activeCacheDirectory = nil;
    BOOL scheduleCacheCleanup = NO;
    @try {
        [self.patchBuildLock lock];
        @try {
            [self.lock lock];
            @try {
                NMLLog(@"Reloading modification index");
                [self.patchesByTable removeAllObjects];
                [self.fileOverrides removeAllObjects];
                [self.registryPaths removeAllObjects];
                [self.managedUISources removeAllObjects];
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
                    @autoreleasepool {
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
                        mod.installedDiskSize = [self regularFilesDiskSizeAtDirectory:directory];
                        mod.enabled = [self isModEnabled:mod];
                        [mods addObject:mod];
                        NMLLog(@"Found mod %@ (%@): enabled=%@ compatible=%@, %lu feature(s)", mod.title, mod.identifier,
                            mod.enabled ? @"yes" : @"no", mod.compatible ? @"yes" : @"no", (unsigned long)mod.features.count);
                    }
                }
                NSArray<NSString *> *savedOrder = [NSUserDefaults.standardUserDefaults arrayForKey:NMLModificationPriorityOrderKey] ?: @[];
                NSMutableDictionary<NSString *, NSNumber *> *savedRanks = [NSMutableDictionary dictionary];
                [savedOrder enumerateObjectsUsingBlock:^(id value, NSUInteger index, __unused BOOL *stop) {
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
                    return [a.identifier.lowercaseString compare:b.identifier.lowercaseString options:NSLiteralSearch];
                }];
                NSMutableArray *selection = [NSMutableArray array];
                for (NMLModification *mod in mods.reverseObjectEnumerator) {
                    if (!mod.enabled || NMLRunningWithoutMods()) continue;
                    NSMutableArray *features = [NSMutableArray array];
                    NSNumber *fileID = [NSFileManager.defaultManager attributesOfItemAtPath:mod.directoryURL.path error:nil][NSFileSystemFileNumber];
                    [selection addObject:@[mod.identifier, mod.version, fileID ?: NSNull.null, features]];

                    NSMutableArray<NSURL *> *orderedAssetRoots = [NSMutableArray array];
                    NSMutableSet<NSString *> *seenAssetRoots = [NSMutableSet set];
                    auto recordAssetRoot = ^(NSURL *candidateRoot) {
                        if (!candidateRoot) return;
                        NSString *canonicalRoot = NMLCanonicalURLPath(candidateRoot);
                        if (!canonicalRoot.length || [seenAssetRoots containsObject:canonicalRoot]) return;
                        [seenAssetRoots addObject:canonicalRoot];
                        [orderedAssetRoots addObject:candidateRoot];
                    };

                    [self addPatchContent:mod.content fromDirectory:mod.directoryURL];
                    recordAssetRoot([self resolvedAssetRootForContent:mod.content rootName:mod.root directory:mod.directoryURL]);

                    for (NMLFeature *feature in mod.features) {
                        if ([self isFeatureEnabled:feature inModification:mod]) {
                            [features addObject:feature.key];
                            [self addPatchContent:feature.content fromDirectory:mod.directoryURL];
                            recordAssetRoot([self resolvedAssetRootForContent:feature.content rootName:feature.root directory:mod.directoryURL]);
                        }
                    }
                    for (NSURL *assetRoot in orderedAssetRoots) {
                        [self registerFilesAtRoot:assetRoot];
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
                if (!self.persistentCacheCleanupScheduled || ![self.lastCleanedCacheKey isEqualToString:configurationKey]) {
                    self.persistentCacheCleanupScheduled = YES;
                    self.lastCleanedCacheKey = configurationKey;
                    scheduleCacheCleanup = YES;
                }
                [selection addObject:configurationKey];
                self.resourceSelection = selection;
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
    } @finally {
        NMLManagerInitializing = previousInitializing;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:NMLModManagerDidReloadNotification object:self];
    });
}

- (NSSet<NSString *> *)activeResourcePathsForCacheInvalidationWithSelection:(NSArray **)selection {
    [self.lock lock];
    @try {
        if (selection) *selection = self.resourceSelection;
        NSMutableSet<NSString *> *paths = [self.registryPaths mutableCopy];
        for (NSString *entry in self.registryPaths) {
            NSString *stripped = [entry hasPrefix:@"asset:/"] ? [entry substringFromIndex:7] : entry;
            NSString *normalized = NMLNormalizedResourceKey(stripped);
            if (!normalized.length) continue;
            [paths addObject:normalized];
            [paths addObject:[@"asset:/" stringByAppendingString:normalized]];
            NSSet<NSString *> *spellings = self.observedPathSpellings[normalized];
            for (NSString *spelling in spellings) {
                [paths addObject:spelling];
                if (![spelling hasPrefix:@"asset:/"]) {
                    [paths addObject:[@"asset:/" stringByAppendingString:spelling]];
                }
            }
        }
        return [paths copy];
    } @finally {
        [self.lock unlock];
    }
}

- (BOOL)isInternalModLoaderCanonicalPath:(NSString *)canonicalPath {
    if (!canonicalPath.length) return NO;
    if (self.canonicalModsDirectoryPath.length &&
        NMLPathIsWithinDirectoryPath(canonicalPath, self.canonicalModsDirectoryPath)) return YES;
    if (self.canonicalLoaderCacheRootPath.length &&
        NMLPathIsWithinDirectoryPath(canonicalPath, self.canonicalLoaderCacheRootPath)) return YES;
    if (self.canonicalManagedUIRootPath.length &&
        NMLPathIsWithinDirectoryPath(canonicalPath, self.canonicalManagedUIRootPath)) return YES;
    return NMLIsInternalModLoaderCanonicalPath(canonicalPath);
}

- (nullable NSString *)relativeResourcePath:(NSString *)path
                      canonicalAbsolutePath:(nullable NSString *)precomputedCanonical {
    if (!path.length) return nil;
    NSString *normalized = [path stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    if (NMLASCIIHasPrefixIgnoreCase(normalized, @"asset:")) {
        normalized = [normalized substringFromIndex:6];
        while ([normalized hasPrefix:@"/"]) normalized = [normalized substringFromIndex:1];
        return NMLSanitizeRelativeResourcePath(normalized);
    }
    if ([normalized hasPrefix:@"/"]) {
        NSString *canonical = precomputedCanonical ?: NMLCanonicalPath(normalized);
        if (!canonical.length || [self isInternalModLoaderCanonicalPath:canonical]) return nil;
        for (NSString *rootPath in NMLGameResourceRootCanonicalPaths()) {
            NSString *rootPrefix = [rootPath stringByAppendingString:@"/"];
            if ([canonical hasPrefix:rootPrefix]) {
                NSString *subpath = [canonical substringFromIndex:rootPrefix.length];
                if (![rootPath.lastPathComponent isEqualToString:@"res"] &&
                    NMLASCIIHasPrefixIgnoreCase(subpath, @"res/")) {
                    subpath = [subpath substringFromIndex:4];
                }
                return NMLSanitizeRelativeResourcePath(subpath);
            }
        }
        return nil;
    }
    while ([normalized hasPrefix:@"./"]) {
        normalized = [normalized substringFromIndex:2];
    }
    for (NSString *prefix in @[@"update/", @"updated/", @"res/"]) {
        if (NMLASCIIHasPrefixIgnoreCase(normalized, prefix)) {
            normalized = [normalized substringFromIndex:prefix.length];
            break;
        }
    }
    return NMLSanitizeRelativeResourcePath(normalized);
}

- (NSString *)relativeResourcePath:(NSString *)path {
    return [self relativeResourcePath:path canonicalAbsolutePath:nil];
}

- (NSString *)originalPathForRelativeResourcePath:(NSString *)relative {
    if (!relative.length) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSURL *root in NMLGameResourceRoots()) {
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
            @autoreleasepool {
                if (![table isEqualToString:table.lastPathComponent]) {
                    NMLLog(@"WARNING: ignored unsafe CSV table name '%@'", table);
                    continue;
                }
                BOOL foundSource = NO;
                BOOL tablePrepared = NO;
                for (NSString *directory in @[@"csv_logic", @"csv_client", @"localization"]) {
                    NSString *relative = [NSString stringWithFormat:@"%@/%@.csv", directory, table];
                    NSString *sourcePath = [self originalPathForRelativeResourcePath:relative];
                    if (!sourcePath.length) continue;
                    foundSource = YES;
                    if ([self replacementPathForOriginalPath:sourcePath allowWhileInitializing:YES].length) {
                        tablePrepared = YES;
                    }
                }
                if (tablePrepared) {
                    prepared++;
                } else if (foundSource) {
                    NMLLog(@"WARNING: failed to prepare patched CSV for table %@", table);
                } else {
                    NMLLog(@"WARNING: no usable source CSV found for patch table %@", table);
                }
            }
        }
        NMLLog(@"Prepared %lu/%lu patched CSV table(s)",
            (unsigned long)prepared, (unsigned long)tables.count);
    } @finally {
        NMLManagerInitializing = previousInitializing;
    }
}

- (BOOL)prepareManagedUIResources:(NSError **)error {
    return [self prepareManagedUIResourcesWithMods:YES error:error];
}

- (BOOL)prepareManagedUIResourcesWithMods:(BOOL)withMods error:(NSError **)error {
    BOOL previousInitializing = NMLManagerInitializing;
    NMLManagerInitializing = YES;
    [self.patchBuildLock lock];
    @try {
        [self.lock lock];
        NSArray<NSURL *> *sources = (withMods && !NMLRunningWithoutMods()) ? self.managedUISources.allObjects : @[];
        [self.lock unlock];

        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *destination = self.managedUIRootURL;
        BOOL exists = [fm fileExistsAtPath:destination.path];
        if (!sources.count) return !exists || [fm removeItemAtURL:destination error:error];

        NSMutableDictionary<NSString *, NSURL *> *filesByName = [NSMutableDictionary dictionary];
        for (NSURL *source in sources) {
            NSString *hash = NMLFileSHA256Hex(source.path, error);
            if (!hash) return NO;
            filesByName[[hash stringByAppendingPathExtension:@"ui"]] = source;
        }
        NSArray<NSString *> *previousNames = exists
            ? [fm contentsOfDirectoryAtPath:destination.path error:nil] : nil;
        if (previousNames && [[NSSet setWithArray:filesByName.allKeys] isEqualToSet:[NSSet setWithArray:previousNames]]) {
            return YES;
        }

        NSURL *staging = [self.cacheRootURL URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        if (![fm createDirectoryAtURL:staging withIntermediateDirectories:YES attributes:nil error:error]) return NO;
        @try {
            for (NSString *name in filesByName) {
                @autoreleasepool {
                    NSURL *file = [staging URLByAppendingPathComponent:name];
                    if (![fm copyItemAtURL:filesByName[name] toURL:file error:error]) return NO;
                    NSString *copiedHash = NMLFileSHA256Hex(file.path, error);
                    if (!copiedHash) return NO;
                    if (![copiedHash isEqualToString:name.stringByDeletingPathExtension]) {
                        if (error) *error = NMLManagerError(12, NMLText(@"A modification UI file changed while applying mods. Try again."));
                        return NO;
                    }
                }
            }
            if (![fm createDirectoryAtURL:destination.URLByDeletingLastPathComponent
                withIntermediateDirectories:YES attributes:nil error:error]) return NO;
            BOOL published = [fm fileExistsAtPath:destination.path]
                ? [fm replaceItemAtURL:destination withItemAtURL:staging backupItemName:nil
                              options:NSFileManagerItemReplacementUsingNewMetadataOnly resultingItemURL:nil error:error]
                : [fm moveItemAtURL:staging toURL:destination error:error];
            if (published) NMLLog(@"Published %lu unique modification UI file(s)", (unsigned long)filesByName.count);
            return published;
        } @finally {
            [fm removeItemAtURL:staging error:nil];
        }
    } @finally {
        [self.patchBuildLock unlock];
        NMLManagerInitializing = previousInitializing;
    }
}

- (NSString *)replacementPathForOriginalPath:(NSString *)path {
    return [self replacementPathForOriginalPath:path allowWhileInitializing:NO];
}

- (nullable NSString *)replacementPathForOriginalPath:(NSString *)path
                               allowWhileInitializing:(BOOL)allowWhileInitializing {
    if (!path.length || NMLRunningWithoutMods() || (!allowWhileInitializing && NMLManagerInitializing)) return nil;
    NSString *canonical = [path hasPrefix:@"/"] ? NMLCanonicalPath(path) : nil;
    if ([path hasPrefix:@"/"] && (!canonical.length || [self isInternalModLoaderCanonicalPath:canonical])) return nil;
    [self.lock lock];
    NSString *relative = [self relativeResourcePath:path canonicalAbsolutePath:canonical];
    if (!relative.length) { [self.lock unlock]; return nil; }

    NSString *resourceKey = NMLNormalizedResourceKey(relative);
    if (![relative isEqualToString:resourceKey]) {
        NSMutableSet *spellings = self.observedPathSpellings[resourceKey];
        if (!spellings && self.observedPathSpellings.count < 16384) {
            spellings = [NSMutableSet set];
            self.observedPathSpellings[resourceKey] = spellings;
        }
        if (spellings && spellings.count < 64) [spellings addObject:relative];
    }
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
    BOOL previousInitializing = NMLManagerInitializing;
    NMLManagerInitializing = YES;
    [self.patchBuildLock lock];
    @try {
        NSError *error = nil;
        NSString *sourcePath = ([path hasPrefix:@"/"] && [NSFileManager.defaultManager fileExistsAtPath:path])
            ? path : [self originalPathForRelativeResourcePath:relative];
        if (!sourcePath.length) {
            error = NMLManagerError(9, NMLFormat(@"Original resource was not found for %@.", relative));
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
            error = NMLManagerError(11, NMLFormat(@"Could not identify cache source for %@.", relative));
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
        NMLManagerInitializing = previousInitializing;
    }
}

- (NSString *)rollbackKey:(NMLModification *)mod {
    return [@"nml.rollback." stringByAppendingString:mod.identifier.lowercaseString];
}

- (NSURL *)rollbackURL:(NMLModification *)mod {
    NSString *name = [NSUserDefaults.standardUserDefaults stringForKey:[self rollbackKey:mod]];
    if (![name hasPrefix:@".backup-"] || ![[NSUUID alloc] initWithUUIDString:[name substringFromIndex:8]]) return nil;
    return [self.modsDirectoryURL URLByAppendingPathComponent:name isDirectory:YES];
}

- (NSString *)previousVersion:(NMLModification *)mod {
    NSURL *backup = [self rollbackURL:mod];
    if (!backup) return nil;
    NSDictionary *content = NMLReadJSON([backup URLByAppendingPathComponent:@"content.json"], nil);
    if (!content) return nil;
    return [NMLModification modificationWithContent:content identifier:mod.identifier directoryURL:backup error:nil].version;
}

- (void)forgetRollback:(NMLModification *)mod {
    NSURL *old = [self rollbackURL:mod];
    if (old) [self deferCleanupOfURL:old];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:[self rollbackKey:mod]];
}

- (BOOL)rollback:(NMLModification *)mod error:(NSError **)error {
    @synchronized (self.installationLock) {
        NSURL *backup = [self rollbackURL:mod];
        if (!backup || [self isCleanupDeferredForURL:mod.directoryURL]) {
            if (error) *error = NMLManagerError(14, NMLText(@"Previous version unavailable."));
            return NO;
        }
        NSDictionary *content = NMLReadJSON([backup URLByAppendingPathComponent:@"content.json"], error);
        NMLModification *old = content ? [NMLModification modificationWithContent:content identifier:mod.identifier
            directoryURL:backup error:error] : nil;
        if (!old) return NO;
        NSString *retired = [@".backup-" stringByAppendingString:NSUUID.UUID.UUIDString];
        if (![NSFileManager.defaultManager replaceItemAtURL:mod.directoryURL withItemAtURL:backup
            backupItemName:retired options:(NSFileManagerItemReplacementUsingNewMetadataOnly |
            NSFileManagerItemReplacementWithoutDeletingBackupItem) resultingItemURL:nil error:error]) return NO;
        [NSUserDefaults.standardUserDefaults removeObjectForKey:[self rollbackKey:mod]];
        [self deferCleanupOfURL:[self.modsDirectoryURL URLByAppendingPathComponent:retired]];
        if (!old.compatible) [NSUserDefaults.standardUserDefaults removeObjectForKey:[self modEnabledKey:mod]];
        [self reload];
        return YES;
    }
}

- (BOOL)removeModification:(NMLModification *)mod error:(NSError **)error {
    @synchronized (self.installationLock) {
        return [self uninstall:mod error:error];
    }
}

- (BOOL)uninstall:(NMLModification *)mod error:(NSError **)error {
    if (!mod.directoryURL) return NO;
    NSString *root = NMLCanonicalURLPath(self.modsDirectoryURL);
    NSString *target = NMLCanonicalURLPath(mod.directoryURL);
    if (!root.length || ![target hasPrefix:[root stringByAppendingString:@"/"]]) {
        if (error) *error = NMLManagerError(2, NMLText(@"Refusing to remove a path outside the mod directory."));
        return NO;
    }
    if (![NSFileManager.defaultManager fileExistsAtPath:target]) {
        if (error) *error = NMLManagerError(10, NMLText(@"The modification directory no longer exists."));
        return NO;
    }
    [self forgetRollback:mod];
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

    NSArray<NSString *> *manifestEntries = NMLArchiveEntriesNamed(archive, @"META-INF/MANIFEST.MF");
    if (manifestEntries.count > 1) {
        if (error) *error = NMLManagerError(4, NMLText(@"Archive contains duplicate JAR manifests."));
        return nil;
    }
    NSString *manifestName = manifestEntries.firstObject;
    NSData *manifest = manifestName ? [archive dataForEntry:manifestName maximumSize:1024 * 1024 error:error] : nil;
    if (manifestName && !manifest) return nil;
    NSString *identifier = manifest ? NMLManifestValue(manifest, @"Modification-Id") : nil;
    if ((!identifier.length || ![[NSUUID alloc] initWithUUIDString:identifier]) && !unsignedZIP) {
        if (error) *error = NMLManagerError(manifestName ? 4 : 3,
            manifestName ? NMLText(@"JAR manifest has no valid Modification-Id.")
                         : NMLText(@"Archive has no JAR manifest."));
        return nil;
    }

    NSString *contentName = [archive.entryNames containsObject:@"content.json"] ? @"content.json" : nil;
    if (!contentName) {
        if (error) *error = NMLManagerError(8, NMLText(@"Archive has no content.json at its root."));
        return nil;
    }
    NSData *contentData = [archive dataForEntry:contentName maximumSize:5 * 1024 * 1024 error:error];
    if (!contentData) return nil;
    id parsedContent = [NSJSONSerialization JSONObjectWithData:contentData options:0 error:error];
    if (![parsedContent isKindOfClass:NSDictionary.class]) {
        if (error && !*error) *error = NMLManagerError(1, NMLText(@"Expected a JSON object."));
        return nil;
    }
    NSDictionary *content = parsedContent;
    if (!identifier.length || ![[NSUUID alloc] initWithUUIDString:identifier]) {
        identifier = NMLUnsignedIdentifier(content, archiveURL);
    }

    BOOL archiveContainsSC = NO;
    for (NSString *entryName in archive.entryNames) {
        NSString *cleanEntry = [entryName stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
        while ([cleanEntry hasPrefix:@"/"]) cleanEntry = [cleanEntry substringFromIndex:1];
        if ([cleanEntry hasPrefix:@"sc/"]) {
            archiveContainsSC = YES;
            break;
        }
    }

    NMLModification *preview = [NMLModification modificationWithContent:content
                                                             identifier:identifier
                                                           directoryURL:nil
                                             containsVersionSensitiveSC:archiveContainsSC
                                                                  error:error];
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
                  expectedModificationID:(NSString *)expectedModificationID
                                  progress:(void (^)(unsigned long long, unsigned long long))progress
                                     error:(NSError **)error {
    return [self installArchiveAtURL:archiveURL expectedModificationID:expectedModificationID
        operation:nil willCommit:nil progress:progress error:error];
}

- (NMLModification *)installArchiveAtURL:(NSURL *)archiveURL
                  expectedModificationID:(NSString *)expectedModificationID
                                operation:(NSProgress *)operation
                               willCommit:(dispatch_block_t)willCommit
                                  progress:(void (^)(unsigned long long, unsigned long long))progress
                                     error:(NSError **)error {
    @synchronized (self.installationLock) {
        return [self installArchive:archiveURL expectedID:expectedModificationID
            operation:operation willCommit:willCommit progress:progress error:error];
    }
}

- (NMLModification *)installArchive:(NSURL *)archiveURL expectedID:(NSString *)expectedModificationID
                          operation:(NSProgress *)operation willCommit:(dispatch_block_t)willCommit
                           progress:(void (^)(unsigned long long, unsigned long long))progress error:(NSError **)error {
    BOOL previousInitializing = NMLManagerInitializing;
    NMLManagerInitializing = YES;
    @try {
        if (NMLInstallationCancelled(operation, error)) return nil;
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
        if (expectedModificationID && ![identifier isEqualToString:expectedModificationID.lowercaseString]) {
            if (error) *error = NMLManagerError(13, NMLText(@"The downloaded archive belongs to a different modification."));
            return nil;
        }
        NMLModification *replacedMod = nil;
        for (NMLModification *installed in self.modifications) {
            if ([installed.identifier isEqualToString:identifier]) {
                replacedMod = installed;
                break;
            }
        }
        BOOL keepDisabled = expectedModificationID && replacedMod &&
            NMLVersionIsNewer(preview.version, replacedMod.version) && ![self isModEnabled:replacedMod];
        NSDictionary *content = preview.content;
        BOOL unsignedZIP = !expectedModificationID && self.allowsUnsignedZIPArchives &&
            [archiveURL.pathExtension caseInsensitiveCompare:@"zip"] == NSOrderedSame;

        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *lowerID = identifier.lowercaseString;
        NSURL *staging = [self.modsDirectoryURL URLByAppendingPathComponent:
            [@".install-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
        if (![archive extractToDirectory:staging skippingRoots:[NSSet setWithObject:@"META-INF"] operation:operation
                                progress:progress error:error]) {
            NMLLog(@"ERROR extracting %@: %@", archiveURL.lastPathComponent,
                error && *error ? (*error).localizedDescription : @"unknown error");
            [fm removeItemAtURL:staging error:nil];
            return nil;
        }
        if (!unsignedZIP && ![NMLJarSignatureVerifier verifyArchive:archive extractedDirectory:staging operation:operation error:error]) {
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
        @synchronized (operation) {
            if (NMLInstallationCancelled(operation, error)) {
                [fm removeItemAtURL:staging error:nil];
                return nil;
            }
            operation.cancellable = NO;
        }
        if (willCommit) willCommit();
        BOOL committed = hadOld
            ? [fm replaceItemAtURL:target withItemAtURL:staging backupItemName:backup.lastPathComponent
                options:(NSFileManagerItemReplacementUsingNewMetadataOnly | NSFileManagerItemReplacementWithoutDeletingBackupItem)
                resultingItemURL:nil error:error]
            : [fm moveItemAtURL:staging toURL:target error:error];
        if (!committed) {
            [fm removeItemAtURL:staging error:nil];
            return nil;
        }
        if (hadOld && replacedMod && NMLVersionIsNewer(preview.version, replacedMod.version)) {
            [self forgetRollback:replacedMod];
            [NSUserDefaults.standardUserDefaults setObject:backup.lastPathComponent forKey:[self rollbackKey:replacedMod]];
        } else if (hadOld) {
            [self deferCleanupOfURL:backup];
            if (replacedMod && ![preview.version isEqual:replacedMod.version]) [self forgetRollback:replacedMod];
        }
        [self cancelDeferredCleanupOfURL:target];
        NMLModification *installedPreview = [NMLModification modificationWithContent:content identifier:identifier
                                                                          directoryURL:target error:error];
        if (!installedPreview) return nil;
        if (installedPreview.compatible && !keepDisabled) {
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
        installedPreview.installedDiskSize = [self regularFilesDiskSizeAtDirectory:target];
        return installedPreview;
    } @finally {
        NMLManagerInitializing = previousInitializing;
    }
}

- (unsigned long long)regularFilesDiskSizeAtDirectory:(NSURL *)directoryURL {
    if (!directoryURL) return 0;
    NSDirectoryEnumerator<NSURL *> *enumerator = [NSFileManager.defaultManager
        enumeratorAtURL:directoryURL
        includingPropertiesForKeys:@[NSURLIsRegularFileKey, NSURLFileSizeKey]
        options:NSDirectoryEnumerationSkipsHiddenFiles
        errorHandler:^BOOL(__unused NSURL *url, __unused NSError *error) { return YES; }];
    unsigned long long totalSize = 0;
    for (NSURL *fileURL in enumerator) {
        NSNumber *isRegular = nil;
        [fileURL getResourceValue:&isRegular forKey:NSURLIsRegularFileKey error:nil];
        if (!isRegular.boolValue) continue;
        NSNumber *fileSize = nil;
        [fileURL getResourceValue:&fileSize forKey:NSURLFileSizeKey error:nil];
        totalSize += fileSize.unsignedLongLongValue;
    }
    return totalSize;
}

- (NMLRemoteModification *)cachedRemoteModificationForIdentifier:(NSString *)identifier {
    if (!identifier.length) return nil;
    NSDictionary<NSString *, NMLRemoteModification *> *snapshot = self.cachedRemoteModsByID;
    return snapshot[identifier.lowercaseString];
}

- (NSString *)availableUpdateVersionForModification:(NMLModification *)modification {
    NSString *identifier = modification.identifier.lowercaseString;
    if (!identifier.length) return nil;
    if (modification.directoryURL && ![modification isKindOfClass:NMLRemoteModification.class]) {
        NMLRemoteModification *remoteMod = [self cachedRemoteModificationForIdentifier:identifier];
        return (remoteMod && NMLVersionIsNewer(remoteMod.version, modification.version)) ? remoteMod.version : nil;
    }
    NMLModification *installedMod = nil;
    for (NMLModification *candidate in self.modifications) {
        if ([candidate.identifier.lowercaseString isEqualToString:identifier]) {
            installedMod = candidate;
            break;
        }
    }
    if (!installedMod) return nil;
    return NMLVersionIsNewer(modification.version, installedMod.version) ? modification.version : nil;
}

- (void)fetchRemoteLibraryWithCompletion:(void (^)(NSArray<NMLRemoteModification *> *, NSDictionary<NSString *, NSString *> *, NSError *))completion {
    NSURL *indexURL = [NSURL URLWithString:self.libraryIndexURLString];
    if (![indexURL.scheme.lowercaseString isEqualToString:@"https"] || !indexURL.host.length) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, nil, NMLManagerError(5, NMLText(@"The Library index URL must be a valid HTTPS address.")));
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
                error = NMLManagerError(5, NMLFormat(@"Remote library returned HTTP %ld.", (long)status));
            }
        }
        if (!error && !data.length) error = NMLManagerError(5, NMLText(@"Remote library returned an empty response."));
        if (!error) {
            id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
            NSArray *library = [object isKindOfClass:NSDictionary.class] && [object[@"library"] isKindOfClass:NSArray.class]
                ? object[@"library"] : nil;
            if (!library && !error) error = NMLManagerError(5, NMLText(@"Remote library response is invalid."));
            NSDictionary *categoryJSON = [object isKindOfClass:NSDictionary.class] && [object[@"categories"] isKindOfClass:NSDictionary.class]
                ? object[@"categories"] : @{};
            [categoryJSON enumerateKeysAndObjectsUsingBlock:^(id key, id value, __unused BOOL *stop) {
                if ([key isKindOfClass:NSString.class]) categories[key] = NMLLocalizedString(value, key);
            }];
            NSMutableDictionary<NSString *, NMLRemoteModification *> *remoteByID = [NSMutableDictionary dictionary];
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
                remote.targetGameVersion = base.targetGameVersion;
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
                if (remote.identifier.length) {
                    remoteByID[remote.identifier.lowercaseString] = remote;
                }
            }
            if (!error) {
                self.cachedRemoteModsByID = remoteByID;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(error ? nil : mods, error ? nil : categories, error); });
    }] resume];
}

- (void)downloadRemoteModification:(NMLRemoteModification *)mod
                           progress:(void (^)(double))progress
                         completion:(void (^)(NSURL *, NSError *))completion {
    unsigned long long fallbackSize = mod.archiveSize;
    [self downloadRemoteModification:mod byteProgress:^(int64_t received, int64_t expected) {
        if (!progress) return;
        int64_t total = expected > 0
            ? expected
            : (fallbackSize > 0 && fallbackSize <= (unsigned long long)INT64_MAX ? (int64_t)fallbackSize : 0);
        if (total > 0) {
            double fraction = (double)received / (double)total;
            if (fraction < 0.0) fraction = 0.0;
            if (fraction > 1.0) fraction = 1.0;
            progress(fraction);
        } else {
            progress(-1.0);
        }
    } completion:completion];
}

- (NSURLSessionDownloadTask *)downloadRemoteModification:(NMLRemoteModification *)mod
                           byteProgress:(void (^)(int64_t, int64_t))progress
                         completion:(void (^)(NSURL *, NSError *))completion {
    if (!mod.downloadURL) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, NMLManagerError(6, NMLText(@"Modification has no valid download URL."))); });
        return nil;
    }
    NSURLSessionDownloadTask *task = [self.downloadSession downloadTaskWithURL:mod.downloadURL];
    @synchronized (self) {
        if (progress) self.downloadProgress[@(task.taskIdentifier)] = [progress copy];
        self.downloadCompletions[@(task.taskIdentifier)] = [completion copy];
    }
    [task resume];
    return task;
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask
 didWriteData:(int64_t)bytesWritten totalBytesWritten:(int64_t)totalBytesWritten
 totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    (void)session;
    (void)bytesWritten;
    void (^callback)(int64_t, int64_t) = nil;
    @synchronized (self) { callback = self.downloadProgress[@(downloadTask.taskIdentifier)]; }
    if (callback) {
        dispatch_async(dispatch_get_main_queue(), ^{ callback(totalBytesWritten, totalBytesExpectedToWrite); });
    }
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask
 didFinishDownloadingToURL:(NSURL *)location {
    (void)session;
    NSError *copyError = nil;
    if ([downloadTask.response isKindOfClass:NSHTTPURLResponse.class]) {
        NSInteger status = ((NSHTTPURLResponse *)downloadTask.response).statusCode;
        if (status < 200 || status >= 300) {
            copyError = NMLManagerError(7, NMLFormat(@"Modification download returned HTTP %ld.", (long)status));
        }
    }
    NSURL *destination = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%@.NullsBrawlAssets", NSUUID.UUID.UUIDString]]];
    if (!copyError) [NSFileManager.defaultManager moveItemAtURL:location toURL:destination error:&copyError];
    void (^completion)(NSURL *, NSError *) = nil;
    @synchronized (self) { completion = self.downloadCompletions[@(downloadTask.taskIdentifier)]; }
    if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(copyError ? nil : destination, copyError); });
    @synchronized (self) {
        [self.downloadProgress removeObjectForKey:@(downloadTask.taskIdentifier)];
        [self.downloadCompletions removeObjectForKey:@(downloadTask.taskIdentifier)];
    }
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    (void)session;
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
