//
// Ported from Artwork (https://github.com/nulls-mods-community/artwork)
// Copyright (c) 2026 Null’s Mods Community
// Licensed under the MIT License
//

#import "NMLArtworkPatcher.h"
#import "NMLLogging.h"

#include <stdlib.h>
#include "LZMA/LzmaDec.h"

static NSString *const NMLArtworkErrorDomain = @"nml.artwork";
static const NSUInteger NMLMaximumDecodedCSVSize = 256 * 1024 * 1024;

static void *NMLLzmaAlloc(ISzAllocPtr allocator, size_t size) {
    (void)allocator;
    return malloc(size);
}

static void NMLLzmaFree(ISzAllocPtr allocator, void *address) {
    (void)allocator;
    free(address);
}

static NSData *NMLDecompressArtworkLZMA(NSData *data, NSError **error) {
    if (data.length < LZMA_PROPS_SIZE + 4) {
        if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:1 userInfo:@{
            NSLocalizedDescriptionKey: @"LZMA CSV header is truncated."
        }];
        return nil;
    }

    const Byte *bytes = static_cast<const Byte *>(data.bytes);
    uint32_t expectedLength = static_cast<uint32_t>(bytes[5])
        | (static_cast<uint32_t>(bytes[6]) << 8)
        | (static_cast<uint32_t>(bytes[7]) << 16)
        | (static_cast<uint32_t>(bytes[8]) << 24);
    if (expectedLength == 0 || expectedLength > NMLMaximumDecodedCSVSize) {
        if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:1 userInfo:@{
            NSLocalizedDescriptionKey: [NSString stringWithFormat:
                @"LZMA CSV declares an invalid decoded size: %u bytes.", expectedLength]
        }];
        return nil;
    }

    NSMutableData *decoded = [NSMutableData dataWithLength:expectedLength];
    if (!decoded) {
        if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:1 userInfo:@{
            NSLocalizedDescriptionKey: @"Could not allocate the LZMA CSV output buffer."
        }];
        return nil;
    }

    static const ISzAlloc allocator = { NMLLzmaAlloc, NMLLzmaFree };
    SizeT decodedLength = expectedLength;
    SizeT encodedLength = data.length - (LZMA_PROPS_SIZE + 4);
    ELzmaStatus status = LZMA_STATUS_NOT_SPECIFIED;
    SRes result = LzmaDecode(static_cast<Byte *>(decoded.mutableBytes), &decodedLength,
        bytes + LZMA_PROPS_SIZE + 4, &encodedLength, bytes, LZMA_PROPS_SIZE,
        LZMA_FINISH_ANY, &status, &allocator);
    if (result != SZ_OK || decodedLength != expectedLength) {
        if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:1 userInfo:@{
            NSLocalizedDescriptionKey: [NSString stringWithFormat:
                @"LZMA CSV decode failed (result %d, status %d, produced %lu/%u bytes).",
                result, status, (unsigned long)decodedLength, expectedLength]
        }];
        return nil;
    }
    NMLLog(@"Decoded LZMA CSV (%lu -> %u bytes)",
        (unsigned long)data.length, expectedLength);
    return decoded;
}

@interface NMLCSVTable : NSObject
@property(nonatomic, strong) NSMutableArray<NSString *> *columns;
@property(nonatomic, strong) NSMutableArray<NSString *> *types;
@property(nonatomic, strong) NSArray<NSString *> *normalizedTypes;
@property(nonatomic, strong) NSMutableArray<NSMutableArray *> *rows;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *names;
@property(nonatomic, strong) NSDictionary<NSString *, NSNumber *> *columnIndexes;
@property(nonatomic) BOOL namesEnabled;
@end

@implementation NMLCSVTable

- (id)castValue:(id)value column:(NSUInteger)column {
    if (!value || value == NSNull.null) return NSNull.null;
    NSString *type = column < self.normalizedTypes.count ? self.normalizedTypes[column] : @"";
    if ([type isEqualToString:@"boolean"] || [type isEqualToString:@"booleanarray"]) {
        if ([value isKindOfClass:NSNumber.class]) {
            return @([value boolValue]);
        }
    }
    NSString *string = [value isKindOfClass:NSString.class] ? value : [value description];
    if (string.length == 0) return NSNull.null;
    if ([type isEqualToString:@"int"] || [type isEqualToString:@"intarray"]) {
        return @([string integerValue]);
    }
    if ([type isEqualToString:@"boolean"] || [type isEqualToString:@"booleanarray"]) {
        return @([string caseInsensitiveCompare:@"true"] == NSOrderedSame);
    }
    return string;
}

