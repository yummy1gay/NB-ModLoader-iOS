#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface NMLZipArchive : NSObject
@property(nonatomic, readonly) NSArray<NSString *> *entryNames;

+ (nullable instancetype)archiveWithURL:(NSURL *)url error:(NSError **)error;
- (nullable NSData *)dataForEntry:(NSString *)name maximumSize:(NSUInteger)maximumSize error:(NSError **)error;
- (BOOL)extractToDirectory:(NSURL *)directory
             skippingRoots:(NSSet<NSString *> *)skippingRoots
                   progress:(void (^ _Nullable)(unsigned long long completed, unsigned long long total))progress
                      error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END