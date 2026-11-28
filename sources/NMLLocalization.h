#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const NMLLanguageDidChangeNotification;
FOUNDATION_EXPORT NSNotificationName const NMLInterfaceScaleDidChangeNotification;

FOUNDATION_EXPORT NSString *NMLCurrentLanguageCode(void);
FOUNDATION_EXPORT NSString *NMLSelectedLanguageCode(void);
FOUNDATION_EXPORT void NMLSetSelectedLanguageCode(NSString * _Nullable languageCode);
FOUNDATION_EXPORT NSString *NMLText(NSString * _Nullable english);
FOUNDATION_EXPORT NSString *NMLFormat(NSString *englishFormat, ...) NS_FORMAT_FUNCTION(1, 2);
FOUNDATION_EXPORT CGFloat NMLInterfaceScale(void);
FOUNDATION_EXPORT CGFloat NMLScaled(CGFloat value);
FOUNDATION_EXPORT void NMLSetInterfaceScale(CGFloat scale);

NS_ASSUME_NONNULL_END