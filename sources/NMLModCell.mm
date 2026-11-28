#import "NMLModCell.h"
#import "NMLUIHelpers.h"
#import "NMLLocalization.h"
#import "NMLModManager.h"
#import "NMLModels.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static NMLModification *NMLInstalledMatchForModification(NMLModification *mod) {
    if (!mod.identifier.length) return nil;
    for (NMLModification *item in NMLModManager.sharedManager.modifications) {
        if ([item.identifier isEqualToString:mod.identifier]) return item;
    }
    return nil;
}

static UIFont *NMLRoundedStatFont(CGFloat size) {
    UIFont *base = [UIFont monospacedDigitSystemFontOfSize:size weight:UIFontWeightBold];
    UIFontDescriptor *rounded = [base.fontDescriptor fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded];
    return rounded ? [UIFont fontWithDescriptor:rounded size:size] : base;
}

@interface NMLPillSpec : NSObject
@property(nonatomic, copy, nullable) NSString *symbolName;
@property(nonatomic, copy) NSString *text;
@property(nonatomic, strong, nullable) UIColor *accentColor;
@property(nonatomic) UIFontWeight weight;
@end

@implementation NMLPillSpec
@end

static NMLPillSpec *NMLMakePillSpec(NSString *symbolName, NSString *text, UIColor *accentColor, UIFontWeight weight) {
    NMLPillSpec *spec = [NMLPillSpec new];
    spec.symbolName = symbolName;
    spec.text = text;
    spec.accentColor = accentColor;
    spec.weight = weight;
    return spec;
}

@interface NMLPillView : UIView
@property(nonatomic, strong) UIImageView *iconView;
@property(nonatomic, strong) UILabel *label;
- (void)applySpec:(NMLPillSpec *)spec;
@end

@implementation NMLPillView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.clipsToBounds = YES;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    _iconView = [UIImageView new];
    _iconView.contentMode = UIViewContentModeScaleAspectFit;
    _label = [UILabel new];
    _label.numberOfLines = 1;
    _label.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_iconView];
    [self addSubview:_label];
    return self;
}

- (void)applySpec:(NMLPillSpec *)spec {
    self.layer.cornerRadius = NMLScaled(6);
    UIFont *font = [UIFont monospacedDigitSystemFontOfSize:NMLScaled(11.5) weight:spec.weight];
    self.label.font = font;
    self.label.text = spec.text;
    UIImageSymbolWeight symWeight = spec.weight >= UIFontWeightSemibold
        ? UIImageSymbolWeightSemibold : UIImageSymbolWeightMedium;
    UIImageSymbolConfiguration *symConfig = [UIImageSymbolConfiguration configurationWithPointSize:NMLScaled(11)
        weight:symWeight scale:UIImageSymbolScaleSmall];
    self.iconView.image = spec.symbolName.length
        ? [UIImage systemImageNamed:spec.symbolName withConfiguration:symConfig] : nil;
    self.iconView.hidden = self.iconView.image == nil;
    UIColor *accent = spec.accentColor;
    if (accent) {
        self.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            return [[accent resolvedColorWithTraitCollection:traits] colorWithAlphaComponent:0.14];
        }];
        self.iconView.tintColor = accent;
        self.label.textColor = accent;
    } else {
        self.backgroundColor = UIColor.tertiarySystemFillColor;
        self.iconView.tintColor = UIColor.secondaryLabelColor;
        self.label.textColor = UIColor.secondaryLabelColor;
    }
    [self setNeedsLayout];
}

