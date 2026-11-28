//
// HTML conversion behavior is based on Android Open Source Project Html.java.
// Copyright (C) 2007 The Android Open Source Project
// Licensed under the Apache License, Version 2.0.
//

#import "NMLHTMLRenderer.h"

#import <libxml/HTMLparser.h>
#import <libxml/tree.h>
#import <limits.h>
#import <math.h>

static const CGFloat kHeadingScales[] = {1.5, 1.4, 1.3, 1.2, 1.1, 1.0};

@interface NMLHTMLStyle : NSObject <NSCopying>
@property(nonatomic, strong) UIFont *font;
@property(nonatomic, strong) UIColor *foregroundColor;
@property(nonatomic, strong, nullable) UIColor *backgroundColor;
@property(nonatomic, copy, nullable) NSString *link;
@property(nonatomic) BOOL bold;
@property(nonatomic) BOOL italic;
@property(nonatomic) BOOL monospace;
@property(nonatomic) BOOL underline;
@property(nonatomic) BOOL strikethrough;
@property(nonatomic) BOOL superscript;
@property(nonatomic) BOOL subscript;
@property(nonatomic) CGFloat scale;
@property(nonatomic) NSTextAlignment alignment;
@property(nonatomic) NSUInteger listDepth;
@property(nonatomic) NSUInteger quoteDepth;
@end

@implementation NMLHTMLStyle

- (id)copyWithZone:(NSZone *)zone {
    NMLHTMLStyle *copy = [[[self class] allocWithZone:zone] init];
    copy.font = self.font;
    copy.foregroundColor = self.foregroundColor;
    copy.backgroundColor = self.backgroundColor;
    copy.link = self.link;
    copy.bold = self.bold;
    copy.italic = self.italic;
    copy.monospace = self.monospace;
    copy.underline = self.underline;
    copy.strikethrough = self.strikethrough;
    copy.superscript = self.superscript;
    copy.subscript = self.subscript;
    copy.scale = self.scale;
    copy.alignment = self.alignment;
    copy.listDepth = self.listDepth;
    copy.quoteDepth = self.quoteDepth;
    return copy;
}

@end

static NSString *NodeAttribute(xmlNodePtr node, const char *name) {
    xmlChar *rawValue = xmlGetProp(node, BAD_CAST name);
    if (!rawValue) return nil;
    NSString *value = [NSString stringWithUTF8String:reinterpret_cast<const char *>(rawValue)];
    xmlFree(rawValue);
    return value;
}

