//
// Ported from Artwork (https://github.com/nulls-mods-community/artwork)
// Copyright (c) 2026 Null’s Mods Community
// Licensed under the MIT License
//

#import "NMLArtworkPatcher.h"
#import "NMLLogging.h"
#import "NMLLocalization.h"

#include <stdint.h>
#include <stdlib.h>
#include "LZMA/LzmaDec.h"

static NSString *const NMLArtworkErrorDomain = @"nml.artwork";
static const NSUInteger NMLMaximumDecodedCSVSize = 256 * 1024 * 1024;
static const NSUInteger NMLCSVAutoreleaseBatchSize = 256;

static void *NMLLzmaAlloc(ISzAllocPtr allocator, size_t size) {
    (void)allocator;
    return malloc(size);
}

static void NMLLzmaFree(ISzAllocPtr allocator, void *address) {
    (void)allocator;
    free(address);
}

static BOOL NMLParseStrictInt32(NSString *string, int32_t *outValue) {
    NSUInteger length = string.length;
    if (length == 0) return NO;

    NSUInteger cursor = 0;
    BOOL negative = NO;
    unichar first = [string characterAtIndex:0];
    if (first == '-' || first == '+') {
        if (length == 1) return NO;
        negative = (first == '-');
        cursor = 1;
    }

    const uint64_t limit = negative
        ? (static_cast<uint64_t>(INT32_MAX) + 1ULL)
        : static_cast<uint64_t>(INT32_MAX);
    uint64_t magnitude = 0;
    for (; cursor < length; cursor++) {
        unichar c = [string characterAtIndex:cursor];
        if (c < '0' || c > '9') return NO;
        magnitude = magnitude * 10ULL + static_cast<uint64_t>(c - '0');
        if (magnitude > limit) return NO;
    }

    if (outValue) {
        if (negative) {
            *outValue = (magnitude == static_cast<uint64_t>(INT32_MAX) + 1ULL)
                ? INT32_MIN
                : -static_cast<int32_t>(magnitude);
        } else {
            *outValue = static_cast<int32_t>(magnitude);
        }
    }
    return YES;
}

static BOOL NMLParseNonNegativeRowIndex(id rawIndex, NSInteger *outIndex) {
    if (!rawIndex || rawIndex == NSNull.null) return NO;
    if ([rawIndex isKindOfClass:NSDictionary.class] || [rawIndex isKindOfClass:NSArray.class]) return NO;

    NSString *string = nil;
    if ([rawIndex isKindOfClass:NSNumber.class]) {
        if (CFGetTypeID((__bridge CFTypeRef)rawIndex) == CFBooleanGetTypeID()) return NO;
        string = [(NSNumber *)rawIndex stringValue];
    } else if ([rawIndex isKindOfClass:NSString.class]) {
        string = (NSString *)rawIndex;
    } else {
        return NO;
    }

    int32_t parsed = 0;
    if (!NMLParseStrictInt32(string, &parsed) || parsed < 0) return NO;
    if (outIndex) *outIndex = static_cast<NSInteger>(parsed);
    return YES;
}