- (NSMutableArray *)insertRowAtIndex:(NSUInteger)index {
    NSMutableArray *row = [NSMutableArray arrayWithCapacity:self.columns.count];
    for (NSUInteger i = 0; i < self.columns.count; i++) [row addObject:NSNull.null];
    for (NSString *key in self.names.allKeys) {
        NSUInteger old = self.names[key].unsignedIntegerValue;
        if (old >= index) self.names[key] = @(old + 1);
    }
    [self.rows insertObject:row atIndex:MIN(index, self.rows.count)];
    return row;
}

- (NSUInteger)rowCountForName:(NSString *)name {
    NSNumber *startNumber = self.names[name];
    if (!startNumber) return 0;
    NSUInteger start = startNumber.unsignedIntegerValue;
    NSUInteger cursor = start + 1;
    while (cursor < self.rows.count && self.rows[cursor][0] == NSNull.null) cursor++;
    return cursor - start;
}

@end

static NSArray<NSString *> *NMLParseCSVRow(NSString *input) {
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    NSMutableString *word = [NSMutableString string];
    NSInteger quoteState = 0; // 0 none, 1 quoted, 2 possible closing quote
    for (NSUInteger i = 0; i < input.length; i++) {
        unichar c = [input characterAtIndex:i];
        if (c == '"') {
            if (quoteState == 0) quoteState = 1;
            else if (quoteState == 1) quoteState = 2;
            else { quoteState = 1; [word appendString:@"\""]; }
        } else {
            if (quoteState == 2) quoteState = 0;
            if (c == ',' && quoteState == 0) {
                [words addObject:word.copy];
                [word setString:@""];
            } else {
                CFStringAppendCharacters((__bridge CFMutableStringRef)word, &c, 1);
            }
        }
    }
    [words addObject:word.copy];
    return words;
}

static NSString *NMLPrintCSVRow(NSArray *values) {
    NSMutableString *line = [NSMutableString string];
    for (NSUInteger index = 0; index < values.count; index++) {
        if (index) [line appendString:@","];
        id value = values[index];
        if (!value || value == NSNull.null) continue;
        if ([value isKindOfClass:NSNumber.class]) {
            if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) {
                [line appendString:[value boolValue] ? @"true" : @"false"];
            } else {
                [line appendString:[value stringValue]];
            }
        } else {
            NSString *string = [value description];
            if (string.length) {
                [line appendString:@"\""];
                [line appendString:[string stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""]];
                [line appendString:@"\""];
            }
        }
    }
    return line;
}

static NMLCSVTable *NMLLoadTable(NSData *input, NSError **error) {
    NSData *data = input;
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    if (data.length >= 68 && bytes[0] == 'S' && bytes[1] == 'i' && bytes[2] == 'g' && bytes[3] == ':') {
        data = [data subdataWithRange:NSMakeRange(68, data.length - 68)];
        bytes = static_cast<const uint8_t *>(data.bytes);
    }
    if (data.length > 0 && bytes[0] >= 0x5A && bytes[0] <= 0x5F) {
        data = NMLDecompressArtworkLZMA(data, error);
        if (!data) return nil;
    }
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text) {
        if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:2 userInfo:@{
            NSLocalizedDescriptionKey: @"CSV is not valid UTF-8."
        }];
        return nil;
    }
    text = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSMutableArray<NSString *> *lines = [[text componentsSeparatedByString:@"\n"] mutableCopy];
    while (lines.count && lines.lastObject.length == 0) [lines removeLastObject];
    if (lines.count < 2) {
        if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:3 userInfo:@{
            NSLocalizedDescriptionKey: @"CSV headers are missing."
        }];
        return nil;
    }

    NMLCSVTable *table = [NMLCSVTable new];
    table.columns = [NMLParseCSVRow(lines[0]) mutableCopy];
    table.types = [NMLParseCSVRow(lines[1]) mutableCopy];
    NSMutableArray<NSString *> *normalizedTypes = [NSMutableArray arrayWithCapacity:table.types.count];
    for (NSString *type in table.types) [normalizedTypes addObject:type.lowercaseString];
    table.normalizedTypes = normalizedTypes;
    NSMutableDictionary<NSString *, NSNumber *> *columnIndexes = [NSMutableDictionary dictionaryWithCapacity:table.columns.count];
    [table.columns enumerateObjectsUsingBlock:^(NSString *column, NSUInteger index, BOOL *stop) {
        if (!columnIndexes[column]) columnIndexes[column] = @(index);
    }];
    table.columnIndexes = columnIndexes;
    NSString *firstColumn = table.columns.firstObject.lowercaseString;
    table.namesEnabled = [@[@"name", @"tid", @"tr", @"map"] containsObject:firstColumn ?: @""];
    table.rows = [NSMutableArray arrayWithCapacity:lines.count - 2];
    table.names = [NSMutableDictionary dictionary];
    if (table.columns.count != table.types.count) {
        if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:4 userInfo:@{
            NSLocalizedDescriptionKey: @"CSV column and type counts differ."
        }];
        return nil;
    }
    for (NSUInteger lineIndex = 2; lineIndex < lines.count; lineIndex++) {
        NSArray<NSString *> *raw = NMLParseCSVRow(lines[lineIndex]);
        NSMutableArray *row = [NSMutableArray arrayWithCapacity:table.columns.count];
        for (NSUInteger column = 0; column < table.columns.count; column++) {
            [row addObject:[table castValue:(column < raw.count ? raw[column] : NSNull.null) column:column]];
        }
        if (table.namesEnabled && raw.count && raw[0].length) table.names[raw[0]] = @(table.rows.count);
        [table.rows addObject:row];
    }
    return table;
}