static NSDictionary<NSString *, NSString *> *CSSDeclarations(NSString *style) {
    if (!style.length) return @{};

    NSMutableDictionary<NSString *, NSString *> *declarations = [NSMutableDictionary dictionary];
    for (NSString *declaration in [style componentsSeparatedByString:@";"]) {
        NSRange colon = [declaration rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSString *name = [[declaration substringToIndex:colon.location]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
        NSString *value = [[[declaration substringFromIndex:colon.location + 1]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
            componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].firstObject;
        if (name.length && value.length) declarations[name] = value;
    }
    return declarations;
}

static UIColor *HTMLColor(NSString *rawValue) {
    NSString *value = [rawValue stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    if (!value.length) return nil;

    static NSDictionary<NSString *, UIColor *> *colors;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        colors = @{
            @"aqua": [UIColor colorWithRed:0 green:1 blue:1 alpha:1],
            @"black": UIColor.blackColor,
            @"blue": UIColor.blueColor,
            @"cyan": UIColor.cyanColor,
            @"darkgray": [UIColor colorWithWhite:0.663 alpha:1],
            @"darkgrey": [UIColor colorWithWhite:0.663 alpha:1],
            @"fuchsia": [UIColor colorWithRed:1 green:0 blue:1 alpha:1],
            @"gray": [UIColor colorWithWhite:0.502 alpha:1],
            @"green": [UIColor colorWithRed:0 green:0.502 blue:0 alpha:1],
            @"grey": [UIColor colorWithWhite:0.502 alpha:1],
            @"lightgray": [UIColor colorWithWhite:0.827 alpha:1],
            @"lightgrey": [UIColor colorWithWhite:0.827 alpha:1],
            @"lime": [UIColor colorWithRed:0 green:1 blue:0 alpha:1],
            @"magenta": UIColor.magentaColor,
            @"maroon": [UIColor colorWithRed:0.502 green:0 blue:0 alpha:1],
            @"navy": [UIColor colorWithRed:0 green:0 blue:0.502 alpha:1],
            @"olive": [UIColor colorWithRed:0.502 green:0.502 blue:0 alpha:1],
            @"orange": UIColor.orangeColor,
            @"purple": [UIColor colorWithRed:0.502 green:0 blue:0.502 alpha:1],
            @"red": UIColor.redColor,
            @"silver": [UIColor colorWithWhite:0.753 alpha:1],
            @"teal": [UIColor colorWithRed:0 green:0.502 blue:0.502 alpha:1],
            @"white": UIColor.whiteColor,
            @"yellow": UIColor.yellowColor
        };
    });

    UIColor *namedColor = colors[value];
    if (namedColor) return namedColor;

    NSString *hex = [value hasPrefix:@"#"] ? [value substringFromIndex:1] : value;
    if (hex.length == 3 || hex.length == 4) {
        NSMutableString *expanded = [NSMutableString stringWithCapacity:hex.length * 2];
        for (NSUInteger index = 0; index < hex.length; index++) {
            unichar character = [hex characterAtIndex:index];
            [expanded appendFormat:@"%C%C", character, character];
        }
        hex = expanded;
    }
    if (hex.length != 6 && hex.length != 8) return nil;

    unsigned long long argb = 0;
    NSScanner *scanner = [NSScanner scannerWithString:hex];
    if (![scanner scanHexLongLong:&argb] || !scanner.isAtEnd) return nil;
    CGFloat alpha = hex.length == 8 ? ((argb >> 24) & 0xff) / 255.0 : 1.0;
    return [UIColor colorWithRed:((argb >> 16) & 0xff) / 255.0
                           green:((argb >> 8) & 0xff) / 255.0
                            blue:(argb & 0xff) / 255.0
                           alpha:alpha];
}

static NSURL *SafeLinkURL(NSString *rawLink) {
    NSString *trimmed = [rawLink stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) return nil;
    NSURL *url = [NSURL URLWithString:trimmed];
    if (!url) {
        static NSCharacterSet *allowed;
        static NSRegularExpression *barePercent;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            NSMutableCharacterSet *set = [NSCharacterSet.URLFragmentAllowedCharacterSet mutableCopy];
            [set addCharactersInString:@"#%"];
            allowed = [set copy];
            barePercent = [NSRegularExpression regularExpressionWithPattern:@"%(?![0-9a-fA-F]{2})" options:0 error:nil];
        });
        NSString *cleanPercent = [barePercent stringByReplacingMatchesInString:trimmed options:0
            range:NSMakeRange(0, trimmed.length) withTemplate:@"%25"];
        NSString *encoded = [cleanPercent stringByAddingPercentEncodingWithAllowedCharacters:allowed];
        if (encoded.length) url = [NSURL URLWithString:encoded];
    }
    NSString *scheme = url.scheme.lowercaseString;
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
        return url.host.length ? url : nil;
    }
    if ([scheme isEqualToString:@"mailto"]) {
        return url.resourceSpecifier.length ? url : nil;
    }
    return nil;
}

static UIFont *RenderedFont(NMLHTMLStyle *style) {
    CGFloat size = style.font.pointSize * style.scale;
    UIFont *font = style.monospace
        ? [UIFont monospacedSystemFontOfSize:size weight:UIFontWeightRegular]
        : [style.font fontWithSize:size];
    UIFontDescriptorSymbolicTraits traits = font.fontDescriptor.symbolicTraits;
    if (style.bold) traits |= UIFontDescriptorTraitBold;
    if (style.italic) traits |= UIFontDescriptorTraitItalic;
    UIFontDescriptor *descriptor = [font.fontDescriptor fontDescriptorWithSymbolicTraits:traits];
    return descriptor ? [UIFont fontWithDescriptor:descriptor size:size] : font;
}