static NSData *NMLDecompressArtworkLZMA(NSData *data, NSError **error) {
    if (data.length < LZMA_PROPS_SIZE + 4) {
        if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:1 userInfo:@{
            NSLocalizedDescriptionKey: NMLText(@"LZMA CSV header is truncated.")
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
            NSLocalizedDescriptionKey: NMLFormat(
                @"LZMA CSV declares an invalid decoded size: %u bytes.", expectedLength)
        }];
        return nil;
    }

    NSMutableData *decoded = [NSMutableData dataWithLength:expectedLength];
    if (!decoded) {
        if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:1 userInfo:@{
            NSLocalizedDescriptionKey: NMLText(@"Could not allocate the LZMA CSV output buffer.")
        }];
        return nil;
    }

    static const ISzAlloc allocator = { NMLLzmaAlloc, NMLLzmaFree };
    SizeT decodedLength = expectedLength;
    SizeT encodedLength = data.length - (LZMA_PROPS_SIZE + 4);
    ELzmaStatus status = LZMA_STATUS_NOT_SPECIFIED;
    SRes result = LzmaDecode(static_cast<Byte *>(decoded.mutableBytes), &decodedLength,
        bytes + LZMA_PROPS_SIZE + 4, &encodedLength, bytes, LZMA_PROPS_SIZE,
        LZMA_FINISH_END, &status, &allocator);
    if (result != SZ_OK || decodedLength != expectedLength) {
        if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:1 userInfo:@{
            NSLocalizedDescriptionKey: NMLFormat(
                @"LZMA CSV decode failed (result %d, status %d, produced %lu/%u bytes).",
                result, status, (unsigned long)decodedLength, expectedLength)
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

- (id)castValue:(id)value column:(NSUInteger)column error:(NSError **)error {
    if (!value || value == NSNull.null) return NSNull.null;
    if ([value isKindOfClass:NSDictionary.class]) {
        if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:7 userInfo:@{
            NSLocalizedDescriptionKey: NMLText(@"A CSV cell cannot contain a JSON object.")
        }];
        return nil;
    }
    if ([value isKindOfClass:NSArray.class]) {
        if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:7 userInfo:@{
            NSLocalizedDescriptionKey: NMLText(@"A CSV cell cannot contain a nested JSON array.")
        }];
        return nil;
    }

    NSString *type = column < self.normalizedTypes.count ? self.normalizedTypes[column] : @"";
    BOOL isBooleanColumn = [type isEqualToString:@"boolean"] || [type isEqualToString:@"booleanarray"];
    BOOL isIntColumn = [type isEqualToString:@"int"] || [type isEqualToString:@"intarray"];

    NSString *string = nil;
    if ([value isKindOfClass:NSString.class]) {
        string = (NSString *)value;
    } else if ([value isKindOfClass:NSNumber.class]) {
        if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) {
            if (isBooleanColumn) {
                return @([(NSNumber *)value boolValue]);
            }
            string = [(NSNumber *)value boolValue] ? @"true" : @"false";
        } else {
            string = [(NSNumber *)value stringValue];
        }
    } else {
        string = [value description];
    }

    if (string.length == 0) return NSNull.null;
    if (isIntColumn) {
        int32_t parsed = 0;
        if (!NMLParseStrictInt32(string, &parsed)) {
            NSString *columnName = column < self.columns.count
                ? self.columns[column]
                : [NSString stringWithFormat:@"%lu", (unsigned long)column];
            if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:8 userInfo:@{
                NSLocalizedDescriptionKey: NMLFormat(
                    @"Invalid integer value '%@' for column '%@'.", string, columnName)
            }];
            return nil;
        }
        return @(parsed);
    }
    if (isBooleanColumn) {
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

static void NMLAppendCSVRow(NSMutableString *output, NSArray *values) {
    for (NSUInteger index = 0; index < values.count; index++) {
        if (index) [output appendString:@","];
        id value = values[index];
        if (!value || value == NSNull.null) continue;
        if ([value isKindOfClass:NSNumber.class]) {
            if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) {
                [output appendString:[(NSNumber *)value boolValue] ? @"true" : @"false"];
            } else {
                [output appendString:[(NSNumber *)value stringValue]];
            }
        } else {
            NSString *string = [value isKindOfClass:NSString.class] ? (NSString *)value : [value description];
            if (string.length) {
                [output appendString:@"\""];
                if ([string rangeOfString:@"\""].location != NSNotFound) {
                    [output appendString:[string stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""]];
                } else {
                    [output appendString:string];
                }
                [output appendString:@"\""];
            }
        }
    }
    [output appendString:@"\n"];
}

