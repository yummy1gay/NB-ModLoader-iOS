#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *NMLCompactCountString(NSInteger count);
FOUNDATION_EXPORT NSString *NMLExactDecimalCountString(NSInteger count);
FOUNDATION_EXPORT UIImage *NMLPlaceholderIcon(void);
FOUNDATION_EXPORT NSCache<NSURL *, UIImage *> *NMLRemoteIconCache(void);
FOUNDATION_EXPORT NSUInteger NMLImageMemoryCost(UIImage *image);
FOUNDATION_EXPORT BOOL NMLShouldAnimateView(UIView * _Nullable view);
FOUNDATION_EXPORT void NMLCrossfadeView(UIView *view, dispatch_block_t changes);
FOUNDATION_EXPORT void NMLShowMessage(UIViewController *controller, NSString *title, NSString *message);
FOUNDATION_EXPORT UIAlertController *NMLProgressAlert(NSString *title, NSString *message,
    UIProgressView * _Nullable * _Nullable progressView);
FOUNDATION_EXPORT UIAlertController *NMLCancellableProgressAlert(NSString *title, NSString *message,
    UIProgressView * _Nullable * _Nullable progressView, UIButton * _Nullable * _Nullable cancelButton);
FOUNDATION_EXPORT void NMLDismissAlertThen(UIViewController * _Nullable alert, dispatch_block_t _Nullable completion);
FOUNDATION_EXPORT void NMLShowGameReloadError(UIViewController *controller, NSError *error);
FOUNDATION_EXPORT void NMLSetActionButton(UIButton *button, NSString *title, UIColor *color);
FOUNDATION_EXPORT UIButton *NMLActionButton(NSString *title);
FOUNDATION_EXPORT UITextView *NMLHTMLTextView(void);
FOUNDATION_EXPORT UIWindow * _Nullable NMLKeyWindow(void);
FOUNDATION_EXPORT UIViewController * _Nullable NMLTopController(UIViewController * _Nullable controller);

NS_ASSUME_NONNULL_END
