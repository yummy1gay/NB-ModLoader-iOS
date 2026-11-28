#import "NMLLogging.h"
#import "NMLLocalization.h"
#import <stdarg.h>
#include <atomic>

NSNotificationName const NMLLoggingSettingDidChangeNotification = @"nml.notification.loggingSettingDidChange";
static const unsigned long long NMLMaximumLogSize = 2 * 1024 * 1024;
static NSString *const NMLLoggingEnabledKey = @"nml.settings.loggingEnabled";
static thread_local BOOL NMLIsWritingLog = NO;
static std::atomic_bool NMLLogEnabled{false};
static NSFileHandle *NMLCachedLogHandle = nil;

BOOL NMLLoggingEnabled(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NMLLogEnabled.store([NSUserDefaults.standardUserDefaults boolForKey:NMLLoggingEnabledKey]);
    });
    return NMLLogEnabled.load();
}

void NMLSetLoggingEnabled(BOOL enabled) {
    NMLLoggingEnabled();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    @synchronized (defaults) {
        [defaults setBool:enabled forKey:NMLLoggingEnabledKey];
        NMLLogEnabled.store(enabled);
    }
    [NSNotificationCenter.defaultCenter postNotificationName:NMLLoggingSettingDidChangeNotification object:nil];
}

BOOL NMLLoggingIsActive(void) {
    return NMLIsWritingLog;
}

static NSRecursiveLock *NMLLogLock(void) {
    static NSRecursiveLock *lock;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ lock = [NSRecursiveLock new]; });
    return lock;
}

NSURL *NMLLogFileURL(void) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSURL *support = [manager URLForDirectory:NSApplicationSupportDirectory
                                     inDomain:NSUserDomainMask
                            appropriateForURL:nil
                                       create:YES
                                        error:nil];
    NSURL *directory = [support URLByAppendingPathComponent:@"NullsModLoader" isDirectory:YES];
    [manager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
    return [directory URLByAppendingPathComponent:@"NullsModLoader.log" isDirectory:NO];
}

static NSString *NMLLogTimestamp(void) {
    static NSDateFormatter *formatter;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.timeZone = NSTimeZone.localTimeZone;
        formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
    });
    return [formatter stringFromDate:NSDate.date];
}

static NSErrorDomain const NMLLoggingErrorDomain = @"nml.logging";

void NMLLog(NSString *format, ...) {
    if (!NMLLoggingEnabled() || !format.length || NMLIsWritingLog) return;
    NMLIsWritingLog = YES;
    @try {
        va_list arguments;
        va_start(arguments, format);
        NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
        va_end(arguments);
        if (!message.length) return;

        NSRecursiveLock *lock = NMLLogLock();
        [lock lock];
        @try {
            @autoreleasepool {
                NSURL *url = NMLLogFileURL();
                NSFileManager *manager = NSFileManager.defaultManager;
                NSNumber *fileSize = nil;
                [url getResourceValue:&fileSize forKey:NSURLFileSizeKey error:nil];
                if (fileSize.unsignedLongLongValue > NMLMaximumLogSize) {
                    NMLCachedLogHandle = nil;
                    NSURL *previous = [url.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"NullsModLoader.previous.log"];
                    [manager removeItemAtURL:previous error:nil];
                    [manager moveItemAtURL:url toURL:previous error:nil];
                }

                NSString *line = [NSString stringWithFormat:@"[%@] %@\n", NMLLogTimestamp(), message];
                NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
                if (![manager fileExistsAtPath:url.path]) {
                    NMLCachedLogHandle = nil;
                    [data writeToURL:url options:NSDataWritingAtomic error:nil];
                } else {
                    if (!NMLCachedLogHandle) {
                        NMLCachedLogHandle = [NSFileHandle fileHandleForWritingToURL:url error:nil];
                        if (NMLCachedLogHandle) [NMLCachedLogHandle seekToEndOfFile];
                    }
                    if (NMLCachedLogHandle) {
                        @try {
                            [NMLCachedLogHandle writeData:data];
                        } @catch (__unused NSException *exception) {
                            NMLCachedLogHandle = nil;
                        }
                    }
                }
            }
            NSLog(@"[NullsModLoader] %@", message);
        } @finally {
            [lock unlock];
        }
    } @finally {
        NMLIsWritingLog = NO;
    }
}

NSString *NMLReadLog(void) {
    if (NMLIsWritingLog) return @"";
    NMLIsWritingLog = YES;
    NSRecursiveLock *lock = NMLLogLock();
    [lock lock];
    NSString *contents = @"";
    @try {
        contents = [NSString stringWithContentsOfURL:NMLLogFileURL()
                                             encoding:NSUTF8StringEncoding
                                                error:nil] ?: @"";
    } @finally {
        [lock unlock];
        NMLIsWritingLog = NO;
    }
    return contents;
}

BOOL NMLClearLog(NSError **error) {
    if (NMLIsWritingLog) {
        if (error) {
            *error = [NSError errorWithDomain:NMLLoggingErrorDomain code:1 userInfo:@{
                NSLocalizedDescriptionKey: NMLText(@"The diagnostic log is currently busy.")
            }];
        }
        return NO;
    }
    NMLIsWritingLog = YES;
    NSRecursiveLock *lock = NMLLogLock();
    [lock lock];
    BOOL result = NO;
    @try {
        NSURL *url = NMLLogFileURL();
        NSURL *previous = [url.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"NullsModLoader.previous.log"];
        NMLCachedLogHandle = nil;
        NSFileManager *manager = NSFileManager.defaultManager;
        NSError *currentError = nil;
        BOOL removedCurrent = ![manager fileExistsAtPath:url.path] ||
            [manager removeItemAtURL:url error:&currentError];
        NSError *previousError = nil;
        BOOL removedPrevious = ![manager fileExistsAtPath:previous.path] ||
            [manager removeItemAtURL:previous error:&previousError];
        result = removedCurrent && removedPrevious;
        if (!result && error) {
            *error = currentError ?: previousError ?: [NSError errorWithDomain:NMLLoggingErrorDomain code:2 userInfo:@{
                NSLocalizedDescriptionKey: NMLText(@"Could not clear diagnostic logs.")
            }];
        }
    } @finally {
        [lock unlock];
        NMLIsWritingLog = NO;
    }
    return result;
}