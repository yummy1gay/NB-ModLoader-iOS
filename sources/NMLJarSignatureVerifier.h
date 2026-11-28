#import <Foundation/Foundation.h>

@class NMLZipArchive;

NS_ASSUME_NONNULL_BEGIN

@interface NMLJarSignatureVerifier : NSObject
+ (BOOL)verifyArchive:(NMLZipArchive *)archive
   extractedDirectory:(NSURL *)directory
                 error:(NSError **)error;
+ (BOOL)verifyArchive:(NMLZipArchive *)archive
   extractedDirectory:(NSURL *)directory
            operation:(NSProgress * _Nullable)operation
                 error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END