static NSMutableParagraphStyle *ParagraphStyle(NMLHTMLStyle *style) {
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.alignment = style.alignment;
    CGFloat unit = style.font.pointSize * 1.25;
    paragraph.firstLineHeadIndent = unit * (style.listDepth + style.quoteDepth);
    paragraph.headIndent = paragraph.firstLineHeadIndent + (style.listDepth ? unit : 0);
    paragraph.tailIndent = style.quoteDepth ? -unit * style.quoteDepth : 0;
    return paragraph;
}

static NSDictionary<NSAttributedStringKey, id> *TextAttributes(NMLHTMLStyle *style) {
    NSMutableDictionary<NSAttributedStringKey, id> *attributes = [@{
        NSFontAttributeName: RenderedFont(style),
        NSForegroundColorAttributeName: style.foregroundColor,
        NSParagraphStyleAttributeName: ParagraphStyle(style)
    } mutableCopy];
    if (style.backgroundColor) attributes[NSBackgroundColorAttributeName] = style.backgroundColor;
    if (style.underline) attributes[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
    if (style.strikethrough) attributes[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
    if (style.superscript || style.subscript) {
        attributes[NSBaselineOffsetAttributeName] = @((style.superscript ? 0.35 : -0.15) * style.font.pointSize);
        UIFont *font = attributes[NSFontAttributeName];
        attributes[NSFontAttributeName] = [font fontWithSize:font.pointSize * 0.7];
    }
    if (style.link.length) {
        NSURL *url = SafeLinkURL(style.link);
        if (url) attributes[NSLinkAttributeName] = url;
    }
    return attributes;
}

static void AppendText(NSMutableAttributedString *output, NSString *text, NMLHTMLStyle *style) {
    if (!text.length) return;
    [output appendAttributedString:[[NSAttributedString alloc]
        initWithString:text attributes:TextAttributes(style)]];
}

static NSString *CollapseHTMLWhitespace(NSString *text, unichar previousCharacter) {
    NSMutableString *result = [NSMutableString stringWithCapacity:text.length];
    for (NSUInteger index = 0; index < text.length; index++) {
        unichar character = [text characterAtIndex:index];
        if (character == ' ' || character == '\n' || character == '\r' || character == '\t' || character == '\f') {
            unichar previous = result.length ? [result characterAtIndex:result.length - 1] : previousCharacter;
            if (previous != ' ' && previous != '\n') [result appendString:@" "];
        } else {
            CFStringAppendCharacters((__bridge CFMutableStringRef)result, &character, 1);
        }
    }
    return result;
}

static void EnsureNewlines(NSMutableAttributedString *output, NSUInteger count, NMLHTMLStyle *style) {
    if (!output.length) return;
    NSUInteger existing = 0;
    NSString *string = output.string;
    for (NSInteger index = string.length - 1; index >= 0 && [string characterAtIndex:index] == '\n'; index--) {
        existing++;
    }
    if (existing < count) AppendText(output, [@"\n\n" substringToIndex:count - existing], style);
}

static BOOL IsHeading(NSString *tag, NSUInteger *level) {
    if (tag.length != 2 || [tag characterAtIndex:0] != 'h') return NO;
    unichar value = [tag characterAtIndex:1];
    if (value < '1' || value > '6') return NO;
    if (level) *level = value - '1';
    return YES;
}

static BOOL IsBlockTag(NSString *tag) {
    static NSSet<NSString *> *tags;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        tags = [NSSet setWithArray:@[@"p", @"ul", @"li", @"div", @"blockquote"]];
    });
    return [tags containsObject:tag] || IsHeading(tag, nullptr);
}

static void ApplyBlockStyle(NMLHTMLStyle *style, xmlNodePtr node) {
    NSString *alignment = CSSDeclarations(NodeAttribute(node, "style"))[@"text-align"].lowercaseString;
    if ([alignment isEqualToString:@"center"]) style.alignment = NSTextAlignmentCenter;
    else if ([alignment isEqualToString:@"end"] || [alignment isEqualToString:@"right"]) {
        style.alignment = NSTextAlignmentRight;
    } else if ([alignment isEqualToString:@"start"] || [alignment isEqualToString:@"left"]) {
        style.alignment = NSTextAlignmentLeft;
    }
}

