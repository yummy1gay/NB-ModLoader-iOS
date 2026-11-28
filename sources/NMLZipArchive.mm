#import "NMLZipArchive.h"
#import "NMLLocalization.h"
#import <errno.h>
#import <limits.h>
#import <unistd.h>
#import <zlib.h>
#include <vector>

static NSString *const NMLZipErrorDomain = @"nml.zip";
static const NSUInteger NMLMaximumZipEntryCount = 20000;
static const NSUInteger NMLMaximumZipNameBytes = 8 * 1024 * 1024;
static const NSUInteger NMLZipChunkSize = 64 * 1024;
static const unsigned long long NMLMaximumExpandedArchiveSize = 2ull * 1024 * 1024 * 1024;

static uint16_t NMLLE16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint32_t NMLLE32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t NMLLE64(const uint8_t *p) {
    return (uint64_t)NMLLE32(p) | ((uint64_t)NMLLE32(p + 4) << 32);
}

static NSError *NMLZipError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:NMLZipErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: NMLText(description)}];
}

static NSString *NMLASCIIUppercase(NSString *value) {
    if (!value.length) return @"";
    NSUInteger length = value.length;
    std::vector<unichar> chars(length);
    [value getCharacters:chars.data() range:NSMakeRange(0, length)];
    BOOL changed = NO;
    for (NSUInteger i = 0; i < length; i++) {
        if (chars[i] >= 'a' && chars[i] <= 'z') {
            chars[i] = static_cast<unichar>(chars[i] - 'a' + 'A');
            changed = YES;
        }
    }
    return changed ? [NSString stringWithCharacters:chars.data() length:length] : [value copy];
}

NSString *NMLArchiveRootKey(NSString *entryName) {
    if (!entryName.length) return @"";
    NSRange slash = [entryName rangeOfString:@"/"];
    NSString *root = slash.location == NSNotFound ? entryName : [entryName substringToIndex:slash.location];
    return NMLASCIIUppercase(root);
}

BOOL NMLInstallationCancelled(NSProgress *operation, NSError **error) {
    if (!operation.cancelled) return NO;
    if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
    return YES;
}

