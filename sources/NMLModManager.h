#import <Foundation/Foundation.h>
#import "NMLModels.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const NMLModManagerDidReloadNotification;
FOUNDATION_EXPORT NSNotificationName const NMLLibraryIndexDidChangeNotification;
FOUNDATION_EXPORT NSNotificationName const NMLSortLibraryByPopularityDidChangeNotification;
FOUNDATION_EXPORT NSString *const NMLDefaultLibraryIndexURLString;
FOUNDATION_EXPORT BOOL NMLModManagerIsInitializing(void);
FOUNDATION_EXPORT NSUInteger NMLModManagerResourceGeneration(void);
FOUNDATION_EXPORT NSString *NMLTransformAndroidPath(NSString *string, NSURL * _Nullable modDirectoryURL, NSURL * _Nullable modsDirectoryURL);

@interface NMLModManager : NSObject
@property(atomic, copy, readonly) NSArray<NMLModification *> *modifications;
@property(nonatomic, readonly) NSURL *modsDirectoryURL;
@property(nonatomic) BOOL allowsUnsignedZIPArchives;
@property(nonatomic) BOOL sortLibraryByPopularity;
@property(nonatomic, copy) NSString *libraryIndexURLString;

+ (instancetype)sharedManager;
- (void)reload;
- (void)waitForPendingReloads;
- (void)preparePatchedResources;
- (NSSet<NSString *> *)activeResourcePathsForCacheInvalidation;
- (nullable NSString *)replacementPathForOriginalPath:(NSString *)path;

- (void)setModification:(NMLModification *)mod enabled:(BOOL)enabled;
- (void)setModificationPriorityOrder:(NSArray<NSString *> *)identifiers;
- (BOOL)isFeatureEnabled:(NMLFeature *)feature inModification:(NMLModification *)mod;
- (void)setFeature:(NMLFeature *)feature enabled:(BOOL)enabled inModification:(NMLModification *)mod;
- (BOOL)removeModification:(NMLModification *)mod error:(NSError **)error;
- (nullable NMLModification *)previewArchiveAtURL:(NSURL *)archiveURL error:(NSError **)error;
- (nullable NMLModification *)installArchiveAtURL:(NSURL *)archiveURL
                                          progress:(void (^ _Nullable)(unsigned long long completed, unsigned long long total))progress
                                             error:(NSError **)error;

- (void)fetchRemoteLibraryWithCompletion:(void (^)(NSArray<NMLRemoteModification *> * _Nullable mods,
                                                    NSDictionary<NSString *, NSString *> * _Nullable categories,
                                                    NSError * _Nullable error))completion;
- (void)downloadRemoteModification:(NMLRemoteModification *)mod
                           progress:(void (^ _Nullable)(double progress))progress
                         completion:(void (^)(NSURL * _Nullable fileURL, NSError * _Nullable error))completion;
@end

NS_ASSUME_NONNULL_END