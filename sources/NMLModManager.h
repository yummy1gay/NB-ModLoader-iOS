#import <Foundation/Foundation.h>
#import "NMLModels.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const NMLModManagerDidReloadNotification;
FOUNDATION_EXPORT NSNotificationName const NMLLibraryIndexDidChangeNotification;
FOUNDATION_EXPORT NSNotificationName const NMLSortLibraryByPopularityDidChangeNotification;
FOUNDATION_EXPORT NSString *const NMLDefaultLibraryIndexURLString;
FOUNDATION_EXPORT BOOL NMLModManagerIsInitializing(void);
FOUNDATION_EXPORT BOOL NMLRunningWithoutMods(void);
FOUNDATION_EXPORT NSUInteger NMLModManagerResourceGeneration(void);
FOUNDATION_EXPORT BOOL NMLIsGameResourceFilePath(NSString *path);
FOUNDATION_EXPORT NSURL * _Nullable NMLModWebURL(NSString *value, NSURL * _Nullable modDirectoryURL,
    NSURL * _Nullable modsDirectoryURL, NSURL * _Nullable * _Nullable readAccess);
FOUNDATION_EXPORT NSString *NMLTransformAndroidPath(NSString *string, NSURL * _Nullable modDirectoryURL, NSURL * _Nullable modsDirectoryURL);

@interface NMLModManager : NSObject
@property(atomic, copy, readonly) NSArray<NMLModification *> *modifications;
@property(nonatomic, readonly) NSURL *modsDirectoryURL;
@property(nonatomic) BOOL allowsUnsignedZIPArchives;
@property(nonatomic) BOOL sortLibraryByPopularity;
@property(nonatomic) BOOL launchWithoutMods;
@property(nonatomic) BOOL skipModsOnNextLaunch;
@property(nonatomic, copy) NSString *libraryIndexURLString;

+ (instancetype)sharedManager;
- (void)reload;
- (void)requestReload;
@property(atomic, copy, readonly) NSArray *resourceSelection;
@property(atomic, copy, nullable) NSArray *appliedSelection;
- (nullable NSString *)previousVersion:(NMLModification *)mod;
- (BOOL)rollback:(NMLModification *)mod error:(NSError **)error;
- (void)waitForPendingReloads;
- (void)preparePatchedResources;
- (BOOL)prepareManagedUIResources:(NSError **)error;
- (BOOL)prepareManagedUIResourcesWithMods:(BOOL)withMods error:(NSError **)error;
- (void)startWithoutModsWaitingForIndex:(BOOL)wait;
- (NSSet<NSString *> *)activeResourcePathsForCacheInvalidationWithSelection:(NSArray * _Nullable * _Nullable)selection;
- (nullable NSString *)replacementPathForOriginalPath:(NSString *)path;

- (void)setModification:(NMLModification *)mod enabled:(BOOL)enabled;
- (void)setModificationPriorityOrder:(NSArray<NSString *> *)identifiers;
- (BOOL)isFeatureEnabled:(NMLFeature *)feature inModification:(NMLModification *)mod;
- (void)setFeature:(NMLFeature *)feature enabled:(BOOL)enabled inModification:(NMLModification *)mod;
- (NSString *)installationActionForModification:(NMLModification *)mod;
- (nullable NMLRemoteModification *)cachedRemoteModificationForIdentifier:(NSString *)identifier;
- (nullable NSString *)availableUpdateVersionForModification:(NMLModification *)modification;
- (BOOL)removeModification:(NMLModification *)mod error:(NSError **)error;
- (nullable NMLModification *)previewArchiveAtURL:(NSURL *)archiveURL error:(NSError **)error;
- (nullable NMLModification *)installArchiveAtURL:(NSURL *)archiveURL
                           expectedModificationID:(NSString * _Nullable)expectedModificationID
                                          progress:(void (^ _Nullable)(unsigned long long completed, unsigned long long total))progress
                                             error:(NSError **)error;
- (nullable NMLModification *)installArchiveAtURL:(NSURL *)archiveURL
                           expectedModificationID:(NSString * _Nullable)expectedModificationID
                                         operation:(NSProgress * _Nullable)operation
                                        willCommit:(dispatch_block_t _Nullable)willCommit
                                          progress:(void (^ _Nullable)(unsigned long long completed, unsigned long long total))progress
                                             error:(NSError **)error;

- (void)fetchRemoteLibraryWithCompletion:(void (^)(NSArray<NMLRemoteModification *> * _Nullable mods,
                                                    NSDictionary<NSString *, NSString *> * _Nullable categories,
                                                    NSError * _Nullable error))completion;
- (void)downloadRemoteModification:(NMLRemoteModification *)mod
                           progress:(void (^ _Nullable)(double progress))progress
                         completion:(void (^)(NSURL * _Nullable fileURL, NSError * _Nullable error))completion;
- (nullable NSURLSessionDownloadTask *)downloadRemoteModification:(NMLRemoteModification *)mod
                           byteProgress:(void (^ _Nullable)(int64_t received, int64_t expected))progress
                         completion:(void (^)(NSURL * _Nullable fileURL, NSError * _Nullable error))completion;
@end

NS_ASSUME_NONNULL_END