static NSArray<NSString *> *NMLWildcardNames(NSString *key, NMLCSVTable *table, NSError **error) {
    if ([key isEqualToString:@"*"]) return table.names.allKeys;
    if (![key hasPrefix:@"{"] || ![key hasSuffix:@"}"]) return nil;
    BOOL inverted = [key hasPrefix:@"{!"];
    NSUInteger start = inverted ? 2 : 1;
    NSString *columnName = [key substringWithRange:NSMakeRange(start, key.length - start - 1)];
    NSNumber *columnNumber = table.columnIndexes[columnName];
    if (!columnNumber) {
        if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:5 userInfo:@{
            NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Column not found: %@", columnName]
        }];
        return @[];
    }
    NSUInteger column = columnNumber.unsignedIntegerValue;
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    for (NSString *name in table.names) {
        NSUInteger rowIndex = table.names[name].unsignedIntegerValue;
        id value = table.rows[rowIndex][column];
        BOOL truthy = value != NSNull.null;
        if ([value isKindOfClass:NSNumber.class]) truthy = [value boolValue];
        if (truthy != inverted) [result addObject:name];
    }
    return result;
}

static NSDictionary *NMLResolveWildcards(NSDictionary *patch, NMLCSVTable *table, NSError **error) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *remaining = [NSMutableSet setWithArray:patch.allKeys];
    for (NSString *key in patch.allKeys) {
        NSArray<NSString *> *names = NMLWildcardNames(key, table, error);
        if (!names) continue;
        if (!names.count) NMLLog(@"WARNING: wildcard patch '%@' matched no CSV rows", key);
        NSDictionary *rows = [patch[key] isKindOfClass:NSDictionary.class] ? patch[key] : @{};
        for (NSString *name in names) {
            NSMutableDictionary *copy = [NSMutableDictionary dictionary];
            [NMLArtworkPatcher mergeDictionary:copy withDictionary:rows];
            result[name] = copy;
        }
        [remaining removeObject:key];
    }
    for (NSString *key in remaining) {
        NSDictionary *rows = [patch[key] isKindOfClass:NSDictionary.class] ? patch[key] : @{};
        if ([result[key] isKindOfClass:NSMutableDictionary.class]) {
            [NMLArtworkPatcher mergeDictionary:result[key] withDictionary:rows];
        } else {
            result[key] = [rows mutableCopy];
        }
    }
    return result;
}