- (CGSize)sizeThatFits:(CGSize)size {
    CGFloat padX = NMLScaled(6.5);
    CGFloat padY = NMLScaled(3.0);
    CGFloat gap = NMLScaled(3.5);
    CGSize iconSize = self.iconView.image ? [self.iconView sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)] : CGSizeZero;
    CGSize textSize = [self.label sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    CGFloat contentHeight = MAX(ceil(iconSize.height), ceil(textSize.height));
    CGFloat height = ceil(contentHeight + padY * 2.0);
    CGFloat iconPart = self.iconView.image ? (ceil(iconSize.width) + gap) : 0;
    CGFloat width = ceil(padX * 2.0 + iconPart + ceil(textSize.width));
    if (size.width > 0) width = MIN(width, floor(size.width));
    return CGSizeMake(MAX(width, padX * 2.0), height);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat padX = NMLScaled(6.5);
    CGFloat gap = NMLScaled(3.5);
    CGFloat height = CGRectGetHeight(self.bounds);
    CGFloat x = padX;
    if (self.iconView.image) {
        CGSize iconSize = [self.iconView sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
        CGFloat iw = ceil(iconSize.width);
        CGFloat ih = ceil(iconSize.height);
        self.iconView.frame = CGRectMake(x, floor((height - ih) * 0.5), iw, ih);
        x += iw + gap;
    } else {
        self.iconView.frame = CGRectZero;
    }
    CGSize textSize = [self.label sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    CGFloat th = ceil(textSize.height);
    CGFloat availableWidth = MAX(0.0, CGRectGetWidth(self.bounds) - x - padX);
    self.label.frame = CGRectMake(x, floor((height - th) * 0.5), availableWidth, th);
}

@end

@interface NMLPillFlowView ()
@property(nonatomic, strong) NSMutableArray<NMLPillView *> *pillViews;
@property(nonatomic) NSUInteger activeCount;
@property(nonatomic) CGFloat measuredWidth;
- (void)configureWithSpecs:(NSArray<NMLPillSpec *> *)specs;
- (void)updateMeasuredWidth:(CGFloat)width;
@end

@implementation NMLPillFlowView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _pillViews = [NSMutableArray array];
    [self setContentHuggingPriority:UILayoutPriorityRequired - 1 forAxis:UILayoutConstraintAxisVertical];
    [self setContentCompressionResistancePriority:UILayoutPriorityRequired - 1 forAxis:UILayoutConstraintAxisVertical];
    return self;
}

- (void)updateMeasuredWidth:(CGFloat)width {
    if (width > 0 && fabs(width - self.measuredWidth) > 0.5) {
        self.measuredWidth = width;
        [self invalidateIntrinsicContentSize];
    }
}

- (void)configureWithSpecs:(NSArray<NMLPillSpec *> *)specs {
    self.activeCount = specs.count;
    while (self.pillViews.count < specs.count) {
        NMLPillView *pill = [NMLPillView new];
        [self.pillViews addObject:pill];
        [self addSubview:pill];
    }
    for (NSUInteger i = 0; i < self.pillViews.count; i++) {
        NMLPillView *pill = self.pillViews[i];
        if (i < specs.count) {
            pill.hidden = NO;
            [pill applySpec:specs[i]];
        } else {
            pill.hidden = YES;
        }
    }
    self.hidden = specs.count == 0;
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (CGFloat)layoutPillsForWidth:(CGFloat)width apply:(BOOL)apply {
    if (!self.activeCount) return 0;
    CGFloat maxWidth = MAX(width, 60.0);
    CGFloat hSpacing = NMLScaled(5.0);
    CGFloat vSpacing = NMLScaled(5.0);
    CGFloat x = 0;
    CGFloat y = 0;
    CGFloat rowHeight = 0;
    for (NSUInteger i = 0; i < self.activeCount; i++) {
        NMLPillView *pill = self.pillViews[i];
        CGSize pillSize = [pill sizeThatFits:CGSizeMake(maxWidth, CGFLOAT_MAX)];
        if (x > 0 && x + pillSize.width > maxWidth + 0.5) {
            x = 0;
            y += rowHeight + vSpacing;
            rowHeight = 0;
        }
        if (apply) {
            pill.frame = CGRectMake(x, y, pillSize.width, pillSize.height);
        }
        x += pillSize.width + hSpacing;
        rowHeight = MAX(rowHeight, pillSize.height);
    }
    return ceil(y + rowHeight);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    if (width <= 0) return;
    [self layoutPillsForWidth:width apply:YES];
    if (fabs(width - self.measuredWidth) > 0.5) {
        self.measuredWidth = width;
        [self invalidateIntrinsicContentSize];
    }
}

- (CGSize)intrinsicContentSize {
    if (!self.activeCount) return CGSizeMake(UIViewNoIntrinsicMetric, 0);
    CGFloat width = self.measuredWidth > 0
        ? self.measuredWidth
        : (CGRectGetWidth(self.bounds) > 0 ? CGRectGetWidth(self.bounds) : 320.0);
    return CGSizeMake(UIViewNoIntrinsicMetric, [self layoutPillsForWidth:width apply:NO]);
}

- (CGSize)systemLayoutSizeFittingSize:(CGSize)targetSize
        withHorizontalFittingPriority:(UILayoutPriority)horizontalFittingPriority
              verticalFittingPriority:(__unused UILayoutPriority)verticalFittingPriority {
    if (!self.activeCount) return CGSizeZero;
    CGFloat width = (targetSize.width > 0 && horizontalFittingPriority >= UILayoutPriorityDefaultHigh)
        ? targetSize.width
        : (self.measuredWidth > 0 ? self.measuredWidth : 320.0);
    self.measuredWidth = width;
    return CGSizeMake(targetSize.width, [self layoutPillsForWidth:width apply:NO]);
}

@end

static NSArray<NMLPillSpec *> *NMLBuildCellPillSpecs(NMLModification *mod) {
    NSMutableArray<NMLPillSpec *> *specs = [NSMutableArray arrayWithCapacity:4];
    NMLModManager *manager = NMLModManager.sharedManager;
    BOOL isRemote = [mod isKindOfClass:NMLRemoteModification.class];
    BOOL isInstalledOnDisk = !isRemote && mod.directoryURL != nil;
    NMLModification *installedMatch = isInstalledOnDisk ? mod : NMLInstalledMatchForModification(mod);
    NMLRemoteModification *remote = isRemote
        ? (NMLRemoteModification *)mod
        : (mod.identifier.length ? [manager cachedRemoteModificationForIdentifier:mod.identifier] : nil);

    NSString *baseVersion = mod.version.length ? mod.version : @"1.0.0";
    NSString *updateVersion = [manager availableUpdateVersionForModification:mod];
    if (updateVersion.length) {
        NSString *fromVersion = installedMatch.version.length ? installedMatch.version : baseVersion;
        NSString *versionText = [fromVersion isEqualToString:updateVersion]
            ? [@"v" stringByAppendingString:updateVersion]
            : [NSString stringWithFormat:@"v%@ \u2192 %@", fromVersion, updateVersion];
        [specs addObject:NMLMakePillSpec(@"arrow.up.forward.circle.fill", versionText,
            UIColor.systemBlueColor, UIFontWeightSemibold)];
    } else {
        [specs addObject:NMLMakePillSpec(@"tag", [@"v" stringByAppendingString:baseVersion],
            nil, UIFontWeightMedium)];
    }

    if (mod.targetGameVersion > 0) {
        NSString *gvText = [NSString stringWithFormat:@"v%ld", (long)mod.targetGameVersion];
        UIColor *gvAccent = nil;
        UIFontWeight gvWeight = UIFontWeightMedium;
        if (!mod.compatible) {
            gvAccent = UIColor.systemRedColor;
            gvWeight = UIFontWeightSemibold;
        } else if (mod.targetGameVersion != NMLGameVersionCode()) {
            gvAccent = UIColor.systemOrangeColor;
            gvWeight = UIFontWeightSemibold;
        }
        [specs addObject:NMLMakePillSpec(@"gamecontroller", gvText, gvAccent, gvWeight)];
    }

    if (remote.downloads > 0) {
        NSString *downloadsText = NMLFormat(@"%@/wk", NMLCompactCountString(remote.downloads));
        [specs addObject:NMLMakePillSpec(@"arrow.down.circle", downloadsText, nil, UIFontWeightMedium)];
    }

    BOOL useDiskSize = isInstalledOnDisk && mod.installedDiskSize > 0;
    unsigned long long sizeBytes = useDiskSize
        ? mod.installedDiskSize
        : (mod.archiveSize > 0 ? mod.archiveSize : remote.archiveSize);
    if (sizeBytes > 0) {
        NSString *sizeText = [NSByteCountFormatter stringFromByteCount:(long long)sizeBytes
                                                            countStyle:NSByteCountFormatterCountStyleFile];
        [specs addObject:NMLMakePillSpec(useDiskSize ? @"internaldrive" : @"archivebox",
            sizeText, nil, UIFontWeightMedium)];
    }

    return specs;
}

@interface NMLStatColumnSpec : NSObject
@property(nonatomic, copy) NSString *heading;
@property(nonatomic, copy) NSString *value;
@property(nonatomic, copy) NSString *caption;
@property(nonatomic, strong) UIColor *valueColor;
@property(nonatomic, strong) UIColor *captionColor;
@end

@implementation NMLStatColumnSpec
@end

static NMLStatColumnSpec *NMLMakeStatColumnSpec(NSString *heading, NSString *value, NSString *caption,
                                                UIColor *valueColor, UIColor *captionColor) {
    NMLStatColumnSpec *spec = [NMLStatColumnSpec new];
    spec.heading = heading;
    spec.value = value;
    spec.caption = caption;
    spec.valueColor = valueColor ?: UIColor.labelColor;
    spec.captionColor = captionColor ?: UIColor.secondaryLabelColor;
    return spec;
}

@interface NMLStatColumnView : UIView
@property(nonatomic, strong) UILabel *headingLabel;
@property(nonatomic, strong) UILabel *valueLabel;
@property(nonatomic, strong) UILabel *captionLabel;
- (void)applySpec:(NMLStatColumnSpec *)spec;
- (CGSize)naturalSize;
@end

@implementation NMLStatColumnView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _headingLabel = [UILabel new];
    _headingLabel.textAlignment = NSTextAlignmentCenter;
    _headingLabel.numberOfLines = 1;
    _headingLabel.textColor = UIColor.secondaryLabelColor;
    _valueLabel = [UILabel new];
    _valueLabel.textAlignment = NSTextAlignmentCenter;
    _valueLabel.numberOfLines = 1;
    _captionLabel = [UILabel new];
    _captionLabel.textAlignment = NSTextAlignmentCenter;
    _captionLabel.numberOfLines = 1;
    [self addSubview:_headingLabel];
    [self addSubview:_valueLabel];
    [self addSubview:_captionLabel];
    return self;
}

- (void)applySpec:(NMLStatColumnSpec *)spec {
    self.headingLabel.font = [UIFont systemFontOfSize:NMLScaled(10.5) weight:UIFontWeightSemibold];
    self.headingLabel.text = spec.heading;
    self.valueLabel.font = NMLRoundedStatFont(NMLScaled(16));
    self.valueLabel.text = spec.value;
    self.valueLabel.textColor = spec.valueColor;
    self.captionLabel.font = [UIFont systemFontOfSize:NMLScaled(11.5) weight:UIFontWeightRegular];
    self.captionLabel.text = spec.caption;
    self.captionLabel.textColor = spec.captionColor;
    [self setNeedsLayout];
}

- (CGSize)naturalSize {
    CGFloat padX = NMLScaled(10);
    CGFloat padY = NMLScaled(9);
    CGFloat gap1 = NMLScaled(3);
    CGFloat gap2 = NMLScaled(2);
    CGSize hs = [self.headingLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    CGSize vs = [self.valueLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    CGSize cs = [self.captionLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    CGFloat maxTextW = MAX(MAX(ceil(hs.width), ceil(vs.width)), ceil(cs.width));
    CGFloat width = MAX(NMLScaled(72), ceil(maxTextW + padX * 2.0));
    CGFloat height = ceil(padY * 2.0 + ceil(hs.height) + gap1 + ceil(vs.height) + gap2 + ceil(cs.height));
    return CGSizeMake(width, height);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat padX = NMLScaled(6);
    CGFloat padY = NMLScaled(9);
    CGFloat gap1 = NMLScaled(3);
    CGFloat gap2 = NMLScaled(2);
    CGFloat innerW = MAX(0.0, CGRectGetWidth(self.bounds) - padX * 2.0);
    CGSize hs = [self.headingLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    CGSize vs = [self.valueLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    CGSize cs = [self.captionLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    CGFloat hh = ceil(hs.height);
    CGFloat vh = ceil(vs.height);
    CGFloat ch = ceil(cs.height);
    CGFloat y = padY;
    self.headingLabel.frame = CGRectMake(padX, y, innerW, hh);
    y += hh + gap1;
    self.valueLabel.frame = CGRectMake(padX, y, innerW, vh);
    y += vh + gap2;
    self.captionLabel.frame = CGRectMake(padX, y, innerW, ch);
}

@end

@interface NMLModStatsStripView ()
@property(nonatomic, strong) UIView *topBorder;
@property(nonatomic, strong) UIView *bottomBorder;
@property(nonatomic, strong) UIScrollView *scrollView;
@property(nonatomic, strong) NSMutableArray<NMLStatColumnView *> *columnViews;
@property(nonatomic, strong) NSMutableArray<UIView *> *dividerViews;
@property(nonatomic) NSUInteger activeColumnCount;
- (void)configureWithSpecs:(NSArray<NMLStatColumnSpec *> *)specs;
@end

@implementation NMLModStatsStripView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _scrollView = [UIScrollView new];
    _scrollView.showsHorizontalScrollIndicator = NO;
    _scrollView.showsVerticalScrollIndicator = NO;
    _scrollView.alwaysBounceHorizontal = NO;
    _topBorder = [UIView new];
    _topBorder.backgroundColor = UIColor.separatorColor;
    _bottomBorder = [UIView new];
    _bottomBorder.backgroundColor = UIColor.separatorColor;
    _columnViews = [NSMutableArray array];
    _dividerViews = [NSMutableArray array];
    [self addSubview:_scrollView];
    [self addSubview:_topBorder];
    [self addSubview:_bottomBorder];
    [self setContentHuggingPriority:UILayoutPriorityRequired - 1 forAxis:UILayoutConstraintAxisVertical];
    [self setContentCompressionResistancePriority:UILayoutPriorityRequired - 1 forAxis:UILayoutConstraintAxisVertical];
    return self;
}

- (void)configureWithSpecs:(NSArray<NMLStatColumnSpec *> *)specs {
    self.activeColumnCount = specs.count;
    while (self.columnViews.count < specs.count) {
        NMLStatColumnView *col = [NMLStatColumnView new];
        [self.columnViews addObject:col];
        [self.scrollView addSubview:col];
    }
    NSUInteger neededDividers = specs.count > 1 ? specs.count - 1 : 0;
    while (self.dividerViews.count < neededDividers) {
        UIView *div = [UIView new];
        div.backgroundColor = UIColor.separatorColor;
        [self.dividerViews addObject:div];
        [self.scrollView addSubview:div];
    }
    for (NSUInteger i = 0; i < self.columnViews.count; i++) {
        NMLStatColumnView *col = self.columnViews[i];
        if (i < specs.count) {
            col.hidden = NO;
            [col applySpec:specs[i]];
        } else {
            col.hidden = YES;
        }
    }
    for (NSUInteger i = 0; i < self.dividerViews.count; i++) {
        self.dividerViews[i].hidden = i >= neededDividers;
    }
    self.hidden = specs.count == 0;
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (CGFloat)stripHeight {
    CGFloat height = 0;
    for (NSUInteger i = 0; i < self.activeColumnCount; i++) {
        height = MAX(height, [self.columnViews[i] naturalSize].height);
    }
    return ceil(height);
}

- (CGSize)intrinsicContentSize {
    return CGSizeMake(UIViewNoIntrinsicMetric, [self stripHeight]);
}

- (CGSize)systemLayoutSizeFittingSize:(CGSize)targetSize
        withHorizontalFittingPriority:(__unused UILayoutPriority)horizontalFittingPriority
              verticalFittingPriority:(__unused UILayoutPriority)verticalFittingPriority {
    return CGSizeMake(targetSize.width, [self stripHeight]);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    CGFloat hairline = 1.0 / MAX(UIScreen.mainScreen.scale, 1.0);
    self.topBorder.frame = CGRectMake(0, 0, width, hairline);
    self.bottomBorder.frame = CGRectMake(0, MAX(0.0, height - hairline), width, hairline);
    self.scrollView.frame = self.bounds;
    if (!self.activeColumnCount || width <= 0) {
        self.scrollView.contentSize = CGSizeZero;
        return;
    }

    NSUInteger count = self.activeColumnCount;
    NSMutableArray<NSNumber *> *naturalWidths = [NSMutableArray arrayWithCapacity:count];
    CGFloat totalNatural = (count > 1 ? (CGFloat)(count - 1) * hairline : 0.0);
    CGFloat maxNaturalCol = 0;
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat cw = [self.columnViews[i] naturalSize].width;
        [naturalWidths addObject:@(cw)];
        totalNatural += cw;
        maxNaturalCol = MAX(maxNaturalCol, cw);
    }

    BOOL fits = totalNatural <= width + 0.5;
    CGFloat equalColWidth = (width - (count > 1 ? (CGFloat)(count - 1) * hairline : 0.0)) / (CGFloat)count;
    BOOL useUniformEqualWidth = fits && maxNaturalCol <= equalColWidth + 0.5;
    CGFloat extraPerCol = fits ? ((width - totalNatural) / (CGFloat)count) : 0.0;

    CGFloat x = 0;
    CGFloat dividerHeight = MAX(NMLScaled(24), height - NMLScaled(22));
    CGFloat dividerY = floor((height - dividerHeight) * 0.5);
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat cw = useUniformEqualWidth
            ? equalColWidth
            : (fits ? (naturalWidths[i].doubleValue + extraPerCol) : naturalWidths[i].doubleValue);
        if (fits && i + 1 == count) {
            cw = MAX(0.0, width - x);
        }
        self.columnViews[i].frame = CGRectMake(x, 0, cw, height);
        x += cw;
        if (i + 1 < count) {
            self.dividerViews[i].frame = CGRectMake(x, dividerY, hairline, dividerHeight);
            x += hairline;
        }
    }
    self.scrollView.contentSize = CGSizeMake(fits ? width : ceil(x), height);
}

@end

static NSArray<NMLStatColumnSpec *> *NMLBuildStatColumnSpecs(NMLModification *mod, BOOL installed) {
    NSMutableArray<NMLStatColumnSpec *> *specs = [NSMutableArray arrayWithCapacity:4];
    NMLModManager *manager = NMLModManager.sharedManager;
    BOOL isRemote = [mod isKindOfClass:NMLRemoteModification.class];
    NMLModification *installedMatch = installed ? mod : NMLInstalledMatchForModification(mod);
    NMLRemoteModification *remote = isRemote
        ? (NMLRemoteModification *)mod
        : (mod.identifier.length ? [manager cachedRemoteModificationForIdentifier:mod.identifier] : nil);

    NSString *baseVersion = mod.version.length ? mod.version : @"1.0.0";
    NSString *updateVersion = [manager availableUpdateVersionForModification:mod];
    if (updateVersion.length) {
        NSString *fromVersion = installedMatch.version.length ? installedMatch.version : baseVersion;
        NSString *verValue = [fromVersion isEqualToString:updateVersion]
            ? updateVersion
            : [NSString stringWithFormat:@"%@ \u2192 %@", fromVersion, updateVersion];
        [specs addObject:NMLMakeStatColumnSpec(NMLText(@"VERSION"), verValue, NMLText(@"update"),
            UIColor.systemBlueColor, UIColor.systemBlueColor)];
    } else {
        NSString *verCaption = installed
            ? NMLText(@"installed")
            : (isRemote ? NMLText(@"latest") : NMLText(@"archive"));
        [specs addObject:NMLMakeStatColumnSpec(NMLText(@"VERSION"), baseVersion, verCaption,
            UIColor.labelColor, UIColor.secondaryLabelColor)];
    }

    NSString *clientValue = mod.targetGameVersion > 0
        ? [NSString stringWithFormat:@"v%ld", (long)mod.targetGameVersion]
        : NMLText(@"Any");
    NSString *clientCaption = !mod.compatible ? NMLText(@"outdated") : NMLText(@"compatible");
    UIColor *clientValueColor = !mod.compatible
        ? UIColor.systemRedColor
        : (mod.targetGameVersion > 0 && mod.targetGameVersion != NMLGameVersionCode()
            ? UIColor.systemOrangeColor : UIColor.labelColor);
    UIColor *clientCaptionColor = !mod.compatible ? UIColor.systemRedColor : UIColor.secondaryLabelColor;
    [specs addObject:NMLMakeStatColumnSpec(NMLText(@"CLIENT"), clientValue, clientCaption,
        clientValueColor, clientCaptionColor)];

    if (remote.downloads > 0) {
        [specs addObject:NMLMakeStatColumnSpec(NMLText(@"DOWNLOADS"),
            NMLExactDecimalCountString(remote.downloads), NMLText(@"per week"),
            UIColor.labelColor, UIColor.secondaryLabelColor)];
    }

    BOOL useDiskSize = installed && mod.installedDiskSize > 0;
    unsigned long long sizeBytes = useDiskSize
        ? mod.installedDiskSize
        : (mod.archiveSize > 0 ? mod.archiveSize : remote.archiveSize);
    if (sizeBytes > 0) {
        NSString *sizeValue = [NSByteCountFormatter stringFromByteCount:(long long)sizeBytes
                                                             countStyle:NSByteCountFormatterCountStyleFile];
        NSString *sizeCaption = useDiskSize ? NMLText(@"on disk") : NMLText(@"archive");
        [specs addObject:NMLMakeStatColumnSpec(NMLText(@"SIZE"), sizeValue, sizeCaption,
            UIColor.labelColor, UIColor.secondaryLabelColor)];
    }

    return specs;
}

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
    UIImage *resolved = image ?: NMLPlaceholderIcon();
    BOOL isTemplate = resolved.renderingMode == UIImageRenderingModeAlwaysTemplate;
    self.imageView.image = resolved;
    self.imageView.contentMode = (resolved && !isTemplate) ? UIViewContentModeScaleToFill : UIViewContentModeCenter;
    self.backgroundColor = (resolved && !isTemplate) ? UIColor.clearColor : UIColor.secondarySystemBackgroundColor;
    self.layer.borderWidth = (resolved && !isTemplate) ? 0 : 1.0 / UIScreen.mainScreen.scale;
    self.layer.borderColor = (resolved && !isTemplate) ? UIColor.clearColor.CGColor : UIColor.separatorColor.CGColor;
    [self setNeedsLayout];
}

@end

@implementation NMLModificationToggle
@end

@implementation NMLFeatureToggle
@end

static CGFloat NMLCachedNormalToggleRightMargin = 0.0;

@interface NMLModCell ()
@property(nonatomic, strong) UIStackView *textStack;
@property(nonatomic, strong) NSLayoutConstraint *textTrailingConstraint;
@property(nonatomic) CGFloat normalTextRightMargin;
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
    _pillsView = [NMLPillFlowView new];
    _summaryLabel = [UILabel new];
    _summaryLabel.font = [UIFont systemFontOfSize:NMLScaled(14)];
    _summaryLabel.textColor = UIColor.secondaryLabelColor;
    _summaryLabel.numberOfLines = 2;
    _summaryLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _summaryLabel.userInteractionEnabled = YES;
    UITapGestureRecognizer *summaryTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(summaryTapped)];
    [_summaryLabel addGestureRecognizer:summaryTap];

    _textStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _authorLabel, _pillsView, _summaryLabel]];
    _textStack.translatesAutoresizingMaskIntoConstraints = NO;
    _textStack.axis = UILayoutConstraintAxisVertical;
    _textStack.spacing = 2;
    [_textStack setCustomSpacing:NMLScaled(5) afterView:_authorLabel];
    [_textStack setCustomSpacing:NMLScaled(5) afterView:_pillsView];
    [self.contentView addSubview:_modIconView];
    [self.contentView addSubview:_textStack];
    _iconWidthConstraint = [_modIconView.widthAnchor constraintEqualToConstant:NMLScaled(64)];
    _iconHeightConstraint = [_modIconView.heightAnchor constraintEqualToConstant:NMLScaled(64)];
    _textTrailingConstraint = [_textStack.trailingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.trailingAnchor];
    NSLayoutConstraint *iconTop = [_modIconView.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.layoutMarginsGuide.topAnchor];
    NSLayoutConstraint *iconBottom = [_modIconView.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.layoutMarginsGuide.bottomAnchor];
    NSLayoutConstraint *bottom = [_textStack.bottomAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.bottomAnchor];
    iconTop.priority = UILayoutPriorityRequired - 1;
    iconBottom.priority = UILayoutPriorityRequired - 1;
    bottom.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [_modIconView.leadingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.leadingAnchor],
        iconTop,
        iconBottom,
        [_modIconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        _iconWidthConstraint,
        _iconHeightConstraint,
        [_textStack.leadingAnchor constraintEqualToAnchor:_modIconView.trailingAnchor constant:12],
        _textTrailingConstraint,
        [_textStack.topAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.topAnchor],
        bottom
    ]];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat cellWidth = CGRectGetWidth(self.bounds);
    if (cellWidth <= 0.0) return;
    CGFloat layoutMaxX = CGRectGetMinX(self.contentView.frame) + CGRectGetMaxX(self.contentView.layoutMarginsGuide.layoutFrame);
    CGFloat currentMargin = MAX(0.0, cellWidth - layoutMaxX);
    CGFloat desiredConstant = 0.0;
    if ([self.accessoryView isKindOfClass:NMLModificationToggle.class]) {
        if (!self.editing) {
            if (currentMargin > 0.0) {
                self.normalTextRightMargin = currentMargin;
                NMLCachedNormalToggleRightMargin = currentMargin;
            }
        } else {
            CGFloat targetMargin = self.normalTextRightMargin > 0.0
                ? self.normalTextRightMargin
                : (NMLCachedNormalToggleRightMargin > 0.0 ? NMLCachedNormalToggleRightMargin : 83.0);
            desiredConstant = -MAX(0.0, targetMargin - currentMargin);
        }
    }
    if (fabs(self.textTrailingConstraint.constant - desiredConstant) > 0.1) {
        self.textTrailingConstraint.constant = desiredConstant;
        [self.contentView setNeedsLayout];
        [self.contentView layoutIfNeeded];
    }
    CGFloat stackWidth = CGRectGetWidth(self.textStack.bounds);
    if (stackWidth > 0.0) {
        [self.pillsView updateMeasuredWidth:stackWidth];
    }
}

