#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class NMLModification, NMLFeature;

@interface NMLModIconView : UIView
@property(nonatomic, strong) UIImageView *imageView;
- (void)setModificationIcon:(nullable UIImage *)image;
@end

@interface NMLModificationToggle : UISwitch
@property(nonatomic, strong) NMLModification *modification;
@end

@interface NMLFeatureToggle : UISwitch
@property(nonatomic, strong) NMLFeature *feature;
@end

@interface NMLPillFlowView : UIView
@end

@interface NMLModStatsStripView : UIView
@end

@interface NMLModCell : UITableViewCell
@property(nonatomic, strong) NMLModIconView *modIconView;
@property(nonatomic, strong) UILabel *titleLabel;
@property(nonatomic, strong) UILabel *authorLabel;
@property(nonatomic, strong) NMLPillFlowView *pillsView;
@property(nonatomic, strong) UILabel *summaryLabel;
@property(nonatomic, weak, nullable) NMLModification *representedModification;
@property(nonatomic, strong) NSLayoutConstraint *iconWidthConstraint;
@property(nonatomic, strong) NSLayoutConstraint *iconHeightConstraint;
@property(nonatomic, copy, nullable) void (^onToggleExpansion)(void);
@property(nonatomic, assign) BOOL isExpanded;
- (void)configureWithModification:(NMLModification *)mod isExpanded:(BOOL)isExpanded;
- (void)configureWithModification:(NMLModification *)mod;
@end

@interface NMLModHeaderView : UIView
@property(nonatomic, strong) NMLModIconView *modIconView;
@property(nonatomic, strong) UILabel *titleLabel;
@property(nonatomic, strong) UITextView *authorLabel;
@property(nonatomic, strong) NMLModStatsStripView *statsStripView;
@property(nonatomic, strong) UITextView *descriptionLabel;
@property(nonatomic, strong) UILabel *warningLabel;
- (void)configureWithModification:(NMLModification *)mod installed:(BOOL)installed;
- (void)configureWithModification:(NMLModification *)mod;
- (void)refreshStatsWithModification:(NMLModification *)mod installed:(BOOL)installed;
@end

NS_ASSUME_NONNULL_END
