#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *NMLArchiveRootKey(NSString *entryName);
FOUNDATION_EXPORT BOOL NMLInstallationCancelled(NSProgress * _Nullable operation, NSError **error);

@interface NMLZipArchive : NSObject
@property(nonatomic, readonly) NSArray<NSString *> *entryNames;

+ (nullable instancetype)archiveWithURL:(NSURL *)url error:(NSError **)error;
- (nullable NSData *)dataForEntry:(NSString *)name maximumSize:(NSUInteger)maximumSize error:(NSError **)error;
- (BOOL)extractToDirectory:(NSURL *)directory
             skippingRoots:(NSSet<NSString *> *)skippingRoots
                   progress:(void (^ _Nullable)(unsigned long long completed, unsigned long long total))progress
                      error:(NSError **)error;
- (BOOL)extractToDirectory:(NSURL *)directory
             skippingRoots:(NSSet<NSString *> *)skippingRoots
                 operation:(NSProgress * _Nullable)operation
                   progress:(void (^ _Nullable)(unsigned long long completed, unsigned long long total))progress
                      error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END