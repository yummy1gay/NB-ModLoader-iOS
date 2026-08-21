#import "NMLZipArchive.h"
#import <limits.h>
#import <zlib.h>

static NSString *const NMLZipErrorDomain = @"nml.zip";
static const NSUInteger NMLMaximumZipEntryCount = 20000;
static const unsigned long long NMLMaximumExpandedArchiveSize = 2ull * 1024 * 1024 * 1024;

static uint16_t NMLLE16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint32_t NMLLE32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static NSError *NMLZipError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:NMLZipErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: description}];
}

static BOOL NMLSafeArchiveName(NSString *name) {
    if ([name hasPrefix:@"/"] || [name containsString:@":"] ||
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

@interface NMLZipEntry : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic) uint16_t flags;
@property(nonatomic) uint16_t method;
@property(nonatomic) uint32_t crc;
@property(nonatomic) uint32_t compressedSize;
@property(nonatomic) uint32_t uncompressedSize;
@property(nonatomic) uint32_t localOffset;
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
    NSNumber *sizeNumber = nil;
    [url getResourceValue:&sizeNumber forKey:NSURLFileSizeKey error:error];
    unsigned long long fileSize = sizeNumber.unsignedLongLongValue;
    if (fileSize < 22) {
        if (error) *error = NMLZipError(1, @"Archive is too small.");
        return nil;
    }

    unsigned long long tailLength = MIN(fileSize, 22ull + 65535ull);
    if (![handle seekToOffset:fileSize - tailLength error:error]) return nil;
    NSData *tail = [handle readDataUpToLength:(NSUInteger)tailLength error:error];
    if (!tail) return nil;
    const uint8_t *tailBytes = static_cast<const uint8_t *>(tail.bytes);
    NSInteger eocd = -1;
    for (NSInteger i = (NSInteger)tail.length - 22; i >= 0; i--) {
        if (NMLLE32(tailBytes + i) == 0x06054b50) { eocd = i; break; }
    }
    if (eocd < 0) {
        if (error) *error = NMLZipError(2, @"ZIP end-of-directory record is missing.");
        return nil;
    }
    const uint8_t *end = tailBytes + eocd;
    uint16_t disk = NMLLE16(end + 4);
    uint16_t directoryDisk = NMLLE16(end + 6);
    uint16_t entriesOnDisk = NMLLE16(end + 8);
    uint16_t entryCount = NMLLE16(end + 10);
    uint32_t directorySize = NMLLE32(end + 12);
    uint32_t directoryOffset = NMLLE32(end + 16);
    if (disk || directoryDisk || entriesOnDisk != entryCount || entryCount == UINT16_MAX ||
        directorySize == UINT32_MAX || directoryOffset == UINT32_MAX ||
        (unsigned long long)directoryOffset + directorySize > fileSize) {
        if (error) *error = NMLZipError(3, @"Multi-disk and ZIP64 archives are not supported.");
        return nil;
    }
    if (entryCount > NMLMaximumZipEntryCount) {
        if (error) *error = NMLZipError(18, @"Archive contains too many entries.");
        return nil;
    }

    if (![handle seekToOffset:directoryOffset error:error]) return nil;
    NSData *directory = [handle readDataUpToLength:directorySize error:error];
    if (!directory || directory.length != directorySize) {
        if (error && !*error) *error = NMLZipError(4, @"Could not read ZIP directory.");
        return nil;
    }
    const uint8_t *bytes = static_cast<const uint8_t *>(directory.bytes);
    NSUInteger cursor = 0;
    NSMutableArray<NMLZipEntry *> *entries = [NSMutableArray arrayWithCapacity:entryCount];
    NSMutableDictionary<NSString *, NMLZipEntry *> *byName = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *normalizedNames = [NSMutableSet setWithCapacity:entryCount];
    unsigned long long expandedSize = 0;
    for (NSUInteger index = 0; index < entryCount; index++) {
        if (cursor + 46 > directory.length || NMLLE32(bytes + cursor) != 0x02014b50) {
            if (error) *error = NMLZipError(5, @"ZIP directory is malformed.");
            return nil;
        }
        uint16_t flags = NMLLE16(bytes + cursor + 8);
        uint16_t method = NMLLE16(bytes + cursor + 10);
        uint16_t nameLength = NMLLE16(bytes + cursor + 28);
        uint16_t extraLength = NMLLE16(bytes + cursor + 30);
        uint16_t commentLength = NMLLE16(bytes + cursor + 32);
        NSUInteger recordLength = 46u + nameLength + extraLength + commentLength;
        if (cursor + recordLength > directory.length) {
            if (error) *error = NMLZipError(6, @"ZIP entry exceeds the directory boundary.");
            return nil;
        }
        NSData *nameData = [directory subdataWithRange:NSMakeRange(cursor + 46, nameLength)];
        NSStringEncoding encoding = (flags & (1u << 11)) ? NSUTF8StringEncoding : NSISOLatin1StringEncoding;
        NSString *name = [[NSString alloc] initWithData:nameData encoding:encoding];
        name = [name stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
        if (!name.length || !NMLSafeArchiveName(name) || (flags & 1u) || (method != 0 && method != 8)) {
            if (error) *error = NMLZipError(7, @"Archive has an encrypted, unnamed, or unsupported entry.");
            return nil;
        }
        NSString *normalizedName = [[name precomposedStringWithCanonicalMapping] lowercaseString];
        if ([normalizedName hasSuffix:@"/"]) {
            normalizedName = [normalizedName substringToIndex:normalizedName.length - 1];
        }
        if ([normalizedNames containsObject:normalizedName]) {
            if (error) *error = NMLZipError(19,
                [NSString stringWithFormat:@"Archive contains a duplicate path: %@", name]);
            return nil;
        }
        [normalizedNames addObject:normalizedName];
        NMLZipEntry *entry = [NMLZipEntry new];
        entry.name = name;
        entry.flags = flags;
        entry.method = method;
        entry.crc = NMLLE32(bytes + cursor + 16);
        entry.compressedSize = NMLLE32(bytes + cursor + 20);
        entry.uncompressedSize = NMLLE32(bytes + cursor + 24);
        entry.localOffset = NMLLE32(bytes + cursor + 42);
        entry.directory = [name hasSuffix:@"/"];
        if (entry.localOffset >= directoryOffset ||
            entry.uncompressedSize > NMLMaximumExpandedArchiveSize ||
            expandedSize > NMLMaximumExpandedArchiveSize - entry.uncompressedSize) {
            if (error) *error = NMLZipError(20, @"Archive data is outside its bounds or expands beyond 2 GB.");
            return nil;
        }
        expandedSize += entry.uncompressedSize;
        [entries addObject:entry];
        byName[name] = entry;
        cursor += recordLength;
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
    if (![self.handle seekToOffset:entry.localOffset error:error]) return ULLONG_MAX;
    NSData *header = [self.handle readDataUpToLength:30 error:error];
    if (!header || header.length != 30 || NMLLE32((const uint8_t *)header.bytes) != 0x04034b50) {
        if (error && !*error) *error = NMLZipError(8, @"ZIP local header is malformed.");
        return ULLONG_MAX;
    }
    const uint8_t *bytes = static_cast<const uint8_t *>(header.bytes);
    uint16_t localFlags = NMLLE16(bytes + 6);
    uint16_t localMethod = NMLLE16(bytes + 8);
    unsigned long long offset = (unsigned long long)entry.localOffset + 30 +
        NMLLE16(bytes + 26) + NMLLE16(bytes + 28);
    if ((localFlags & 1u) || localMethod != entry.method || offset > self.directoryOffset ||
        entry.compressedSize > self.directoryOffset - offset || offset > self.fileSize ||
        entry.compressedSize > self.fileSize - offset) {
        if (error) *error = NMLZipError(21, @"ZIP entry data is outside the archive boundary.");
        return ULLONG_MAX;
    }
    return offset;
}

- (NSData *)dataForEntry:(NSString *)name maximumSize:(NSUInteger)maximumSize error:(NSError **)error {
    NMLZipEntry *entry = self.entriesByName[name];
    if (!entry || entry.directory) {
        if (error) *error = NMLZipError(9, [NSString stringWithFormat:@"Missing archive entry: %@", name]);
        return nil;
    }
    if (entry.uncompressedSize > maximumSize) {
        if (error) *error = NMLZipError(10, [NSString stringWithFormat:@"Archive entry is too large: %@", name]);
        return nil;
    }
    unsigned long long offset = [self dataOffsetForEntry:entry error:error];
    if (offset == ULLONG_MAX) return nil;
    if (![self.handle seekToOffset:offset error:error]) return nil;
    NSData *compressed = [self.handle readDataUpToLength:entry.compressedSize error:error];
    if (!compressed || compressed.length != entry.compressedSize) return nil;

    NSMutableData *output = [NSMutableData dataWithLength:entry.uncompressedSize];
    if (entry.method == 0) {
        if (entry.compressedSize != entry.uncompressedSize) {
            if (error) *error = NMLZipError(11, @"Stored ZIP entry has inconsistent sizes.");
            return nil;
        }
        [output replaceBytesInRange:NSMakeRange(0, output.length) withBytes:compressed.bytes];
    } else {
        z_stream stream = {};
        stream.next_in = (Bytef *)compressed.bytes;
        stream.avail_in = (uInt)compressed.length;
        stream.next_out = (Bytef *)output.mutableBytes;
        stream.avail_out = (uInt)output.length;
        if (inflateInit2(&stream, -MAX_WBITS) != Z_OK || inflate(&stream, Z_FINISH) != Z_STREAM_END) {
            inflateEnd(&stream);
            if (error) *error = NMLZipError(12, [NSString stringWithFormat:@"Could not inflate %@", name]);
            return nil;
        }
        inflateEnd(&stream);
        if (stream.total_out != entry.uncompressedSize) {
            if (error) *error = NMLZipError(13, @"Inflated ZIP entry has an unexpected size.");
            return nil;
        }
    }
    if ((uint32_t)crc32(0, (const Bytef *)output.bytes, (uInt)output.length) != entry.crc) {
        if (error) *error = NMLZipError(14, [NSString stringWithFormat:@"CRC check failed for %@", name]);
        return nil;
    }
    return output;
}

- (BOOL)extractEntry:(NMLZipEntry *)entry toURL:(NSURL *)destination error:(NSError **)error {
    unsigned long long offset = [self dataOffsetForEntry:entry error:error];
    if (offset == ULLONG_MAX) return NO;
    if (![self.handle seekToOffset:offset error:error]) return NO;
    [[NSFileManager defaultManager] createFileAtPath:destination.path contents:nil attributes:nil];
    NSFileHandle *output = [NSFileHandle fileHandleForWritingToURL:destination error:error];
    if (!output) return NO;

    const NSUInteger chunkSize = 64 * 1024;
    unsigned long long remaining = entry.compressedSize;
    uint32_t checksum = crc32(0, Z_NULL, 0);
    unsigned long long written = 0;
    BOOL ok = YES;
    BOOL streamEnded = entry.method == 0;
    z_stream stream = {};
    if (entry.method == 8 && inflateInit2(&stream, -MAX_WBITS) != Z_OK) ok = NO;

    while (ok && remaining > 0) {
        NSUInteger amount = (NSUInteger)MIN((unsigned long long)chunkSize, remaining);
        NSData *input = [self.handle readDataUpToLength:amount error:error];
        if (!input || input.length != amount) { ok = NO; break; }
        remaining -= input.length;
        if (entry.method == 0) {
            if (written > entry.uncompressedSize || input.length > entry.uncompressedSize - written) { ok = NO; break; }
            if (![output writeData:input error:error]) { ok = NO; break; }
            checksum = crc32(checksum, (const Bytef *)input.bytes, (uInt)input.length);
            written += input.length;
            continue;
        }

        stream.next_in = (Bytef *)input.bytes;
        stream.avail_in = (uInt)input.length;
        do {
            uint8_t buffer[64 * 1024];
            stream.next_out = buffer;
            stream.avail_out = (uInt)sizeof(buffer);
            int status = inflate(&stream, remaining == 0 ? Z_FINISH : Z_NO_FLUSH);
            if (status != Z_OK && status != Z_STREAM_END && !(status == Z_BUF_ERROR && remaining == 0)) {
                ok = NO;
                break;
            }
            NSUInteger produced = sizeof(buffer) - stream.avail_out;
            if (produced) {
                if (written > entry.uncompressedSize || produced > entry.uncompressedSize - written) { ok = NO; break; }
                NSData *data = [NSData dataWithBytes:buffer length:produced];
                if (![output writeData:data error:error]) { ok = NO; break; }
                checksum = crc32(checksum, buffer, (uInt)produced);
                written += produced;
            }
            if (status == Z_STREAM_END) { streamEnded = YES; break; }
        } while (stream.avail_in > 0 || (remaining == 0 && stream.avail_out == 0));
        if (streamEnded && (remaining != 0 || stream.avail_in != 0)) ok = NO;
    }
    if (entry.method == 8) inflateEnd(&stream);
    [output closeFile];
    if (!ok || !streamEnded || written != entry.uncompressedSize || checksum != entry.crc) {
        [[NSFileManager defaultManager] removeItemAtURL:destination error:nil];
        if (error && !*error) *error = NMLZipError(15, [NSString stringWithFormat:@"Could not extract %@", entry.name]);
        return NO;
    }
    return YES;
}

- (BOOL)extractToDirectory:(NSURL *)directory
             skippingRoots:(NSSet<NSString *> *)skippingRoots
                   progress:(void (^)(unsigned long long, unsigned long long))progress
                      error:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    NSString *rootPath = directory.URLByStandardizingPath.path;
    unsigned long long total = 0;
    for (NMLZipEntry *entry in self.entries) {
        NSString *first = [entry.name componentsSeparatedByString:@"/"].firstObject;
        if (![skippingRoots containsObject:first]) total += entry.uncompressedSize;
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
        NSString *first = [entry.name componentsSeparatedByString:@"/"].firstObject;
        if ([skippingRoots containsObject:first]) continue;
        if (!NMLSafeArchiveName(entry.name)) {
            if (error) *error = NMLZipError(16, [NSString stringWithFormat:@"Unsafe archive path: %@", entry.name]);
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
            if (![self extractEntry:entry toURL:destination error:error]) return NO;
        }
        completed += entry.uncompressedSize;
        if (progress) progress(completed, total);
    }
    return YES;
}

@end