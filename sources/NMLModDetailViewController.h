#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class NMLModification, NMLFeatureToggle;

typedef NS_ENUM(NSInteger, NMLModDetailMode) {
    NMLModDetailModeInstalled,
    NMLModDetailModeRemote,
    NMLModDetailModeLocalArchive
};

@interface NMLModDetailViewController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property(nonatomic, strong) NMLModification *modification;
@property(nonatomic) NMLModDetailMode mode;
@property(nonatomic, strong, nullable) NSURL *archiveURL;
@property(nonatomic) BOOL removeArchiveAfterInstall;
@property(nonatomic) BOOL startsCatalogUpdateOnAppearance;
@property(nonatomic, readonly) BOOL installing;
@property(nonatomic, copy, nullable) dispatch_block_t onCancelOrClose;
- (instancetype)initWithModification:(NMLModification *)modification
                                mode:(NMLModDetailMode)mode
                          archiveURL:(nullable NSURL *)archiveURL;
@end

NS_ASSUME_NONNULL_END