static NMLCSVTable *NMLLoadTable(NSData *input, NSError **error) {
    NMLCSVTable *loadedTable = nil;
    NSError *localError = nil;
    @autoreleasepool {
        NSData *data = input;
        const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
        if (data.length >= 68 && bytes[0] == 'S' && bytes[1] == 'i' && bytes[2] == 'g' && bytes[3] == ':') {
            data = [data subdataWithRange:NSMakeRange(68, data.length - 68)];
            bytes = static_cast<const uint8_t *>(data.bytes);
        }
        if (data.length > 0 && bytes[0] >= 0x5A && bytes[0] <= 0x5F) {
            NSError *lzmaError = nil;
            data = NMLDecompressArtworkLZMA(data, &lzmaError);
            if (!data) {
                localError = lzmaError;
                data = nil;
            }
        }
        if (data) {
            NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (!text) {
                localError = [NSError errorWithDomain:NMLArtworkErrorDomain code:2 userInfo:@{
                    NSLocalizedDescriptionKey: NMLText(@"CSV is not valid UTF-8.")
                }];
            } else {
                if ([text rangeOfString:@"\r"].location != NSNotFound) {
                    text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
                    if ([text rangeOfString:@"\r"].location != NSNotFound) {
                        text = [text stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
                    }
                }
                NSMutableArray<NSString *> *lines = [[text componentsSeparatedByString:@"\n"] mutableCopy];
                text = nil;
                while (lines.count && lines.lastObject.length == 0) [lines removeLastObject];
                if (lines.count < 2) {
                    localError = [NSError errorWithDomain:NMLArtworkErrorDomain code:3 userInfo:@{
                        NSLocalizedDescriptionKey: NMLText(@"CSV headers are missing.")
                    }];
                } else {
                    NMLCSVTable *table = [NMLCSVTable new];
                    table.columns = [NMLParseCSVRow(lines[0]) mutableCopy];
                    table.types = [NMLParseCSVRow(lines[1]) mutableCopy];
                    if (table.columns.count != table.types.count) {
                        localError = [NSError errorWithDomain:NMLArtworkErrorDomain code:4 userInfo:@{
                            NSLocalizedDescriptionKey: NMLText(@"CSV column and type counts differ.")
                        }];
                    } else {
                        NSMutableArray<NSString *> *normalizedTypes = [NSMutableArray arrayWithCapacity:table.types.count];
                        for (NSString *type in table.types) [normalizedTypes addObject:type.lowercaseString];
                        table.normalizedTypes = normalizedTypes;
                        NSMutableDictionary<NSString *, NSNumber *> *columnIndexes = [NSMutableDictionary dictionaryWithCapacity:table.columns.count];
                        [table.columns enumerateObjectsUsingBlock:^(NSString *column, NSUInteger index, __unused BOOL *stop) {
                            if (!columnIndexes[column]) columnIndexes[column] = @(index);
                        }];
                        table.columnIndexes = columnIndexes;
                        NSString *firstColumn = table.columns.firstObject.lowercaseString;
                        table.namesEnabled = [@[@"name", @"tid", @"tr", @"map"] containsObject:firstColumn ?: @""];
                        table.rows = [NSMutableArray arrayWithCapacity:lines.count - 2];
                        table.names = [NSMutableDictionary dictionary];

                        BOOL failed = NO;
                        NSUInteger lineCount = lines.count;
                        NSUInteger columnCount = table.columns.count;
                        for (NSUInteger batchStart = 2; batchStart < lineCount && !failed; batchStart += NMLCSVAutoreleaseBatchSize) {
                            @autoreleasepool {
                                NSUInteger batchEnd = MIN(batchStart + NMLCSVAutoreleaseBatchSize, lineCount);
                                for (NSUInteger lineIndex = batchStart; lineIndex < batchEnd; lineIndex++) {
                                    NSArray<NSString *> *raw = NMLParseCSVRow(lines[lineIndex]);
                                    NSMutableArray *row = [NSMutableArray arrayWithCapacity:columnCount];
                                    for (NSUInteger column = 0; column < columnCount; column++) {
                                        NSError *castError = nil;
                                        id casted = [table castValue:(column < raw.count ? raw[column] : NSNull.null)
                                                              column:column
                                                               error:&castError];
                                        if (!casted) {
                                            localError = castError;
                                            failed = YES;
                                            break;
                                        }
                                        [row addObject:casted];
                                    }
                                    if (failed) break;
                                    if (table.namesEnabled && raw.count && raw[0].length) {
                                        table.names[raw[0]] = @(table.rows.count);
                                    }
                                    [table.rows addObject:row];
                                }
                            }
                        }
                        if (!failed) {
                            loadedTable = table;
                        }
                    }
                }
            }
        }
    }
    if (!loadedTable && error) {
        *error = localError;
    }
    return loadedTable;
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
            NSLocalizedDescriptionKey: NMLFormat(@"Column not found: %@", columnName)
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
        NSError *wildcardError = nil;
        NSArray<NSString *> *names = NMLWildcardNames(key, table, &wildcardError);
        if (wildcardError) {
            if (error) *error = wildcardError;
            return nil;
        }
        if (!names) continue;
        if (![patch[key] isKindOfClass:NSDictionary.class]) {
            if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:9 userInfo:@{
                NSLocalizedDescriptionKey: NMLFormat(@"Patch target '%@' must be a JSON object.", key)
            }];
            return nil;
        }
        if (!names.count) NMLLog(@"WARNING: wildcard patch '%@' matched no CSV rows", key);
        NSDictionary *rows = patch[key];
        for (NSString *name in names) {
            NSMutableDictionary *copy = [NSMutableDictionary dictionary];
            [NMLArtworkPatcher mergeDictionary:copy withDictionary:rows];
            result[name] = copy;
        }
        [remaining removeObject:key];
    }
    for (NSString *key in remaining) {
        if (![patch[key] isKindOfClass:NSDictionary.class]) {
            if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:9 userInfo:@{
                NSLocalizedDescriptionKey: NMLFormat(@"Patch target '%@' must be a JSON object.", key)
            }];
            return nil;
        }
        NSDictionary *rows = patch[key];
        if ([result[key] isKindOfClass:NSMutableDictionary.class]) {
            [NMLArtworkPatcher mergeDictionary:result[key] withDictionary:rows];
        } else {
            result[key] = [rows mutableCopy];
        }
    }
    return result;
}

