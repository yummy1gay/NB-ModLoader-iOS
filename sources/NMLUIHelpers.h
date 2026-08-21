#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class NMLModification;

FOUNDATION_EXPORT NSString *NMLModificationMetadataHTML(NMLModification *mod);
FOUNDATION_EXPORT UIImage *NMLPlaceholderIcon(void);
FOUNDATION_EXPORT NSCache<NSURL *, UIImage *> *NMLRemoteIconCache(void);
FOUNDATION_EXPORT NSUInteger NMLImageMemoryCost(UIImage *image);
FOUNDATION_EXPORT void NMLShowMessage(UIViewController *controller, NSString *title, NSString *message);
FOUNDATION_EXPORT UIAlertController *NMLProgressAlert(NSString *title, NSString *message,
    UIProgressView * _Nullable * _Nullable progressView);
FOUNDATION_EXPORT void NMLShowGameReloadError(UIViewController *controller, NSError *error);
FOUNDATION_EXPORT void NMLSetActionButton(UIButton *button, NSString *title, UIColor *color);
FOUNDATION_EXPORT UIButton *NMLActionButton(NSString *title);
FOUNDATION_EXPORT UITextView *NMLHTMLTextView(void);
FOUNDATION_EXPORT UIWindow * _Nullable NMLKeyWindow(void);
FOUNDATION_EXPORT UIViewController * _Nullable NMLTopController(UIViewController * _Nullable controller);

NS_ASSUME_NONNULL_END