- (CGSize)systemLayoutSizeFittingSize:(CGSize)targetSize
        withHorizontalFittingPriority:(UILayoutPriority)horizontalFittingPriority
              verticalFittingPriority:(UILayoutPriority)verticalFittingPriority {
    if (targetSize.width > 0 && fabs(CGRectGetWidth(self.bounds) - targetSize.width) > 0.5) {
        CGRect bounds = self.bounds;
        bounds.size.width = targetSize.width;
        self.bounds = bounds;
    }
    [self setNeedsLayout];
    [self layoutIfNeeded];
    CGFloat stackWidth = CGRectGetWidth(self.textStack.bounds);
    if (stackWidth > 0) {
        [self.pillsView updateMeasuredWidth:stackWidth];
    }
    return [super systemLayoutSizeFittingSize:targetSize
                withHorizontalFittingPriority:horizontalFittingPriority
                      verticalFittingPriority:verticalFittingPriority];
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
    self.editingAccessoryView = nil;
    self.editingAccessoryType = UITableViewCellAccessoryNone;
    self.showsReorderControl = NO;
    self.selectionStyle = UITableViewCellSelectionStyleDefault;
    self.textTrailingConstraint.constant = 0.0;
    self.onToggleExpansion = nil;
    self.summaryLabel.numberOfLines = 2;
    self.summaryLabel.lineBreakMode = NSLineBreakByTruncatingTail;
}