static BOOL NMLSafeArchiveName(NSString *name) {
    if (!name.length || [name hasPrefix:@"/"] || [name containsString:@":"] ||
        [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return NO;
    NSArray<NSString *> *components = [name componentsSeparatedByString:@"/"];
    for (NSUInteger index = 0; index < components.count; index++) {
        NSString *component = components[index];
        BOOL trailingDirectorySeparator = index == components.count - 1 && component.length == 0;
        if ((!component.length && !trailingDirectorySeparator) || [component isEqualToString:@".."] ||
            [component isEqualToString:@"."]) return NO;
    }
    return YES;
}

static BOOL NMLPReadExact(int fd, void *buffer, size_t length, unsigned long long offset, NSError **error) {
    if (offset > static_cast<unsigned long long>(LLONG_MAX) ||
        length > static_cast<unsigned long long>(LLONG_MAX) - offset) {
        if (error) *error = NMLZipError(4, @"Archive read offset is out of range.");
        return NO;
    }
    uint8_t *out = static_cast<uint8_t *>(buffer);
    size_t total = 0;
    while (total < length) {
        size_t chunk = MIN(length - total, static_cast<size_t>(INT_MAX));
        ssize_t n = pread(fd, out + total, chunk, static_cast<off_t>(offset + total));
        if (n < 0) {
            if (errno == EINTR) continue;
            if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
            return NO;
        }
        if (n == 0) {
            if (error) *error = NMLZipError(4, @"Unexpected end of archive.");
            return NO;
        }
        total += static_cast<size_t>(n);
    }
    return YES;
}

static NSData *NMLPReadData(int fd, NSUInteger length, unsigned long long offset, NSError **error) {
    if (length == 0) return [NSData data];
    NSMutableData *data = [NSMutableData dataWithLength:length];
    if (!data || !NMLPReadExact(fd, data.mutableBytes, length, offset, error)) return nil;
    return data;
}

static BOOL NMLParseZip64ExtraField(const uint8_t *extra, uint16_t extraLength,
                                    uint64_t *uncompressedSize, BOOL needUncompressed,
                                    uint64_t *compressedSize, BOOL needCompressed,
                                    uint64_t *localOffset, BOOL needOffset,
                                    uint32_t *diskStart, BOOL needDisk) {
    NSUInteger pos = 0;
    while (pos + 4 <= extraLength) {
        uint16_t headerId = NMLLE16(extra + pos);
        uint16_t dataSize = NMLLE16(extra + pos + 2);
        pos += 4;
        if (pos + dataSize > extraLength) return NO;
        if (headerId == 0x0001) {
            NSUInteger fieldPos = pos;
            NSUInteger fieldEnd = pos + dataSize;
            if (needUncompressed) {
                if (fieldPos + 8 > fieldEnd) return NO;
                *uncompressedSize = NMLLE64(extra + fieldPos);
                fieldPos += 8;
            }
            if (needCompressed) {
                if (fieldPos + 8 > fieldEnd) return NO;
                *compressedSize = NMLLE64(extra + fieldPos);
                fieldPos += 8;
            }
            if (needOffset) {
                if (fieldPos + 8 > fieldEnd) return NO;
                *localOffset = NMLLE64(extra + fieldPos);
                fieldPos += 8;
            }
            if (needDisk) {
                if (fieldPos + 4 > fieldEnd) return NO;
                *diskStart = NMLLE32(extra + fieldPos);
                fieldPos += 4;
            }
            return YES;
        }
        pos += dataSize;
    }
    return NO;
}

@interface NMLZipEntry : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic) uint16_t flags;
@property(nonatomic) uint16_t method;
@property(nonatomic) uint32_t crc;
@property(nonatomic) uint64_t compressedSize;
@property(nonatomic) uint64_t uncompressedSize;
@property(nonatomic) uint64_t localOffset;
@property(nonatomic) BOOL directory;
@end

@implementation NMLZipEntry
@end

@interface NMLZipArchive ()
@property(nonatomic, strong) NSURL *url;
@property(nonatomic, strong) NSFileHandle *handle;
@property(nonatomic, strong) NSArray<NMLZipEntry *> *entries;
@property(nonatomic, strong) NSDictionary<NSString *, NMLZipEntry *> *entriesByName;
@property(nonatomic) unsigned long long fileSize;
@property(nonatomic) unsigned long long directoryOffset;
@end

@implementation NMLZipArchive

+ (instancetype)archiveWithURL:(NSURL *)url error:(NSError **)error {
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingFromURL:url error:error];
    if (!handle) return nil;
    unsigned long long fileSize = 0;
    if (![handle seekToEndReturningOffset:&fileSize error:error]) return nil;
    if (fileSize < 22) {
        if (error) *error = NMLZipError(1, @"Archive is too small.");
        return nil;
    }

    int fd = handle.fileDescriptor;
    unsigned long long tailLength = MIN(fileSize, 22ull + 65535ull);
    NSData *tail = NMLPReadData(fd, (NSUInteger)tailLength, fileSize - tailLength, error);
    if (!tail || tail.length != tailLength) {
        if (error && !*error) *error = NMLZipError(4, @"Could not read archive trailer.");
        return nil;
    }
    const uint8_t *tailBytes = static_cast<const uint8_t *>(tail.bytes);
    BOOL foundEOCD = NO;
    BOOL sawUnsupportedEOCD = NO;
    unsigned long long directoryBoundOffset = 0;
    uint64_t entryCount = 0;
    uint64_t directorySize = 0;
    uint64_t directoryOffset = 0;

    for (NSInteger i = (NSInteger)tail.length - 22; i >= 0; i--) {
        if (NMLLE32(tailBytes + i) != 0x06054b50) continue;
        const uint8_t *end = tailBytes + i;
        uint16_t commentLength = NMLLE16(end + 20);
        if ((NSUInteger)i + 22u + commentLength != tail.length) continue;

        unsigned long long endOffset = fileSize - tailLength + (NSUInteger)i;
        uint16_t disk = NMLLE16(end + 4);
        uint16_t directoryDisk = NMLLE16(end + 6);
        uint16_t entriesOnDisk16 = NMLLE16(end + 8);
        uint16_t entryCount16 = NMLLE16(end + 10);
        uint32_t directorySize32 = NMLLE32(end + 12);
        uint32_t directoryOffset32 = NMLLE32(end + 16);

        if (disk == UINT16_MAX || directoryDisk == UINT16_MAX ||
            entriesOnDisk16 == UINT16_MAX || entryCount16 == UINT16_MAX ||
            directorySize32 == UINT32_MAX || directoryOffset32 == UINT32_MAX) {
            uint8_t locator[20];
            uint8_t zip64End[56];
            if (endOffset >= 20 && NMLPReadExact(fd, locator, sizeof(locator), endOffset - 20, nil) &&
                NMLLE32(locator) == 0x07064b50) {
                uint32_t locatorDisk = NMLLE32(locator + 4);
                uint64_t zip64Offset = NMLLE64(locator + 8);
                uint32_t totalDisks = NMLLE32(locator + 16);
                if (locatorDisk == 0 && (totalDisks == 0 || totalDisks == 1) &&
                    zip64Offset <= endOffset - 20 && endOffset - 20 - zip64Offset >= sizeof(zip64End) &&
                    NMLPReadExact(fd, zip64End, sizeof(zip64End), zip64Offset, nil) &&
                    NMLLE32(zip64End) == 0x06064b50) {
                    uint32_t zDisk = NMLLE32(zip64End + 16);
                    uint32_t zDirDisk = NMLLE32(zip64End + 20);
                    uint64_t zEntriesOnDisk = NMLLE64(zip64End + 24);
                    uint64_t zEntryCount = NMLLE64(zip64End + 32);
                    uint64_t zDirSize = NMLLE64(zip64End + 40);
                    uint64_t zDirOffset = NMLLE64(zip64End + 48);
                    if (zDisk == 0 && zDirDisk == 0 && zEntriesOnDisk == zEntryCount &&
                        zDirOffset <= zip64Offset && zDirSize <= zip64Offset - zDirOffset) {
                        entryCount = zEntryCount;
                        directorySize = zDirSize;
                        directoryOffset = zDirOffset;
                        directoryBoundOffset = zip64Offset;
                        foundEOCD = YES;
                        break;
                    }
                }
            }
            sawUnsupportedEOCD = YES;
            continue;
        }

        if (disk || directoryDisk || entriesOnDisk16 != entryCount16) {
            sawUnsupportedEOCD = YES;
            continue;
        }
        if ((unsigned long long)directoryOffset32 + directorySize32 > endOffset) continue;

        if (entryCount16 > 0) {
            uint8_t firstSig[4];
            if (directorySize32 < 46 || !NMLPReadExact(fd, firstSig, sizeof(firstSig), directoryOffset32, nil) ||
                NMLLE32(firstSig) != 0x02014b50) {
                continue;
            }
        }
        entryCount = entryCount16;
        directorySize = directorySize32;
        directoryOffset = directoryOffset32;
        directoryBoundOffset = endOffset;
        foundEOCD = YES;
        break;
    }

    if (!foundEOCD) {
        if (error) {
            *error = sawUnsupportedEOCD
                ? NMLZipError(3, @"Multi-disk and oversized ZIP64 archives are not supported.")
                : NMLZipError(2, @"ZIP end-of-directory record is missing.");
        }
        return nil;
    }
    if (entryCount > NMLMaximumZipEntryCount) {
        if (error) *error = NMLZipError(18, @"Archive contains too many entries.");
        return nil;
    }
    if (directorySize > NMLMaximumExpandedArchiveSize) {
        if (error) *error = NMLZipError(20, @"Archive directory exceeds supported bounds.");
        return nil;
    }

    uint64_t cursor = 0;
    NSMutableArray<NMLZipEntry *> *entries = [NSMutableArray arrayWithCapacity:(NSUInteger)entryCount];
    NSMutableDictionary<NSString *, NMLZipEntry *> *byName = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *normalizedNames = [NSMutableSet setWithCapacity:(NSUInteger)entryCount];
    unsigned long long expandedSize = 0;
    NSUInteger nameBytes = 0;
    NSError *directoryError = nil;
    for (NSUInteger index = 0; index < entryCount; index++) {
        @autoreleasepool {
            if (directorySize - cursor < 46) {
                directoryError = NMLZipError(5, @"ZIP directory is malformed.");
                break;
            }
            uint8_t bytes[46];
            if (!NMLPReadExact(fd, bytes, sizeof(bytes), directoryOffset + cursor, &directoryError) ||
                NMLLE32(bytes) != 0x02014b50) {
                if (!directoryError) directoryError = NMLZipError(5, @"ZIP directory is malformed.");
                break;
            }
            uint16_t flags = NMLLE16(bytes + 8);
            uint16_t method = NMLLE16(bytes + 10);
            uint16_t nameLength = NMLLE16(bytes + 28);
            uint16_t extraLength = NMLLE16(bytes + 30);
            uint16_t commentLength = NMLLE16(bytes + 32);
            uint16_t diskStart16 = NMLLE16(bytes + 34);
            uint64_t recordLength = 46ull + nameLength + extraLength + commentLength;
            if (recordLength > directorySize - cursor) {
                directoryError = NMLZipError(6, @"ZIP entry exceeds the directory boundary.");
                break;
            }
            nameBytes += nameLength;
            if (nameBytes > NMLMaximumZipNameBytes) {
                directoryError = NMLZipError(23, @"Archive entry names exceed the supported limit.");
                break;
            }
            NSData *nameData = NMLPReadData(fd, nameLength, directoryOffset + cursor + 46, &directoryError);
            if (!nameData || nameData.length != nameLength) {
                if (!directoryError) directoryError = NMLZipError(4, @"Could not read ZIP directory.");
                break;
            }
            NSString *name = [[NSString alloc] initWithData:nameData encoding:NSUTF8StringEncoding];
            if (!name && !(flags & (1u << 11))) {
                name = [[NSString alloc] initWithData:nameData encoding:NSISOLatin1StringEncoding];
            }
            name = [name stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
            if (!name.length || !NMLSafeArchiveName(name) || (flags & 1u) || (method != 0 && method != 8)) {
                directoryError = NMLZipError(7, @"Archive has an encrypted, unnamed, or unsupported entry.");
                break;
            }
            NSString *precomposed = [name precomposedStringWithCanonicalMapping];
            if ([precomposed hasSuffix:@"/"]) {
                precomposed = [precomposed substringToIndex:precomposed.length - 1];
            }
            NSString *lowerKey = precomposed.lowercaseString;
            NSString *foldedKey = [precomposed stringByFoldingWithOptions:NSCaseInsensitiveSearch locale:nil];
            if ([normalizedNames containsObject:lowerKey] || [normalizedNames containsObject:foldedKey]) {
                directoryError = NMLZipError(19,
                    NMLFormat(@"Archive contains a duplicate path: %@", name));
                break;
            }
            [normalizedNames addObject:lowerKey];
            [normalizedNames addObject:foldedKey];

            uint32_t compressed32 = NMLLE32(bytes + 20);
            uint32_t uncompressed32 = NMLLE32(bytes + 24);
            uint32_t localOffset32 = NMLLE32(bytes + 42);
            uint64_t compressedSize = compressed32;
            uint64_t uncompressedSize = uncompressed32;
            uint64_t localOffset = localOffset32;
            uint32_t diskStart = diskStart16;

            BOOL needUncompressed = uncompressed32 == UINT32_MAX;
            BOOL needCompressed = compressed32 == UINT32_MAX;
            BOOL needOffset = localOffset32 == UINT32_MAX;
            BOOL needDisk = diskStart16 == UINT16_MAX;
            if (needUncompressed || needCompressed || needOffset || needDisk) {
                NSData *extraData = extraLength
                    ? NMLPReadData(fd, extraLength, directoryOffset + cursor + 46 + nameLength, &directoryError)
                    : nil;
                if (!extraData || extraData.length != extraLength ||
                    !NMLParseZip64ExtraField(static_cast<const uint8_t *>(extraData.bytes), extraLength,
                                             &uncompressedSize, needUncompressed,
                                             &compressedSize, needCompressed,
                                             &localOffset, needOffset,
                                             &diskStart, needDisk)) {
                    if (!directoryError) {
                        directoryError = NMLZipError(3, @"ZIP64 entry metadata is missing or malformed.");
                    }
                    break;
                }
            }
            if (diskStart != 0) {
                directoryError = NMLZipError(3, @"Multi-disk archives are not supported.");
                break;
            }

            NMLZipEntry *entry = [NMLZipEntry new];
            entry.name = name;
            entry.flags = flags;
            entry.method = method;
            entry.crc = NMLLE32(bytes + 16);
            entry.compressedSize = compressedSize;
            entry.uncompressedSize = uncompressedSize;
            entry.localOffset = localOffset;
            entry.directory = [name hasSuffix:@"/"];
            if (entry.localOffset >= directoryOffset ||
                entry.localOffset >= directoryBoundOffset ||
                entry.compressedSize > directoryOffset - entry.localOffset ||
                entry.uncompressedSize > NMLMaximumExpandedArchiveSize ||
                expandedSize > NMLMaximumExpandedArchiveSize - entry.uncompressedSize) {
                directoryError = NMLZipError(20, @"Archive data is outside its bounds or expands beyond 2 GB.");
                break;
            }
            expandedSize += entry.uncompressedSize;
            [entries addObject:entry];
            byName[name] = entry;
            cursor += recordLength;
        }
    }

    if (directoryError) {
        if (error) *error = directoryError;
        return nil;
    }

    NMLZipArchive *archive = [NMLZipArchive new];
    archive.url = url;
    archive.handle = handle;
    archive.entries = entries;
    archive.entriesByName = byName;
    archive.fileSize = fileSize;
    archive.directoryOffset = directoryOffset;
    return archive;
}

- (NSArray<NSString *> *)entryNames {
    return [self.entries valueForKey:@"name"];
}

- (unsigned long long)dataOffsetForEntry:(NMLZipEntry *)entry error:(NSError **)error {
    uint8_t bytes[30];
    if (!NMLPReadExact(self.handle.fileDescriptor, bytes, sizeof(bytes), entry.localOffset, error) ||
        NMLLE32(bytes) != 0x04034b50) {
        if (error && !*error) *error = NMLZipError(8, @"ZIP local header is malformed.");
        return ULLONG_MAX;
    }
    uint16_t localFlags = NMLLE16(bytes + 6);
    uint16_t localMethod = NMLLE16(bytes + 8);
    unsigned long long headerSize = 30ull + NMLLE16(bytes + 26) + NMLLE16(bytes + 28);
    if (entry.localOffset > self.directoryOffset || headerSize > self.directoryOffset - entry.localOffset) {
        if (error) *error = NMLZipError(21, @"ZIP entry data is outside the archive boundary.");
        return ULLONG_MAX;
    }
    unsigned long long offset = entry.localOffset + headerSize;
    if ((localFlags & 1u) || localMethod != entry.method || offset > self.directoryOffset ||
        entry.compressedSize > self.directoryOffset - offset || offset > self.fileSize ||
        entry.compressedSize > self.fileSize - offset) {
        if (error) *error = NMLZipError(21, @"ZIP entry data is outside the archive boundary.");
        return ULLONG_MAX;
    }
    return offset;
}

- (BOOL)readEntry:(NMLZipEntry *)entry operation:(NSProgress *)operation
          consume:(BOOL (^)(NSData *))consume error:(NSError **)error {
    unsigned long long offset = [self dataOffsetForEntry:entry error:error];
    if (offset == ULLONG_MAX) return NO;

    BOOL stored = entry.method == 0;
    z_stream stream = {};
    if ((stored && entry.compressedSize != entry.uncompressedSize) ||
        (!stored && inflateInit2(&stream, -MAX_WBITS) != Z_OK)) {
        if (error) *error = NMLZipError(15, @"Invalid ZIP entry encoding.");
        return NO;
    }

    int fd = self.handle.fileDescriptor;
    unsigned long long readOffset = offset;
    unsigned long long remaining = entry.compressedSize;
    unsigned long long written = 0;
    uint32_t checksum = (uint32_t)crc32(0, Z_NULL, 0);
    BOOL ok = YES;
    BOOL ended = stored;
    uint8_t inputBuffer[NMLZipChunkSize];
    uint8_t buffer[NMLZipChunkSize];
    NSError *readError = nil;
    while (ok && remaining) {
        @autoreleasepool {
            if (NMLInstallationCancelled(operation, &readError)) { ok = NO; break; }
            NSUInteger amount = (NSUInteger)MIN((unsigned long long)NMLZipChunkSize, remaining);
            if (!NMLPReadExact(fd, inputBuffer, amount, readOffset, &readError)) { ok = NO; break; }
            readOffset += amount;
            remaining -= amount;
            if (stored) {
                ok = consume([NSData dataWithBytesNoCopy:inputBuffer length:amount freeWhenDone:NO]);
                checksum = (uint32_t)crc32(checksum, inputBuffer, (uInt)amount);
                written += amount;
                continue;
            }

            stream.next_in = inputBuffer;
            stream.avail_in = (uInt)amount;
            do {
                @autoreleasepool {
                    if (NMLInstallationCancelled(operation, &readError)) { ok = NO; break; }
                    stream.next_out = buffer;
                    stream.avail_out = (uInt)sizeof(buffer);
                    uInt previousInput = stream.avail_in;
                    int status = inflate(&stream, Z_NO_FLUSH);
                    NSUInteger produced = sizeof(buffer) - stream.avail_out;
                    ended = status == Z_STREAM_END;
                    if ((!ended && status != Z_OK && status != Z_BUF_ERROR) ||
                        produced > entry.uncompressedSize - written) {
                        ok = NO;
                        break;
                    }
                    if (produced) {
                        ok = consume([NSData dataWithBytesNoCopy:buffer length:produced freeWhenDone:NO]);
                        checksum = (uint32_t)crc32(checksum, buffer, (uInt)produced);
                        written += produced;
                    }
                    if (ended) {
                        if (remaining || stream.avail_in) ok = NO;
                        break;
                    }
                    if (!produced && stream.avail_in == previousInput) {
                        if (stream.avail_in) ok = NO;
                        break;
                    }
                }
            } while (ok && (stream.avail_in || !stream.avail_out));
        }
    }
    if (!stored) inflateEnd(&stream);
    if (!ok || !ended || written != entry.uncompressedSize || checksum != entry.crc) {
        if (error) *error = readError ?: NMLZipError(15, NMLFormat(@"Could not read %@", entry.name));
        return NO;
    }
    return YES;
}

- (NSData *)dataForEntry:(NSString *)name maximumSize:(NSUInteger)maximumSize error:(NSError **)error {
    NMLZipEntry *entry = self.entriesByName[name];
    if (!entry || entry.directory) {
        if (error) *error = NMLZipError(9, NMLFormat(@"Missing archive entry: %@", name));
        return nil;
    }
    if (entry.uncompressedSize > maximumSize ||
        (entry.compressedSize > maximumSize && entry.compressedSize - maximumSize > NMLZipChunkSize)) {
        if (error) *error = NMLZipError(10, NMLFormat(@"Archive entry is too large: %@", name));
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithCapacity:(NSUInteger)entry.uncompressedSize];
    return [self readEntry:entry operation:nil consume:^BOOL(NSData *chunk) {
        [data appendData:chunk];
        return YES;
    } error:error] ? data : nil;
}

- (BOOL)extractEntry:(NMLZipEntry *)entry toURL:(NSURL *)destination operation:(NSProgress *)operation error:(NSError **)error {
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager createFileAtPath:destination.path contents:nil attributes:nil]) {
        if (error) *error = NMLZipError(15, NMLFormat(@"Could not create %@", entry.name));
        return NO;
    }
    NSFileHandle *output = [NSFileHandle fileHandleForWritingToURL:destination error:error];
    if (!output) {
        [manager removeItemAtURL:destination error:nil];
        return NO;
    }
    __block NSError *writeError = nil;
    NSError *readError = nil;
    BOOL ok = [self readEntry:entry operation:operation consume:^BOOL(NSData *chunk) {
        return [output writeData:chunk error:&writeError];
    } error:&readError];
    if (!ok && error) *error = writeError ?: readError;
    [output closeFile];
    if (!ok) [manager removeItemAtURL:destination error:nil];
    return ok;
}

