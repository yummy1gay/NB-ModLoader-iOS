#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const NMLRemoteLibraryDidLoadNotification;
FOUNDATION_EXPORT UINavigationController *NMLCreateModLoaderNavigationController(void);
FOUNDATION_EXPORT void NMLPresentModLoader(void);
FOUNDATION_EXPORT BOOL NMLIsModManagerURL(NSURL * _Nullable url);
FOUNDATION_EXPORT BOOL NMLHandleIncomingModURL(NSURL *url);

@interface NMLMenuViewController : UITableViewController
@end

NS_ASSUME_NONNULL_END