static void ApplyCSSStyle(NMLHTMLStyle *style, xmlNodePtr node) {
    NSDictionary<NSString *, NSString *> *css = CSSDeclarations(NodeAttribute(node, "style"));
    UIColor *foreground = HTMLColor(css[@"color"]);
    UIColor *background = HTMLColor(css[@"background-color"] ?: css[@"background"]);
    if (foreground) style.foregroundColor = foreground;
    if (background) style.backgroundColor = background;
    if ([css[@"text-decoration"].lowercaseString isEqualToString:@"line-through"]) {
        style.strikethrough = YES;
    }
}

static UIFont *FontForHTMLFace(NSString *face, CGFloat size) {
    NSString *name = [face stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    if ([name isEqualToString:@"monospace"] || [name isEqualToString:@"monaco"] ||
        [name isEqualToString:@"courier"]) {
        return [UIFont monospacedSystemFontOfSize:size weight:UIFontWeightRegular];
    }
    if ([name isEqualToString:@"sans"] || [name isEqualToString:@"sans-serif"]) {
        return [UIFont systemFontOfSize:size];
    }
    if ([name isEqualToString:@"serif"]) {
        return [UIFont fontWithName:@"TimesNewRomanPSMT" size:size];
    }
    return face.length ? [UIFont fontWithName:face size:size] : nil;
}

static NMLHTMLStyle *StyleForElement(NMLHTMLStyle *parent, NSString *tag, xmlNodePtr node) {
    NMLHTMLStyle *style = [parent copy];
    if ([tag isEqualToString:@"strong"] || [tag isEqualToString:@"b"]) style.bold = YES;
    else if ([tag isEqualToString:@"em"] || [tag isEqualToString:@"cite"] ||
             [tag isEqualToString:@"dfn"] || [tag isEqualToString:@"i"]) style.italic = YES;
    else if ([tag isEqualToString:@"big"]) style.scale *= 1.25;
    else if ([tag isEqualToString:@"small"]) style.scale *= 0.8;
    else if ([tag isEqualToString:@"tt"] || [tag isEqualToString:@"code"]) style.monospace = YES;
    else if ([tag isEqualToString:@"u"]) style.underline = YES;
    else if ([tag isEqualToString:@"del"] || [tag isEqualToString:@"s"] ||
             [tag isEqualToString:@"strike"]) style.strikethrough = YES;
    else if ([tag isEqualToString:@"sup"]) style.superscript = YES;
    else if ([tag isEqualToString:@"sub"]) style.subscript = YES;
    else if ([tag isEqualToString:@"blockquote"]) style.quoteDepth++;
    else if ([tag isEqualToString:@"li"]) style.listDepth++;
    else if ([tag isEqualToString:@"a"]) style.link = NodeAttribute(node, "href");
    else if ([tag isEqualToString:@"font"]) {
        UIColor *color = HTMLColor(NodeAttribute(node, "color"));
        if (color) style.foregroundColor = color;
        NSString *face = NodeAttribute(node, "face");
        UIFont *font = FontForHTMLFace(face, style.font.pointSize);
        if (font) style.font = font;
    }

    NSUInteger headingLevel = 0;
    if (IsHeading(tag, &headingLevel)) {
        style.bold = YES;
        style.scale *= kHeadingScales[headingLevel];
    }
    if ([tag isEqualToString:@"p"] || [tag isEqualToString:@"div"] ||
        [tag isEqualToString:@"span"] || [tag isEqualToString:@"li"]) {
        ApplyCSSStyle(style, node);
    }
    if (IsBlockTag(tag)) ApplyBlockStyle(style, node);
    return style;
}

static void RenderNodes(xmlNodePtr node, NSMutableAttributedString *output, NMLHTMLStyle *parentStyle) {
    static NSSet<NSString *> *ignoredTags;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ignoredTags = [NSSet setWithArray:@[@"script", @"style", @"iframe", @"object", @"embed"]];
    });

    for (xmlNodePtr current = node; current; current = current->next) {
        if (current->type == XML_TEXT_NODE || current->type == XML_CDATA_SECTION_NODE) {
            xmlChar *content = xmlNodeGetContent(current);
            if (!content) continue;
            NSString *text = [NSString stringWithUTF8String:reinterpret_cast<const char *>(content)];
            xmlFree(content);
            unichar previous = output.length ? [output.string characterAtIndex:output.length - 1] : '\n';
            AppendText(output, CollapseHTMLWhitespace(text ?: @"", previous), parentStyle);
            continue;
        }
        if (current->type != XML_ELEMENT_NODE || !current->name) continue;

        NSString *tag = [NSString stringWithUTF8String:
            reinterpret_cast<const char *>(current->name)].lowercaseString;
        if (!tag.length || [ignoredTags containsObject:tag]) continue;
        if ([tag isEqualToString:@"br"]) {
            AppendText(output, @"\n", parentStyle);
            continue;
        }
        if ([tag isEqualToString:@"img"]) {
            continue;
        }

        NMLHTMLStyle *style = StyleForElement(parentStyle, tag, current);
        BOOL block = IsBlockTag(tag);
        if (block) EnsureNewlines(output, 2, parentStyle);
        if ([tag isEqualToString:@"li"]) AppendText(output, @"\u2022\u00a0", style);
        RenderNodes(current->children, output, style);
        if (block) EnsureNewlines(output, 2, style);
    }
}

