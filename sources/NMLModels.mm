#import "NMLModels.h"
#import "NMLLocalization.h"
#import <ImageIO/ImageIO.h>

static NSString *const NMLErrorDomain = @"nml.models";

UIImage *NMLIconImageFromData(NSData *data) {
    if (!data.length || data.length > 8 * 1024 * 1024) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @320,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES
    };
    CGImageRef thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!thumbnail) return nil;
    UIImage *image = [UIImage imageWithCGImage:thumbnail scale:UIScreen.mainScreen.scale orientation:UIImageOrientationUp];
    CGImageRelease(thumbnail);
    return image;
}

static NSString *NMLPlainText(NSString *value) {
    if (![value containsString:@"<"] && ![value containsString:@"&"]) return value;
    return [NMLPlainHTMLString(value)
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

NSString *NMLLocalizedHTMLString(id value, NSString *fallback) {
    if ([value isKindOfClass:NSString.class]) {
        return value;
    }
    if (![value isKindOfClass:NSDictionary.class]) {
        return fallback;
    }

    NSDictionary *translations = value;
    NSString *language = NMLCurrentLanguageCode().lowercaseString;
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if (language.length) [candidates addObject:language];
    NSDictionary<NSString *, NSArray<NSString *> *> *aliases = @{
        @"uk": @[@"ua"],
        @"ja": @[@"jp"],
        @"ko": @[@"kr"],
        @"zh-hant": @[@"cnt", @"cn"],
        @"zh-hans": @[@"cn", @"cnt"],
        @"zh": @[@"cn", @"cnt"],
        @"es-419": @[@"es-419", @"es"]
    };
    for (NSString *alias in aliases[language] ?: @[]) {
        if (![candidates containsObject:alias]) [candidates addObject:alias];
    }
    for (NSString *standard in @[@"en", @"default"]) {
        if (![candidates containsObject:standard]) [candidates addObject:standard];
    }

    NSMutableArray<NSString *> *sortedKeys = [NSMutableArray array];
    for (id key in translations) {
        if ([key isKindOfClass:NSString.class]) [sortedKeys addObject:key];
    }
    [sortedKeys sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [a compare:b options:NSLiteralSearch];
    }];

    for (NSString *candidate in candidates) {
        id text = translations[candidate];
        if ([text isKindOfClass:NSString.class]) {
            return text;
        }
        for (NSString *key in sortedKeys) {
            if ([key caseInsensitiveCompare:candidate] == NSOrderedSame &&
                [translations[key] isKindOfClass:NSString.class]) {
                return translations[key];
            }
        }
    }
    return fallback;
}

NSString *NMLLocalizedString(id value, NSString *fallback) {
    return NMLPlainText(NMLLocalizedHTMLString(value, fallback));
}

NSString *NMLGameVersionString(void) {
    NSString *version = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"];
    return [version isKindOfClass:NSString.class] && version.length ? version : @"0.0";
}

NSInteger NMLGameVersionCode(void) {
    NSArray<NSString *> *parts = [NMLGameVersionString() componentsSeparatedByString:@"."];
    return parts.count > 0 ? parts[0].integerValue : 0;
}

static NSArray<NSString *> *NMLStringArray(id value) {
    if ([value isKindOfClass:NSString.class]) {
        return @[value];
    }
    if (![value isKindOfClass:NSArray.class]) {
        return @[];
    }
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    for (id item in value) {
        if ([item isKindOfClass:NSString.class]) {
            [result addObject:item];
        }
    }
    return result;
}

@implementation NMLFeature
@end

@implementation NMLFeatureGroup
@end

@implementation NMLModification

+ (instancetype)modificationWithContent:(NSDictionary *)content
                              identifier:(NSString *)identifier
                            directoryURL:(NSURL *)directoryURL
                                   error:(NSError **)error {
    BOOL isDirectory = NO;
    BOOL containsVersionSensitiveSC = directoryURL &&
        [[NSFileManager defaultManager] fileExistsAtPath:
            [[directoryURL URLByAppendingPathComponent:@"sc" isDirectory:YES] path]
                                             isDirectory:&isDirectory] && isDirectory;
    return [self modificationWithContent:content
                              identifier:identifier
                            directoryURL:directoryURL
              containsVersionSensitiveSC:containsVersionSensitiveSC
                                   error:error];
}

+ (instancetype)modificationWithContent:(NSDictionary *)content
                              identifier:(NSString *)identifier
                            directoryURL:(NSURL *)directoryURL
              containsVersionSensitiveSC:(BOOL)containsVersionSensitiveSC
                                   error:(NSError **)error {
    if (![content isKindOfClass:NSDictionary.class] || identifier.length == 0 ||
        ![[NSUUID alloc] initWithUUIDString:identifier]) {
        if (error) {
            *error = [NSError errorWithDomain:NMLErrorDomain code:1 userInfo:@{
                NSLocalizedDescriptionKey: NMLText(@"Invalid modification metadata or UUID.")
            }];
        }
        return nil;
    }

    id rawSpec = content[@"@spec"];
    BOOL validSpec = (!rawSpec || rawSpec == NSNull.null);
    if (!validSpec && [rawSpec isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)rawSpec) != CFBooleanGetTypeID()) {
        double specDouble = [rawSpec doubleValue];
        validSpec = (specDouble == 0.0 && [rawSpec integerValue] == 0);
    }
    if (!validSpec) {
        if (error) {
            *error = [NSError errorWithDomain:NMLErrorDomain code:2 userInfo:@{
                NSLocalizedDescriptionKey: NMLText(@"This modification uses an unsupported specification.")
            }];
        }
        return nil;
    }

    NMLModification *mod = [NMLModification new];
    mod.identifier = identifier.lowercaseString;
    mod.content = content;
    mod.directoryURL = directoryURL;
    mod.titleHTML = NMLLocalizedHTMLString(content[@"@title"], identifier);
    mod.title = NMLPlainText(mod.titleHTML);
    mod.authorHTML = NMLLocalizedHTMLString(content[@"@author"], @"");
    mod.author = NMLPlainText(mod.authorHTML);
    mod.modDescriptionHTML = NMLLocalizedHTMLString(content[@"@description"], @"");
    mod.modDescription = NMLPlainText(mod.modDescriptionHTML);
    id version = content[@"@version"];
    NSString *trimmedVersion = [version isKindOfClass:NSString.class]
        ? [(NSString *)version stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
        : nil;
    NSString *plainVersion = trimmedVersion.length ? NMLPlainText(trimmedVersion) : @"";
    if (plainVersion.length) {
        mod.versionHTML = (NSString *)version;
        mod.version = plainVersion;
    } else {
        mod.versionHTML = @"1.0.0";
        mod.version = @"1.0.0";
    }
    id root = content[@"@root"];
    mod.root = [root isKindOfClass:NSString.class] ? root : @"";
    mod.patches = NMLStringArray(content[@"@patches"]);
    NSDictionary *featureObjects = [content[@"@features"] isKindOfClass:NSDictionary.class]
        ? content[@"@features"] : @{};
    NSMutableArray<NMLFeature *> *features = [NSMutableArray array];
    [featureObjects enumerateKeysAndObjectsUsingBlock:^(id key, id value, __unused BOOL *stop) {
        if (![key isKindOfClass:NSString.class] || ![value isKindOfClass:NSDictionary.class]) {
            return;
        }
        NSDictionary *featureJSON = value;
        NMLFeature *feature = [NMLFeature new];
        feature.key = key;
        feature.content = featureJSON;
        feature.nameHTML = NMLLocalizedHTMLString(featureJSON[@"@name"], key);
        feature.name = NMLPlainText(feature.nameHTML);
        feature.featureDescriptionHTML = NMLLocalizedHTMLString(featureJSON[@"@description"], @"");
        feature.featureDescription = NMLPlainText(feature.featureDescriptionHTML);
        id featureRoot = featureJSON[@"@root"];
        feature.root = [featureRoot isKindOfClass:NSString.class] ? featureRoot : key;
        feature.patches = NMLStringArray(featureJSON[@"@patches"]);
        feature.conflicts = NMLStringArray(featureJSON[@"@conflicts"]);
        feature.priority = [featureJSON[@"@priority"] respondsToSelector:@selector(integerValue)]
            ? [featureJSON[@"@priority"] integerValue] : 0;
        feature.defaultEnabled = ![featureJSON[@"@enabled"] respondsToSelector:@selector(boolValue)] ||
            [featureJSON[@"@enabled"] boolValue];
        [features addObject:feature];
    }];
    [features sortUsingComparator:^NSComparisonResult(NMLFeature *a, NMLFeature *b) {
        if (a.priority != b.priority) {
            return a.priority < b.priority ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a.key compare:b.key];
    }];
    mod.features = features;

    NSDictionary *groupObjects = [content[@"@feature_groups"] isKindOfClass:NSDictionary.class]
        ? content[@"@feature_groups"] : @{};
    NSMutableArray<NMLFeatureGroup *> *featureGroups = [NSMutableArray array];
    [groupObjects enumerateKeysAndObjectsUsingBlock:^(id key, id value, __unused BOOL *stop) {
        if (![key isKindOfClass:NSString.class] || ![value isKindOfClass:NSDictionary.class]) return;
        NSDictionary *groupJSON = value;
        NMLFeatureGroup *group = [NMLFeatureGroup new];
        group.key = key;
        group.nameHTML = NMLLocalizedHTMLString(groupJSON[@"@name"], key);
        group.name = NMLPlainText(group.nameHTML);
        group.groupDescriptionHTML = NMLLocalizedHTMLString(groupJSON[@"@description"], @"");
        group.groupDescription = NMLPlainText(group.groupDescriptionHTML);
        group.featureKeys = NMLStringArray(groupJSON[@"@features"]);
        group.radioGroup = [groupJSON[@"@type"] isKindOfClass:NSString.class] &&
            [groupJSON[@"@type"] caseInsensitiveCompare:@"RADIO_GROUP"] == NSOrderedSame;
        [featureGroups addObject:group];
    }];
    mod.featureGroups = featureGroups;

    NSInteger gameVersion = NMLGameVersionCode();
    id rawTargetVersion = content[@"@gv"];
    BOOL targetVersionIsBoolean = [rawTargetVersion isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)rawTargetVersion) == CFBooleanGetTypeID();
    NSInteger targetVersion = (!targetVersionIsBoolean && [rawTargetVersion respondsToSelector:@selector(integerValue)])
        ? [rawTargetVersion integerValue] : 0;
    mod.targetGameVersion = targetVersion > 0 ? targetVersion : 0;
    BOOL legacyThemePatch = targetVersion <= 59 && content[@"location_themes"] != nil;
    mod.compatible = targetVersion == gameVersion || (!containsVersionSensitiveSC && !legacyThemePatch);
    return mod;
}

@end

@implementation NMLRemoteModification
@end