static BOOL NMLApplyPatch(NMLCSVTable *table, NSDictionary *patch, NSError **error) {
    NSMutableDictionary<NSString *, NSNumber *> *explicitIndexes = [NSMutableDictionary dictionary];
    for (NSString *name in patch.allKeys) {
        NSDictionary *values = [patch[name] isKindOfClass:NSDictionary.class] ? patch[name] : nil;
        if (!values) {
            if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:9 userInfo:@{
                NSLocalizedDescriptionKey: NMLFormat(@"Patch target '%@' must be a JSON object.", name)
            }];
            return NO;
        }
        id rawIndex = values[@"@index"];
        if (rawIndex != nil) {
            NSInteger parsedIndex = 0;
            if (!NMLParseNonNegativeRowIndex(rawIndex, &parsedIndex)) {
                if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:10 userInfo:@{
                    NSLocalizedDescriptionKey: NMLFormat(@"Invalid @index value for row '%@'.", name)
                }];
                return NO;
            }
            explicitIndexes[name] = @(parsedIndex);
        }
    }

    NSArray<NSString *> *keys = [patch.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSInteger ai = explicitIndexes[a] ? explicitIndexes[a].integerValue : 0;
        NSInteger bi = explicitIndexes[b] ? explicitIndexes[b].integerValue : 0;
        if (ai != bi) return ai < bi ? NSOrderedAscending : NSOrderedDescending;
        return [a compare:b];
    }];

    for (NSString *name in keys) {
        NSDictionary *values = patch[name];
        NSUInteger index;
        if (table.names[name]) {
            index = table.names[name].unsignedIntegerValue;
        } else {
            NSNumber *explicitIndex = explicitIndexes[name];
            index = explicitIndex ? explicitIndex.unsignedIntegerValue : table.rows.count;
            index = MIN(index, table.rows.count);
            NSMutableArray *row = [table insertRowAtIndex:index];
            if (table.namesEnabled && row.count) {
                row[0] = name;
                table.names[name] = @(index);
            }
        }

        NSUInteger rowCount = [table rowCountForName:name];
        for (NSString *columnName in values) {
            if ([columnName hasPrefix:@"@"]) continue;
            id value = values[columnName];
            if ([value isKindOfClass:NSArray.class]) {
                while (rowCount < [(NSArray *)value count]) {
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
                    NSLocalizedDescriptionKey: NMLFormat(@"Column not found: %@", columnName)
                }];
                return NO;
            }
            NSUInteger column = columnNumber.unsignedIntegerValue;
            id value = values[columnName];
            if ([value isKindOfClass:NSDictionary.class]) {
                if (error) *error = [NSError errorWithDomain:NMLArtworkErrorDomain code:7 userInfo:@{
                    NSLocalizedDescriptionKey: NMLText(@"A CSV cell cannot contain a JSON object.")
                }];
                return NO;
            }
            NSArray *cells = [value isKindOfClass:NSArray.class] ? value : (value == NSNull.null ? @[] : @[value]);
            for (NSUInteger rowOffset = 0; rowOffset < rowCount; rowOffset++) {
                id cell = rowOffset < cells.count ? cells[rowOffset] : NSNull.null;
                NSError *castError = nil;
                id casted = [table castValue:cell column:column error:&castError];
                if (!casted) {
                    if (error) *error = castError;
                    return NO;
                }
                table.rows[index + rowOffset][column] = casted;
            }
        }
    }
    return YES;
}