static xmlNodePtr FindElement(xmlNodePtr node, const char *name) {
    for (xmlNodePtr current = node; current; current = current->next) {
        if (current->type == XML_ELEMENT_NODE && current->name &&
            xmlStrcasecmp(current->name, BAD_CAST name) == 0) return current;
        xmlNodePtr descendant = FindElement(current->children, name);
        if (descendant) return descendant;
    }
    return nullptr;
}

static htmlDocPtr ParseHTMLDocument(NSString *html) {
    NSData *data = [html dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length || data.length > INT_MAX) return nullptr;

    static dispatch_once_t libxmlOnce;
    dispatch_once(&libxmlOnce, ^{ xmlInitParser(); });
    int options = HTML_PARSE_RECOVER | HTML_PARSE_NODEFDTD | HTML_PARSE_NOERROR |
        HTML_PARSE_NOWARNING | HTML_PARSE_NONET | HTML_PARSE_COMPACT;
    return htmlReadMemory(reinterpret_cast<const char *>(data.bytes), (int)data.length,
        nullptr, "UTF-8", options);
}

static void EnsurePlainNewlines(NSMutableString *output, NSUInteger count) {
    if (!output.length) return;
    NSUInteger existing = 0;
    for (NSInteger index = output.length - 1;
         index >= 0 && [output characterAtIndex:index] == '\n';
         index--) {
        existing++;
    }
    if (existing < count) [output appendString:[@"\n\n" substringToIndex:count - existing]];
}

static void RenderPlainNodes(xmlNodePtr node, NSMutableString *output) {
    static NSSet<NSString *> *ignoredTags;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ignoredTags = [NSSet setWithArray:@[@"script", @"style", @"iframe", @"object", @"embed"]];
    });

    for (xmlNodePtr current = node; current; current = current->next) {
        if (current->type == XML_TEXT_NODE || current->type == XML_CDATA_SECTION_NODE) {
            xmlChar *content = xmlNodeGetContent(current);
            if (!content) continue;
            NSString *text = [NSString stringWithUTF8String:reinterpret_cast<const char *>(content)];
            xmlFree(content);
            unichar previous = output.length ? [output characterAtIndex:output.length - 1] : '\n';
            [output appendString:CollapseHTMLWhitespace(text ?: @"", previous)];
            continue;
        }
        if (current->type != XML_ELEMENT_NODE || !current->name) continue;

        NSString *tag = [NSString stringWithUTF8String:
            reinterpret_cast<const char *>(current->name)].lowercaseString;
        if (!tag.length || [ignoredTags containsObject:tag]) continue;
        if ([tag isEqualToString:@"br"]) {
            [output appendString:@"\n"];
            continue;
        }
        if ([tag isEqualToString:@"img"]) {
            continue;
        }

        BOOL block = IsBlockTag(tag);
        if (block) EnsurePlainNewlines(output, 2);
        if ([tag isEqualToString:@"li"]) [output appendString:@"\u2022\u00a0"];
        RenderPlainNodes(current->children, output);
        if (block) EnsurePlainNewlines(output, 2);
    }
}

