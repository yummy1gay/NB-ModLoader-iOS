#import "NMLModCell.h"
#import "NMLUIHelpers.h"
#import "NMLLocalization.h"
#import "NMLModels.h"

@implementation NMLModIconView

- (instancetype)init {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.backgroundColor = UIColor.clearColor;
    self.layer.cornerRadius = NMLScaled(8);
    self.layer.borderWidth = 0;
    self.clipsToBounds = YES;
    _imageView = [UIImageView new];
    _imageView.translatesAutoresizingMaskIntoConstraints = NO;
    _imageView.contentMode = UIViewContentModeScaleToFill;
    _imageView.clipsToBounds = YES;
    _imageView.tintColor = UIColor.tertiaryLabelColor;
    [self addSubview:_imageView];
    [NSLayoutConstraint activateConstraints:@[
        [_imageView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_imageView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_imageView.topAnchor constraintEqualToAnchor:self.topAnchor],
        [_imageView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor]
    ]];
    [self setModificationIcon:nil];
    return self;
}

- (void)setModificationIcon:(UIImage *)image {
    self.layer.cornerRadius = NMLScaled(8);
    self.imageView.image = image ?: NMLPlaceholderIcon();
    self.imageView.contentMode = image ? UIViewContentModeScaleToFill : UIViewContentModeCenter;
    self.backgroundColor = image ? UIColor.clearColor : UIColor.secondarySystemBackgroundColor;
    self.layer.borderWidth = image ? 0 : 1.0 / UIScreen.mainScreen.scale;
    self.layer.borderColor = image ? UIColor.clearColor.CGColor : UIColor.separatorColor.CGColor;
    [self setNeedsLayout];
}

@end

@implementation NMLModificationToggle
@end

@implementation NMLFeatureToggle
@end

@implementation NMLModCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    _modIconView = [NMLModIconView new];
    _titleLabel = [UILabel new];
    _titleLabel.font = [UIFont systemFontOfSize:NMLScaled(19) weight:UIFontWeightRegular];
    _titleLabel.numberOfLines = 1;
    _authorLabel = [UILabel new];
    _authorLabel.font = [UIFont systemFontOfSize:NMLScaled(14) weight:UIFontWeightRegular];
    _authorLabel.textColor = UIColor.secondaryLabelColor;
    _metadataLabel = [UILabel new];
    _metadataLabel.font = [UIFont systemFontOfSize:NMLScaled(12)];
    _metadataLabel.textColor = UIColor.tertiaryLabelColor;
    _metadataLabel.numberOfLines = 1;
    _summaryLabel = [UILabel new];
    _summaryLabel.font = [UIFont systemFontOfSize:NMLScaled(14)];
    _summaryLabel.textColor = UIColor.secondaryLabelColor;
    _summaryLabel.numberOfLines = 2;
    _summaryLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _summaryLabel.userInteractionEnabled = YES;
    UITapGestureRecognizer *summaryTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(summaryTapped)];
    [_summaryLabel addGestureRecognizer:summaryTap];

    UIStackView *textStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _authorLabel, _metadataLabel, _summaryLabel]];
    textStack.translatesAutoresizingMaskIntoConstraints = NO;
    textStack.axis = UILayoutConstraintAxisVertical;
    textStack.spacing = 2;
    [self.contentView addSubview:_modIconView];
    [self.contentView addSubview:textStack];
    _iconWidthConstraint = [_modIconView.widthAnchor constraintEqualToConstant:NMLScaled(64)];
    _iconHeightConstraint = [_modIconView.heightAnchor constraintEqualToConstant:NMLScaled(64)];
    [NSLayoutConstraint activateConstraints:@[
        [_modIconView.leadingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.leadingAnchor],
        [_modIconView.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.layoutMarginsGuide.topAnchor],
        [_modIconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        _iconWidthConstraint,
        _iconHeightConstraint,
        [textStack.leadingAnchor constraintEqualToAnchor:_modIconView.trailingAnchor constant:12],
        [textStack.trailingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.trailingAnchor],
        [textStack.topAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.topAnchor],
        [textStack.bottomAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.bottomAnchor]
    ]];
    return self;
}

- (void)summaryTapped {
    if (self.onToggleExpansion) {
        self.onToggleExpansion();
    }
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.representedModification = nil;
    self.accessoryView = nil;
    self.accessoryType = UITableViewCellAccessoryNone;
    self.onToggleExpansion = nil;
    self.summaryLabel.numberOfLines = 2;
    self.summaryLabel.lineBreakMode = NSLineBreakByTruncatingTail;
}