@implementation NMLArtworkPatcher

+ (NSData *)patchCSVData:(NSData *)source patch:(NSDictionary *)patch error:(NSError **)error {
    NSData *encodedOutput = nil;
    NSError *localError = nil;
    @autoreleasepool {
        NMLCSVTable *table = NMLLoadTable(source, &localError);
        if (table) {
            NSUInteger originalRows = table.rows.count;
            NMLLog(@"CSV parsed: %lu column(s), %lu row(s), %lu named target(s)",
                (unsigned long)table.columns.count, (unsigned long)table.rows.count, (unsigned long)table.names.count);
            NSDictionary *resolved = NMLResolveWildcards(patch, table, &localError);
            if (resolved) {
                NMLLog(@"Resolved %lu JSON target(s) to %lu CSV target(s)",
                    (unsigned long)patch.count, (unsigned long)resolved.count);
                if (NMLApplyPatch(table, resolved, &localError)) {
                    NMLLog(@"CSV patch applied: %lu row(s) updated/inserted; row count %lu -> %lu",
                        (unsigned long)resolved.count, (unsigned long)originalRows, (unsigned long)table.rows.count);

                    NSMutableString *output = [NSMutableString stringWithCapacity:MAX(source.length, (NSUInteger)256)];
                    @autoreleasepool {
                        NMLAppendCSVRow(output, table.columns);
                        NMLAppendCSVRow(output, table.types);
                    }
                    NSUInteger rowCount = table.rows.count;
                    for (NSUInteger batchStart = 0; batchStart < rowCount; batchStart += NMLCSVAutoreleaseBatchSize) {
                        @autoreleasepool {
                            NSUInteger batchEnd = MIN(batchStart + NMLCSVAutoreleaseBatchSize, rowCount);
                            for (NSUInteger rowIndex = batchStart; rowIndex < batchEnd; rowIndex++) {
                                NMLAppendCSVRow(output, table.rows[rowIndex]);
                            }
                        }
                    }
                    encodedOutput = [output dataUsingEncoding:NSUTF8StringEncoding];
                }
            }
        }
    }
    if (!encodedOutput && error) {
        *error = localError;
    }
    return encodedOutput;
}

+ (void)mergeDictionary:(NSMutableDictionary *)base withDictionary:(NSDictionary *)extension {
    [extension enumerateKeysAndObjectsUsingBlock:^(id key, id value, __unused BOOL *stop) {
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