static UIColor *DynamicForegroundColor(UIColor *color) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return [color resolvedColorWithTraitCollection:traits];
    }];
}

static NSString *ColorComponentsKey(UIColor *color, UIUserInterfaceStyle style) {
    UITraitCollection *traits = [UITraitCollection traitCollectionWithUserInterfaceStyle:style];
    UIColor *resolved = [color resolvedColorWithTraitCollection:traits];
    CGFloat red = 0, green = 0, blue = 0, alpha = 0;
    if ([resolved getRed:&red green:&green blue:&blue alpha:&alpha]) {
        return [NSString stringWithFormat:@"%02X%02X%02X%02X",
            (int)lround(red * 255), (int)lround(green * 255),
            (int)lround(blue * 255), (int)lround(alpha * 255)];
    }
    CGFloat white = 0;
    if ([resolved getWhite:&white alpha:&alpha]) {
        int w = (int)lround(white * 255);
        return [NSString stringWithFormat:@"%02X%02X%02X%02X", w, w, w, (int)lround(alpha * 255)];
    }
    return resolved.description ?: @"?";
}

static NSString *CacheKey(NSString *html, UIFont *font, UIColor *color) {
    return [NSString stringWithFormat:@"%@|%.2f|%@|%@|%@",
        font.fontName, font.pointSize,
        ColorComponentsKey(color, UIUserInterfaceStyleLight),
        ColorComponentsKey(color, UIUserInterfaceStyleDark),
        html];
}

NSAttributedString *NMLAttributedHTMLString(NSString *html, UIFont *baseFont, UIColor *baseColor) {
    if (!html.length) return [[NSAttributedString alloc] initWithString:@""];

    static NSCache<NSString *, NSAttributedString *> *cache;
    static dispatch_once_t cacheOnce;
    dispatch_once(&cacheOnce, ^{
        cache = [NSCache new];
        cache.countLimit = 256;
        cache.totalCostLimit = 2 * 1024 * 1024;
    });

    NSString *key = CacheKey(html, baseFont, baseColor);
    NSAttributedString *cached = [cache objectForKey:key];
    if (cached) return cached;

    NSMutableAttributedString *output = [[NSMutableAttributedString alloc] init];
    htmlDocPtr document = ParseHTMLDocument(html);

    NMLHTMLStyle *style = [NMLHTMLStyle new];
    style.font = baseFont;
    style.foregroundColor = DynamicForegroundColor(baseColor);
    style.scale = 1;
    style.alignment = NSTextAlignmentNatural;
    if (document) {
        xmlNodePtr root = xmlDocGetRootElement(document);
        xmlNodePtr body = FindElement(root, "body");
        RenderNodes(body ? body->children : root, output, style);
        xmlFreeDoc(document);
    } else {
        AppendText(output, html, style);
    }

    while ([output.string hasSuffix:@"\n"]) {
        [output deleteCharactersInRange:NSMakeRange(output.length - 1, 1)];
    }

    NSAttributedString *result = [output copy];
    [cache setObject:result forKey:key cost:result.length * 2];
    return result;
}

NSString *NMLPlainHTMLString(NSString *html) {
    if (!html.length) return @"";

    static NSCache<NSString *, NSString *> *cache;
    static dispatch_once_t cacheOnce;
    dispatch_once(&cacheOnce, ^{
        cache = [NSCache new];
        cache.countLimit = 256;
        cache.totalCostLimit = 512 * 1024;
    });
    NSString *cached = [cache objectForKey:html];
    if (cached) return cached;

    NSMutableString *output = [NSMutableString string];
    htmlDocPtr document = ParseHTMLDocument(html);
    if (document) {
        xmlNodePtr root = xmlDocGetRootElement(document);
        xmlNodePtr body = FindElement(root, "body");
        RenderPlainNodes(body ? body->children : root, output);
        xmlFreeDoc(document);
    } else {
        [output appendString:html];
    }
    while ([output hasSuffix:@"\n"]) [output deleteCharactersInRange:NSMakeRange(output.length - 1, 1)];

    NSString *result = [output copy];
    [cache setObject:result forKey:html cost:result.length * 2];
    return result;
}