- (BOOL)extractToDirectory:(NSURL *)directory
             skippingRoots:(NSSet<NSString *> *)skippingRoots
                   progress:(void (^)(unsigned long long, unsigned long long))progress
                      error:(NSError **)error {
    return [self extractToDirectory:directory skippingRoots:skippingRoots operation:nil progress:progress error:error];
}

- (BOOL)extractToDirectory:(NSURL *)directory
             skippingRoots:(NSSet<NSString *> *)skippingRoots
                 operation:(NSProgress *)operation
                   progress:(void (^)(unsigned long long, unsigned long long))progress
                      error:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    NSString *rootPath = directory.URLByStandardizingPath.path;
    NSMutableSet *excluded = [NSMutableSet set];
    for (NSString *root in skippingRoots) [excluded addObject:NMLASCIIUppercase(root)];
    unsigned long long total = 0;
    for (NMLZipEntry *entry in self.entries) {
        if (NMLInstallationCancelled(operation, error)) return NO;
        NSString *first = NMLArchiveRootKey(entry.name);
        if (![excluded containsObject:first]) total += entry.uncompressedSize;
    }
    NSNumber *availableCapacity = nil;
    [directory getResourceValue:&availableCapacity
                         forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
    if (availableCapacity && total > availableCapacity.unsignedLongLongValue) {
        if (error) *error = NMLZipError(22, @"There is not enough free space to extract this archive.");
        return NO;
    }
    unsigned long long completed = 0;
    for (NMLZipEntry *entry in self.entries) {
        if (NMLInstallationCancelled(operation, error)) return NO;
        NSString *first = NMLArchiveRootKey(entry.name);
        if ([excluded containsObject:first]) continue;
        if (!NMLSafeArchiveName(entry.name)) {
            if (error) *error = NMLZipError(16, NMLFormat(@"Unsafe archive path: %@", entry.name));
            return NO;
        }
        NSURL *destination = [[directory URLByAppendingPathComponent:entry.name] URLByStandardizingPath];
        NSString *path = destination.path;
        if (![path isEqualToString:rootPath] && ![path hasPrefix:[rootPath stringByAppendingString:@"/"]]) {
            if (error) *error = NMLZipError(17, @"Archive entry escapes the installation directory.");
            return NO;
        }
        if (entry.directory) {
            if (![fm createDirectoryAtURL:destination withIntermediateDirectories:YES attributes:nil error:error]) return NO;
        } else {
            NSURL *parent = [destination URLByDeletingLastPathComponent];
            if (![fm createDirectoryAtURL:parent withIntermediateDirectories:YES attributes:nil error:error]) return NO;
            if (![self extractEntry:entry toURL:destination operation:operation error:error]) return NO;
        }
        completed += entry.uncompressedSize;
        if (progress) progress(completed, total);
    }
    return YES;
}

@end