- (void)configureWithModification:(NMLModification *)mod isExpanded:(BOOL)isExpanded {
    self.representedModification = mod;
    self.isExpanded = isExpanded;
    UIFont *titleFont = [UIFont systemFontOfSize:NMLScaled(19) weight:UIFontWeightRegular];
    UIFont *authorFont = [UIFont systemFontOfSize:NMLScaled(14) weight:UIFontWeightRegular];
    UIFont *summaryFont = [UIFont systemFontOfSize:NMLScaled(14)];
    self.titleLabel.font = titleFont;
    self.authorLabel.font = authorFont;
    self.summaryLabel.font = summaryFont;
    [self.textStack setCustomSpacing:NMLScaled(5) afterView:self.authorLabel];
    [self.textStack setCustomSpacing:NMLScaled(5) afterView:self.pillsView];
    self.iconWidthConstraint.constant = NMLScaled(64);
    self.iconHeightConstraint.constant = NMLScaled(64);
    [self.modIconView setModificationIcon:mod.icon];
    self.titleLabel.attributedText = NMLAttributedHTMLString(mod.titleHTML.length ? mod.titleHTML : mod.title,
        titleFont, UIColor.labelColor);
    NSString *authorHTML = mod.authorHTML.length ? mod.authorHTML : NMLText(@"Unknown author");
    self.authorLabel.attributedText = NMLAttributedHTMLString(authorHTML, authorFont, UIColor.secondaryLabelColor);
    [self.pillsView configureWithSpecs:NMLBuildCellPillSpecs(mod)];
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

@interface NMLModHeaderView ()
@property(nonatomic, strong) NSLayoutConstraint *iconWidthConstraint;
@property(nonatomic, strong) NSLayoutConstraint *iconHeightConstraint;
@end

@implementation NMLModHeaderView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.layoutMargins = UIEdgeInsetsMake(NMLScaled(18), NMLScaled(20), NMLScaled(18), NMLScaled(20));
    _modIconView = [NMLModIconView new];
    _iconWidthConstraint = [_modIconView.widthAnchor constraintEqualToConstant:NMLScaled(92)];
    _iconHeightConstraint = [_modIconView.heightAnchor constraintEqualToConstant:NMLScaled(92)];
    _iconWidthConstraint.active = YES;
    _iconHeightConstraint.active = YES;
    _titleLabel = [UILabel new];
    _titleLabel.font = [UIFont systemFontOfSize:NMLScaled(25) weight:UIFontWeightMedium];
    _titleLabel.numberOfLines = 2;
    _authorLabel = NMLHTMLTextView();
    _authorLabel.font = [UIFont systemFontOfSize:NMLScaled(16) weight:UIFontWeightRegular];
    _authorLabel.textColor = UIColor.secondaryLabelColor;
    _statsStripView = [NMLModStatsStripView new];
    _descriptionLabel = NMLHTMLTextView();
    _descriptionLabel.font = [UIFont systemFontOfSize:NMLScaled(15)];
    _descriptionLabel.textColor = UIColor.labelColor;
    _warningLabel = [UILabel new];
    _warningLabel.font = [UIFont systemFontOfSize:NMLScaled(14) weight:UIFontWeightSemibold];
    _warningLabel.textColor = UIColor.systemRedColor;
    _warningLabel.numberOfLines = 0;
    _warningLabel.text = NMLText(@"This modification targets an older game version and may not work correctly.");

    UIStackView *info = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _authorLabel]];
    info.axis = UILayoutConstraintAxisVertical;
    info.spacing = 4;
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[_modIconView, info]];
    top.axis = UILayoutConstraintAxisHorizontal;
    top.alignment = UIStackViewAlignmentCenter;
    top.spacing = 14;
    UIStackView *root = [[UIStackView alloc] initWithArrangedSubviews:@[top, _statsStripView, _descriptionLabel, _warningLabel]];
    root.translatesAutoresizingMaskIntoConstraints = NO;
    root.axis = UILayoutConstraintAxisVertical;
    root.spacing = 12;
    [self addSubview:root];
    NSLayoutConstraint *trailing = [root.trailingAnchor constraintEqualToAnchor:self.layoutMarginsGuide.trailingAnchor];
    NSLayoutConstraint *bottom = [root.bottomAnchor constraintEqualToAnchor:self.layoutMarginsGuide.bottomAnchor];
    trailing.priority = UILayoutPriorityRequired - 1;
    bottom.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [root.leadingAnchor constraintEqualToAnchor:self.layoutMarginsGuide.leadingAnchor],
        trailing,
        [root.topAnchor constraintEqualToAnchor:self.layoutMarginsGuide.topAnchor],
        bottom
    ]];
    return self;
}

