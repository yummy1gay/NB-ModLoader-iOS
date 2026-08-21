#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSAttributedString *NMLAttributedHTMLString(
    NSString *html,
    UIFont *baseFont,
    UIColor *baseColor
);

FOUNDATION_EXPORT NSString *NMLPlainHTMLString(NSString *html);

NS_ASSUME_NONNULL_END