static BOOL NMLApplyPatch(NMLCSVTable *table, NSDictionary *patch, NSError **error) {
    NSArray<NSString *> *keys = [patch.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSDictionary *av = [patch[a] isKindOfClass:NSDictionary.class] ? patch[a] : @{};
        NSDictionary *bv = [patch[b] isKindOfClass:NSDictionary.class] ? patch[b] : @{};
        NSInteger ai = [av[@"@index"] respondsToSelector:@selector(integerValue)] ? [av[@"@index"] integerValue] : 0;
        NSInteger bi = [bv[@"@index"] respondsToSelector:@selector(integerValue)] ? [bv[@"@index"] integerValue] : 0;
        if (ai != bi) return ai < bi ? NSOrderedAscending : NSOrderedDescending;
        return [a compare:b];
    }];

    for (NSString *name in keys) {
        NSDictionary *values = [patch[name] isKindOfClass:NSDictionary.class] ? patch[name] : nil;
        if (!values) {
            NMLLog(@"WARNING: ignored non-object patch target '%@'", name);
            continue;
        }
        NSUInteger index;
        if (table.names[name]) {
            index = table.names[name].unsignedIntegerValue;
        } else {
            index = [values[@"@index"] respondsToSelector:@selector(unsignedIntegerValue)]
                ? [values[@"@index"] unsignedIntegerValue] : table.rows.count;
            index = MIN(index, table.rows.count);
            NSMutableArray *row = [table insertRowAtIndex:index];
            if (table.namesEnabled && row.count) {
                row[0] = name;
                table.names[name] = @(index);
            }
        }

        NSUInteger rowCount = [table rowCountForName:name];
        for (NSString *columnName in values) {
            id value = values[columnName];
            if ([value isKindOfClass:NSArray.class]) {
                while (rowCount < [value count]) {
                    [table insertRowAtIndex:index + rowCount];
                    rowCount++;
                }
            }
        }
        for (NSString *columnName in values) {
            if ([columnName hasPrefix:@"@"]) continue;
            NSNumber *columnNumber = table.columnIndexes[columnName];
            if (!columnNumber) {
                if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:6 userInfo:@{
                    NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Column not found: %@", columnName]
                }];
                return NO;
            }
            NSUInteger column = columnNumber.unsignedIntegerValue;
            id value = values[columnName];
            if ([value isKindOfClass:NSDictionary.class]) {
                if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:7 userInfo:@{
                    NSLocalizedDescriptionKey: @"A CSV cell cannot contain a JSON object."
                }];
                return NO;
            }
            NSArray *cells = [value isKindOfClass:NSArray.class] ? value : (value == NSNull.null ? @[] : @[value]);
            for (NSUInteger rowOffset = 0; rowOffset < rowCount; rowOffset++) {
                id cell = rowOffset < cells.count ? cells[rowOffset] : NSNull.null;
                table.rows[index + rowOffset][column] = [table castValue:cell column:column];
            }
        }
    }
    return YES;
}

@implementation NMLArtworkPatcher

+ (NSData *)patchCSVData:(NSData *)source patch:(NSDictionary *)patch error:(NSError **)error {
    NMLCSVTable *table = NMLLoadTable(source, error);
    if (!table) return nil;
    NSUInteger originalRows = table.rows.count;
    NMLLog(@"CSV parsed: %lu column(s), %lu row(s), %lu named target(s)",
        (unsigned long)table.columns.count, (unsigned long)table.rows.count, (unsigned long)table.names.count);
    NSError *wildcardError = nil;
    NSDictionary *resolved = NMLResolveWildcards(patch, table, &wildcardError);
    if (wildcardError) {
        if (error) *error = wildcardError;
        return nil;
    }
    NMLLog(@"Resolved %lu JSON target(s) to %lu CSV target(s)",
        (unsigned long)patch.count, (unsigned long)resolved.count);
    if (!NMLApplyPatch(table, resolved, error)) return nil;
    NMLLog(@"CSV patch applied: %lu row(s) updated/inserted; row count %lu -> %lu",
        (unsigned long)resolved.count, (unsigned long)originalRows, (unsigned long)table.rows.count);

    NSMutableString *output = [NSMutableString string];
    [output appendString:NMLPrintCSVRow(table.columns)];
    [output appendString:@"\n"];
    [output appendString:NMLPrintCSVRow(table.types)];
    [output appendString:@"\n"];
    for (NSArray *row in table.rows) {
        [output appendString:NMLPrintCSVRow(row)];
        [output appendString:@"\n"];
    }
    return [output dataUsingEncoding:NSUTF8StringEncoding];
}

+ (void)mergeDictionary:(NSMutableDictionary *)base withDictionary:(NSDictionary *)extension {
    [extension enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        id oldValue = base[key];
        if ([oldValue isKindOfClass:NSDictionary.class] && [value isKindOfClass:NSDictionary.class]) {
            NSMutableDictionary *nested = [oldValue mutableCopy];
            [self mergeDictionary:nested withDictionary:value];
            base[key] = nested;
        } else {
            base[key] = value;
        }
    }];
}

@end