- (void)refreshStatsWithModification:(NMLModification *)mod installed:(BOOL)installed {
    [self.statsStripView configureWithSpecs:NMLBuildStatColumnSpecs(mod, installed)];
}

- (void)configureWithModification:(NMLModification *)mod installed:(BOOL)installed {
    self.layoutMargins = UIEdgeInsetsMake(NMLScaled(18), NMLScaled(20), NMLScaled(18), NMLScaled(20));
    self.iconWidthConstraint.constant = NMLScaled(92);
    self.iconHeightConstraint.constant = NMLScaled(92);
    [self.modIconView setModificationIcon:mod.icon];
    UIFont *titleFont = [UIFont systemFontOfSize:NMLScaled(25) weight:UIFontWeightMedium];
    UIFont *authorFont = [UIFont systemFontOfSize:NMLScaled(16) weight:UIFontWeightRegular];
    UIFont *descriptionFont = [UIFont systemFontOfSize:NMLScaled(15)];
    self.titleLabel.font = titleFont;
    self.authorLabel.font = authorFont;
    self.descriptionLabel.font = descriptionFont;
    self.warningLabel.font = [UIFont systemFontOfSize:NMLScaled(14) weight:UIFontWeightSemibold];
    self.warningLabel.text = NMLText(@"This modification targets an older game version and may not work correctly.");
    self.titleLabel.attributedText = NMLAttributedHTMLString(mod.titleHTML.length ? mod.titleHTML : mod.title,
        titleFont, UIColor.labelColor);
    NSString *authorHTML = mod.authorHTML.length ? mod.authorHTML : NMLText(@"Unknown author");
    self.authorLabel.attributedText = NMLAttributedHTMLString(authorHTML, authorFont, UIColor.secondaryLabelColor);
    [self refreshStatsWithModification:mod installed:installed];
    NSString *html = mod.modDescriptionHTML.length ? mod.modDescriptionHTML : NMLText(@"No description provided.");
    self.descriptionLabel.attributedText = NMLAttributedHTMLString(html, descriptionFont, UIColor.labelColor);
    self.warningLabel.hidden = mod.compatible;
}

- (void)configureWithModification:(NMLModification *)mod {
    BOOL installed = ![mod isKindOfClass:NMLRemoteModification.class] && mod.directoryURL != nil;
    [self configureWithModification:mod installed:installed];
}

@end