- (void)configureWithModification:(NMLModification *)mod isExpanded:(BOOL)isExpanded {
    self.representedModification = mod;
    self.isExpanded = isExpanded;
    UIFont *titleFont = [UIFont systemFontOfSize:NMLScaled(19) weight:UIFontWeightRegular];
    UIFont *authorFont = [UIFont systemFontOfSize:NMLScaled(14) weight:UIFontWeightRegular];
    UIFont *metadataFont = [UIFont systemFontOfSize:NMLScaled(12)];
    UIFont *summaryFont = [UIFont systemFontOfSize:NMLScaled(14)];
    self.titleLabel.font = titleFont;
    self.authorLabel.font = authorFont;
    self.metadataLabel.font = metadataFont;
    self.summaryLabel.font = summaryFont;
    self.iconWidthConstraint.constant = NMLScaled(64);
    self.iconHeightConstraint.constant = NMLScaled(64);
    [self.modIconView setModificationIcon:mod.icon];
    self.titleLabel.attributedText = NMLAttributedHTMLString(mod.titleHTML.length ? mod.titleHTML : mod.title,
        titleFont, UIColor.labelColor);
    NSString *authorHTML = mod.authorHTML.length ? mod.authorHTML : NMLText(@"Unknown author");
    self.authorLabel.attributedText = NMLAttributedHTMLString(authorHTML, authorFont, UIColor.secondaryLabelColor);
    NSString *metadataHTML = NMLModificationMetadataHTML(mod);
    self.metadataLabel.attributedText = NMLAttributedHTMLString(metadataHTML, metadataFont, UIColor.tertiaryLabelColor);
    self.metadataLabel.hidden = metadataHTML.length == 0;
    UIColor *summaryColor = mod.compatible ? UIColor.secondaryLabelColor : UIColor.systemRedColor;
    NSString *summaryHTML = mod.modDescriptionHTML.length ? mod.modDescriptionHTML : NMLText(@"No description provided.");
    self.summaryLabel.attributedText = NMLAttributedHTMLString(summaryHTML, summaryFont, summaryColor);
    self.summaryLabel.numberOfLines = isExpanded ? 0 : 2;
    self.summaryLabel.lineBreakMode = isExpanded ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingTail;
}

- (void)configureWithModification:(NMLModification *)mod {
    [self configureWithModification:mod isExpanded:NO];
}

@end

@implementation NMLModHeaderView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.layoutMargins = UIEdgeInsetsMake(NMLScaled(18), NMLScaled(20), NMLScaled(18), NMLScaled(20));
    _modIconView = [NMLModIconView new];
    [_modIconView.widthAnchor constraintEqualToConstant:NMLScaled(92)].active = YES;
    [_modIconView.heightAnchor constraintEqualToConstant:NMLScaled(92)].active = YES;
    _titleLabel = [UILabel new];
    _titleLabel.font = [UIFont systemFontOfSize:NMLScaled(25) weight:UIFontWeightMedium];
    _titleLabel.numberOfLines = 2;
    _authorLabel = NMLHTMLTextView();
    _authorLabel.font = [UIFont systemFontOfSize:NMLScaled(16) weight:UIFontWeightRegular];
    _authorLabel.textColor = UIColor.secondaryLabelColor;
    _metadataLabel = [UILabel new];
    _metadataLabel.font = [UIFont systemFontOfSize:NMLScaled(13)];
    _metadataLabel.textColor = UIColor.tertiaryLabelColor;
    _metadataLabel.numberOfLines = 2;
    _descriptionLabel = NMLHTMLTextView();
    _descriptionLabel.font = [UIFont systemFontOfSize:NMLScaled(15)];
    _descriptionLabel.textColor = UIColor.labelColor;
    _warningLabel = [UILabel new];
    _warningLabel.font = [UIFont systemFontOfSize:NMLScaled(14) weight:UIFontWeightSemibold];
    _warningLabel.textColor = UIColor.systemRedColor;
    _warningLabel.numberOfLines = 0;
    _warningLabel.text = NMLText(@"This modification targets an older game version and may not work correctly.");

    UIStackView *info = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _authorLabel, _metadataLabel]];
    info.axis = UILayoutConstraintAxisVertical;
    info.spacing = 4;
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[_modIconView, info]];
    top.axis = UILayoutConstraintAxisHorizontal;
    top.alignment = UIStackViewAlignmentTop;
    top.spacing = 14;
    UIStackView *root = [[UIStackView alloc] initWithArrangedSubviews:@[top, _descriptionLabel, _warningLabel]];
    root.translatesAutoresizingMaskIntoConstraints = NO;
    root.axis = UILayoutConstraintAxisVertical;
    root.spacing = 12;
    [self addSubview:root];
    [NSLayoutConstraint activateConstraints:@[
        [root.leadingAnchor constraintEqualToAnchor:self.layoutMarginsGuide.leadingAnchor],
        [root.trailingAnchor constraintEqualToAnchor:self.layoutMarginsGuide.trailingAnchor],
        [root.topAnchor constraintEqualToAnchor:self.layoutMarginsGuide.topAnchor],
        [root.bottomAnchor constraintEqualToAnchor:self.layoutMarginsGuide.bottomAnchor]
    ]];
    return self;
}

- (void)configureWithModification:(NMLModification *)mod {
    [self.modIconView setModificationIcon:mod.icon];
    self.titleLabel.attributedText = NMLAttributedHTMLString(mod.titleHTML.length ? mod.titleHTML : mod.title,
        [UIFont systemFontOfSize:NMLScaled(25) weight:UIFontWeightMedium], UIColor.labelColor);
    NSString *authorHTML = mod.authorHTML.length ? mod.authorHTML : NMLText(@"Unknown author");
    self.authorLabel.attributedText = NMLAttributedHTMLString(authorHTML,
        [UIFont systemFontOfSize:NMLScaled(16) weight:UIFontWeightRegular], UIColor.secondaryLabelColor);
    NSString *metadataHTML = NMLModificationMetadataHTML(mod);
    self.metadataLabel.attributedText = NMLAttributedHTMLString(metadataHTML,
        [UIFont systemFontOfSize:NMLScaled(13)], UIColor.tertiaryLabelColor);
    self.metadataLabel.hidden = metadataHTML.length == 0;
    NSString *html = mod.modDescriptionHTML.length ? mod.modDescriptionHTML : NMLText(@"No description provided.");
    self.descriptionLabel.attributedText = NMLAttributedHTMLString(html, [UIFont systemFontOfSize:NMLScaled(15)], UIColor.labelColor);
    self.warningLabel.hidden = mod.compatible;
}

@end