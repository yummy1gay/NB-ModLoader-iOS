#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const NMLLoggingSettingDidChangeNotification;
FOUNDATION_EXPORT NSURL *NMLLogFileURL(void);
FOUNDATION_EXPORT BOOL NMLLoggingEnabled(void);
FOUNDATION_EXPORT void NMLSetLoggingEnabled(BOOL enabled);
FOUNDATION_EXPORT BOOL NMLLoggingIsActive(void);
FOUNDATION_EXPORT void NMLLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
FOUNDATION_EXPORT NSString *NMLReadLog(void);
FOUNDATION_EXPORT BOOL NMLClearLog(NSError **error);

NS_ASSUME_NONNULL_END