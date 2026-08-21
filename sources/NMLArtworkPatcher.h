#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface NMLArtworkPatcher : NSObject
+ (nullable NSData *)patchCSVData:(NSData *)source
                            patch:(NSDictionary *)patch
                            error:(NSError **)error;
+ (void)mergeDictionary:(NSMutableDictionary *)base withDictionary:(NSDictionary *)extension;
@end

NS_ASSUME_NONNULL_END