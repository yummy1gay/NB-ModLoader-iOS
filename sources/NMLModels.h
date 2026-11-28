#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "NMLHTMLRenderer.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *NMLLocalizedString(id _Nullable value, NSString *fallback);
FOUNDATION_EXPORT NSString *NMLLocalizedHTMLString(id _Nullable value, NSString *fallback);
FOUNDATION_EXPORT NSInteger NMLGameVersionCode(void);
FOUNDATION_EXPORT NSString *NMLGameVersionString(void);
FOUNDATION_EXPORT UIImage * _Nullable NMLIconImageFromData(NSData *data);

@interface NMLFeature : NSObject
@property(nonatomic, copy) NSString *key;
@property(nonatomic, copy) NSString *name;
@property(nonatomic, copy) NSString *nameHTML;
@property(nonatomic, copy) NSString *featureDescription;
@property(nonatomic, copy) NSString *featureDescriptionHTML;
@property(nonatomic, copy) NSString *root;
@property(nonatomic, copy) NSArray<NSString *> *patches;
@property(nonatomic, copy) NSArray<NSString *> *conflicts;
@property(nonatomic) NSInteger priority;
@property(nonatomic) BOOL defaultEnabled;
@property(nonatomic, copy) NSDictionary *content;
@end

@interface NMLFeatureGroup : NSObject
@property(nonatomic, copy) NSString *key;
@property(nonatomic, copy) NSString *name;
@property(nonatomic, copy) NSString *nameHTML;
@property(nonatomic, copy) NSString *groupDescription;
@property(nonatomic, copy) NSString *groupDescriptionHTML;
@property(nonatomic, copy) NSArray<NSString *> *featureKeys;
@property(nonatomic) BOOL radioGroup;
@end

@interface NMLModification : NSObject
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic, copy) NSString *title;
@property(nonatomic, copy) NSString *titleHTML;
@property(nonatomic, copy) NSString *author;
@property(nonatomic, copy) NSString *authorHTML;
@property(nonatomic, copy) NSString *modDescription;
@property(nonatomic, copy) NSString *modDescriptionHTML;
@property(nonatomic, copy) NSString *version;
@property(nonatomic, copy) NSString *versionHTML;
@property(nonatomic, copy) NSString *root;
@property(nonatomic, copy) NSArray<NSString *> *patches;
@property(nonatomic, copy) NSArray<NMLFeature *> *features;
@property(nonatomic, copy) NSArray<NMLFeatureGroup *> *featureGroups;
@property(nonatomic, copy) NSDictionary *content;
@property(nonatomic, strong, nullable) NSURL *directoryURL;
@property(nonatomic, strong, nullable) UIImage *icon;
@property(nonatomic) unsigned long long archiveSize;
@property(nonatomic) unsigned long long installedDiskSize;
@property(nonatomic) NSInteger targetGameVersion;
@property(nonatomic) BOOL compatible;
@property(nonatomic) BOOL enabled;

+ (nullable instancetype)modificationWithContent:(NSDictionary *)content
                                      identifier:(NSString *)identifier
                                    directoryURL:(nullable NSURL *)directoryURL
                                           error:(NSError **)error;
+ (nullable instancetype)modificationWithContent:(NSDictionary *)content
                                      identifier:(NSString *)identifier
                                    directoryURL:(nullable NSURL *)directoryURL
                      containsVersionSensitiveSC:(BOOL)containsVersionSensitiveSC
                                           error:(NSError **)error;
@end

@interface NMLRemoteModification : NMLModification
@property(nonatomic, strong, nullable) NSURL *iconURL;
@property(nonatomic, strong) NSURL *downloadURL;
@property(nonatomic) NSInteger downloads;
@property(nonatomic, copy) NSArray<NSString *> *categories;
@end

NS_ASSUME_NONNULL_END