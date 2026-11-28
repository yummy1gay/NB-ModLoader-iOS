#import "NMLJarSignatureVerifier.h"
#import "NMLLocalization.h"
#import "NMLZipArchive.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#include <cstring>
#include <vector>

static NSString *const NMLSignatureErrorDomain = @"nml.signature";

static NSError *NMLSignatureError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:NMLSignatureErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: NMLText(description)}];
}

static NSString *const NMLAuthorityCertificateBase64 =
@"MIIFxTCCA62gAwIBAgIUCrm425G+0rthZXt6JkbBmGx3VeQwDQYJKoZIhvcNAQELBQAwcjELMAkGA1UEBhMCRkkxEjAQBgNVBAgMCVNvbWV3aGVyZTELMAkGA1UECgwCTlQxIDAeBgNVBAsMF05UIGNsaWVudCBtb2RpZmljYXRpb25zMSAwHgYDVQQDDBdOVCBjbGllbnQgbW9kaWZpY2F0aW9uczAeFw0yNDA1MDEyMDIxMTBaFw0zNDA0MjkyMDIxMTBaMHIxCzAJBgNVBAYTAkZJMRIwEAYDVQQIDAlTb21ld2hlcmUxCzAJBgNVBAoMAk5UMSAwHgYDVQQLDBdOVCBjbGllbnQgbW9kaWZpY2F0aW9uczEgMB4GA1UEAwwXTlQgY2xpZW50IG1vZGlmaWNhdGlvbnMwggIiMA0GCSqGSIb3DQEBAQUAA4ICDwAwggIKAoICAQDBtay8rctQaW2xSQhwVd1pVWnvH1cDgsEhiXb/DZOl+z/b/xZqsroBQyU3u8RUGb+PnpbRn2j/3P+gwF7l6Xd+hVWx1/KtUg5rfz7M7pE9hTTjsZrukd1RBeDoib74EFR/JCPANDq+k4WuNJZbxflo7tevxttF0oHTcwzU5KpzijMJ4TpXYZ887RIT8BYXoycozN27AkHwEsSRBvM57GbnE3Ple8Qq0OfIUVpI/PRrtb2Mrqb9QiqTF70j7+QlsFF1c1KjGuiujcV3g38HmbbXJ6s7oGRXsXlX9qapqLP6ug2tvjUCr+t8bZJMWHZp+CopvGrI9tPn5WwavMU53p0hMLOgOyysgTw+qkrZtDYDSsSVnXcT2Fn2T00/nl2CYSgM3yZHCTKuUuXhgJ5HnUg5hewEOzZnVBTXHU95sozbhXhpCm2cZaLBDmNxrreOOEj6dSXU4TNCXoAhS9UotcN2ctxj3eE183LzY04FdJSd+gtl4tS736LFceRXZ2ggjd+KgLcOyKwtmHna+mN18jEpTKK3hqN+W+GmhVFhkx9XwpOqEiM6d4wmNBqZeS/tnVW+2+edr9+g1KOXCLU8ZTeR4OXQETebJHLcFkHBjuS2F9Oc+/A8aL0DCkUDXAxmpUpBEdr/fIodTbBohD/Co7dP914cTL96YbUbiVeYwytcLwIDAQABo1MwUTAdBgNVHQ4EFgQUkdFKeVTiDNorXMz4DJ5vLgE6cXQwHwYDVR0jBBgwFoAUkdFKeVTiDNorXMz4DJ5vLgE6cXQwDwYDVR0TAQH/BAUwAwEB/zANBgkqhkiG9w0BAQsFAAOCAgEAZBOQW10ZYSL+igM0UUO+FmrFgplox2mVgblZ9R68NzX/vHn14oyOwS7qUyQ3gKrGHJdOmWycHD0A8tJeLOdAie2F6A4iOXs+1eR+LYmfy6V/Hn7najArurKx5zCQy7GpOVWnlg6YXwXxHxkvbCJVF4XNuVdv6u0nBQneFkiXCwTypMBYybNZSLv2Pa6SNeXLf6l7i/I0dmqFZGaKIch8P3JB4jCjtKtVeG8LPCKkB0SnvukRPVjeqDiM+ywkQClqC3+Vl3mH2Iz6PNJpAPpnDIFPo8VTg9QIb4pxr9VLs5L1OV+XuQpBvjFcyiU0vxrRoavRdT4u6hiRQAdHd3x4HwoMIhMQZP6dfMypkgjp+KSqw2Nvu+nh5ssbGneMW6EBWDnJxZM6IpLIVnvc7KvTyfrucAmdB/wwEDql9E2B6Hd48BCYm3VkQZ2j2d+6YyGGM9Ev+y5ZKmoYCryfgMklH642et1A5TK/c13cWcKnFQfZpR4k2PvDbGJic4aZQL/UgKcP0LFYPit1nkvfLCuaGBKzGkbqwgR60X+/6E+75WZIesnB1CYPnXPQisfJlRLuDqMue5XkI/jOiPkIF3v4NZr8O934iqoPJaswBRmE+DBgdHTlTj6JWqw05reUR/98nM6y+HQckgtvrrvojxJ2HWw+iLFYyTRMX5khKDPaEkc=";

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

static BOOL NMLIsDirectMetaInfChild(NSString *upper) {
    if (upper.length <= 9 || ![upper hasPrefix:@"META-INF/"]) return NO;
    return [upper rangeOfString:@"/" options:0 range:NSMakeRange(9, upper.length - 9)].location == NSNotFound;
}

static NSString *NMLMetaInfSignatureBaseName(NSString *upper, NSString *suffix) {
    if (!NMLIsDirectMetaInfChild(upper) || ![upper hasSuffix:suffix]) return nil;
    NSUInteger baseLength = upper.length - suffix.length;
    if (baseLength <= 9) return nil;
    return [upper substringToIndex:baseLength];
}

static NSDictionary<NSString *, NSString *> *NMLParseManifestSection(const std::vector<std::vector<uint8_t>> &lines) {
    NSMutableDictionary<NSString *, NSString *> *attributes = [NSMutableDictionary dictionary];
    for (const std::vector<uint8_t> &rawLine : lines) {
        NSString *line = [[NSString alloc] initWithBytes:rawLine.data()
                                                  length:rawLine.size()
                                                encoding:NSUTF8StringEncoding];
        if (!line) return nil;
        NSRange separator = [line rangeOfString:@":"];
        if (separator.location == NSNotFound || separator.location == 0) return nil;
        NSString *key = [line substringToIndex:separator.location];
        NSUInteger valueStart = NSMaxRange(separator);
        if (valueStart < line.length && [line characterAtIndex:valueStart] == ' ') {
            valueStart++;
        }
        NSString *value = valueStart < line.length ? [line substringFromIndex:valueStart] : @"";
        attributes[key] = value;
    }
    return attributes;
}

static NSArray<NSDictionary<NSString *, NSString *> *> *NMLManifestSections(NSData *data) {
    if (!data) return nil;
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    size_t length = data.length;
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *sections = [NSMutableArray array];
    std::vector<std::vector<uint8_t>> currentLines;

    size_t i = 0;
    while (i < length) {
        size_t lineStart = i;
        while (i < length && bytes[i] != '\r' && bytes[i] != '\n') i++;
        size_t lineLength = i - lineStart;
        if (i < length) {
            if (bytes[i] == '\r' && i + 1 < length && bytes[i + 1] == '\n') i += 2;
            else i += 1;
        }

        if (lineLength == 0) {
            if (!currentLines.empty()) {
                NSDictionary<NSString *, NSString *> *parsed = NMLParseManifestSection(currentLines);
                if (!parsed) return nil;
                [sections addObject:parsed];
                currentLines.clear();
            }
            continue;
        }

        if (bytes[lineStart] == ' ') {
            if (currentLines.empty()) return nil;
            currentLines.back().insert(currentLines.back().end(),
                                       bytes + lineStart + 1,
                                       bytes + lineStart + lineLength);
        } else {
            currentLines.emplace_back(bytes + lineStart, bytes + lineStart + lineLength);
        }
    }

    if (!currentLines.empty()) {
        NSDictionary<NSString *, NSString *> *parsed = NMLParseManifestSection(currentLines);
        if (!parsed) return nil;
        [sections addObject:parsed];
    }
    return sections;
}

static NSString *NMLAttributeValue(NSDictionary<NSString *, NSString *> *attributes, NSString *wantedKey) {
    if (!attributes) return nil;
    NSString *value = attributes[wantedKey];
    if (value) return value;
    NSString *wantedUpper = NMLASCIIUppercase(wantedKey);
    for (NSString *key in attributes) {
        if ([NMLASCIIUppercase(key) isEqualToString:wantedUpper]) return attributes[key];
    }
    return nil;
}

enum class NMLCMSDigest { Unsupported, SHA256, SHA384, SHA512 };

static NSData *NMLDigest(NSData *data, NMLCMSDigest algorithm) {
    if (!data) return nil;
    switch (algorithm) {
        case NMLCMSDigest::SHA256: {
            uint8_t digest[CC_SHA256_DIGEST_LENGTH];
            CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
            return [NSData dataWithBytes:digest length:sizeof(digest)];
        }
        case NMLCMSDigest::SHA384: {
            uint8_t digest[CC_SHA384_DIGEST_LENGTH];
            CC_SHA384(data.bytes, (CC_LONG)data.length, digest);
            return [NSData dataWithBytes:digest length:sizeof(digest)];
        }
        case NMLCMSDigest::SHA512: {
            uint8_t digest[CC_SHA512_DIGEST_LENGTH];
            CC_SHA512(data.bytes, (CC_LONG)data.length, digest);
            return [NSData dataWithBytes:digest length:sizeof(digest)];
        }
        default:
            return nil;
    }
}

static NSData *NMLFileDigest(NSURL *url, NMLCMSDigest algorithm, NSProgress *operation, NSError **error) {
    NSInputStream *stream = [NSInputStream inputStreamWithURL:url];
    if (!stream) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOENT
            userInfo:@{NSLocalizedDescriptionKey: NMLFormat(@"Cannot open %@ for hashing", url.lastPathComponent)}];
        return nil;
    }
    [stream open];
    if (stream.streamStatus == NSStreamStatusError) {
        if (error) *error = stream.streamError;
        [stream close];
        return nil;
    }
    uint8_t buffer[64 * 1024];
    CC_SHA256_CTX sha256 = {};
    CC_SHA512_CTX sha512 = {};
    switch (algorithm) {
        case NMLCMSDigest::SHA256: CC_SHA256_Init(&sha256); break;
        case NMLCMSDigest::SHA384: CC_SHA384_Init(&sha512); break;
        case NMLCMSDigest::SHA512: CC_SHA512_Init(&sha512); break;
        default: [stream close]; return nil;
    }
    NSInteger count;
    while ((count = [stream read:buffer maxLength:sizeof(buffer)]) > 0) {
        if (NMLInstallationCancelled(operation, error)) { [stream close]; return nil; }
        switch (algorithm) {
            case NMLCMSDigest::SHA256: CC_SHA256_Update(&sha256, buffer, (CC_LONG)count); break;
            case NMLCMSDigest::SHA384: CC_SHA384_Update(&sha512, buffer, (CC_LONG)count); break;
            case NMLCMSDigest::SHA512: CC_SHA512_Update(&sha512, buffer, (CC_LONG)count); break;
            default: break;
        }
    }
    if (count < 0) { if (error) *error = stream.streamError; [stream close]; return nil; }
    [stream close];
    uint8_t digest[CC_SHA512_DIGEST_LENGTH];
    NSUInteger digestLength = 0;
    switch (algorithm) {
        case NMLCMSDigest::SHA256: CC_SHA256_Final(digest, &sha256); digestLength = CC_SHA256_DIGEST_LENGTH; break;
        case NMLCMSDigest::SHA384: CC_SHA384_Final(digest, &sha512); digestLength = CC_SHA384_DIGEST_LENGTH; break;
        case NMLCMSDigest::SHA512: CC_SHA512_Final(digest, &sha512); digestLength = CC_SHA512_DIGEST_LENGTH; break;
        default: return nil;
    }
    return [NSData dataWithBytes:digest length:digestLength];
}

static NSString *NMLDigestAttribute(NSDictionary<NSString *, NSString *> *attributes, NSString *suffix,
                                    NMLCMSDigest *algorithm) {
    NSArray<NSArray *> *candidates = @[
        @[@"SHA-512", @(static_cast<NSInteger>(NMLCMSDigest::SHA512))],
        @[@"SHA-384", @(static_cast<NSInteger>(NMLCMSDigest::SHA384))],
        @[@"SHA-256", @(static_cast<NSInteger>(NMLCMSDigest::SHA256))]
    ];
    for (NSArray *candidate in candidates) {
        NSString *key = [NSString stringWithFormat:@"%@-Digest%@", candidate[0], suffix ?: @""];
        NSString *value = NMLAttributeValue(attributes, key);
        if (!value) continue;
        if (algorithm) *algorithm = static_cast<NMLCMSDigest>([candidate[1] integerValue]);
        return [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    }
    if (algorithm) *algorithm = NMLCMSDigest::Unsupported;
    return nil;
}

struct NMLDERNode {
    uint8_t tag;
    NSUInteger offset;
    NSUInteger headerLength;
    NSUInteger contentOffset;
    NSUInteger contentLength;

    NSUInteger totalLength() const { return headerLength + contentLength; }
};

static BOOL NMLDERRead(NSData *data, NSUInteger offset, NSUInteger limit, NMLDERNode *result) {
    if (!result || limit > data.length || offset >= limit) return NO;
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    if ((bytes[offset] & 0x1f) == 0x1f) return NO;
    NSUInteger cursor = offset + 1;
    if (cursor >= limit) return NO;
    uint8_t firstLength = bytes[cursor++];
    NSUInteger length = 0;
    if ((firstLength & 0x80) == 0) {
        length = firstLength;
    } else {
        NSUInteger count = firstLength & 0x7f;
        if (count == 0 || count > sizeof(NSUInteger) || cursor + count > limit) return NO;
        for (NSUInteger index = 0; index < count; index++) {
            if (length > (NSUIntegerMax >> 8)) return NO;
            length = (length << 8) | bytes[cursor++];
        }
    }
    if (length > limit - cursor) return NO;
    *result = { bytes[offset], offset, cursor - offset, cursor, length };
    return YES;
}

static BOOL NMLDERChildren(NSData *data, const NMLDERNode &parent, std::vector<NMLDERNode> &children) {
    NSUInteger cursor = parent.contentOffset;
    NSUInteger limit = parent.contentOffset + parent.contentLength;
    while (cursor < limit) {
        NMLDERNode child = {};
        if (!NMLDERRead(data, cursor, limit, &child)) return NO;
        children.push_back(child);
        cursor += child.totalLength();
    }
    return cursor == limit;
}

static NSData *NMLDERData(NSData *data, const NMLDERNode &node, BOOL includeHeader) {
    return [data subdataWithRange:includeHeader
        ? NSMakeRange(node.offset, node.totalLength())
        : NSMakeRange(node.contentOffset, node.contentLength)];
}

static BOOL NMLDEROIDEquals(NSData *data, const NMLDERNode &node, const uint8_t *oid, size_t length) {
    if (node.tag != 0x06 || node.contentLength != length) return NO;
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    return memcmp(bytes + node.contentOffset, oid, length) == 0;
}

static BOOL NMLDERFullEquals(NSData *data, const NMLDERNode &a, const NMLDERNode &b) {
    if (a.totalLength() != b.totalLength()) return NO;
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    return memcmp(bytes + a.offset, bytes + b.offset, a.totalLength()) == 0;
}

static BOOL NMLDERIntegerEquals(NSData *data, const NMLDERNode &a, const NMLDERNode &b) {
    if (a.tag != 0x02 || b.tag != 0x02) return NO;
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    NSUInteger aOffset = a.contentOffset, aLength = a.contentLength;
    NSUInteger bOffset = b.contentOffset, bLength = b.contentLength;
    while (aLength > 1 && bytes[aOffset] == 0) { aOffset++; aLength--; }
    while (bLength > 1 && bytes[bOffset] == 0) { bOffset++; bLength--; }
    return aLength == bLength && memcmp(bytes + aOffset, bytes + bOffset, aLength) == 0;
}

static NMLCMSDigest NMLCMSDigestForAlgorithm(NSData *data, const NMLDERNode &algorithm) {
    std::vector<NMLDERNode> children;
    if (algorithm.tag != 0x30 || !NMLDERChildren(data, algorithm, children) || children.empty()) {
        return NMLCMSDigest::Unsupported;
    }
    static const uint8_t sha256[] = {0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01};
    static const uint8_t sha384[] = {0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02};
    static const uint8_t sha512[] = {0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03};
    if (NMLDEROIDEquals(data, children[0], sha256, sizeof(sha256))) return NMLCMSDigest::SHA256;
    if (NMLDEROIDEquals(data, children[0], sha384, sizeof(sha384))) return NMLCMSDigest::SHA384;
    if (NMLDEROIDEquals(data, children[0], sha512, sizeof(sha512))) return NMLCMSDigest::SHA512;
    return NMLCMSDigest::Unsupported;
}

static BOOL NMLCertificateIdentity(NSData *block, const NMLDERNode &certificate,
                                   NMLDERNode *issuer, NMLDERNode *serial) {
    std::vector<NMLDERNode> certificateChildren;
    if (certificate.tag != 0x30 || !NMLDERChildren(block, certificate, certificateChildren) || certificateChildren.empty()) return NO;
    std::vector<NMLDERNode> tbsChildren;
    if (certificateChildren[0].tag != 0x30 || !NMLDERChildren(block, certificateChildren[0], tbsChildren)) return NO;
    NSUInteger serialIndex = !tbsChildren.empty() && tbsChildren[0].tag == 0xa0 ? 1 : 0;
    if (tbsChildren.size() <= serialIndex + 2 || tbsChildren[serialIndex].tag != 0x02 || tbsChildren[serialIndex + 2].tag != 0x30) return NO;
    *serial = tbsChildren[serialIndex];
    *issuer = tbsChildren[serialIndex + 2];
    return YES;
}

static NSInteger NMLSignerCertificateIndex(NSData *block, const NMLDERNode &signerIdentifier,
                                           const std::vector<NMLDERNode> &certificateNodes) {
    std::vector<NMLDERNode> identifierChildren;
    if (signerIdentifier.tag != 0x30 || !NMLDERChildren(block, signerIdentifier, identifierChildren) ||
        identifierChildren.size() != 2) return -1;
    for (NSUInteger index = 0; index < certificateNodes.size(); index++) {
        NMLDERNode issuer = {}, serial = {};
        if (NMLCertificateIdentity(block, certificateNodes[index], &issuer, &serial) &&
            NMLDERFullEquals(block, issuer, identifierChildren[0]) &&
            NMLDERIntegerEquals(block, serial, identifierChildren[1])) return (NSInteger)index;
    }
    return -1;
}

static BOOL NMLVerifyCertificateChain(NSArray *certificates, NSUInteger signerIndex) {
    if (signerIndex >= certificates.count) return NO;
    NSMutableArray *ordered = [NSMutableArray arrayWithObject:certificates[signerIndex]];
    for (NSUInteger index = 0; index < certificates.count; index++) {
        if (index != signerIndex) [ordered addObject:certificates[index]];
    }
    NSData *rootData = [[NSData alloc] initWithBase64EncodedString:NMLAuthorityCertificateBase64 options:0];
    SecCertificateRef root = SecCertificateCreateWithData(NULL, (__bridge CFDataRef)rootData);
    SecPolicyRef policy = SecPolicyCreateBasicX509();
    SecTrustRef trust = NULL;
    OSStatus status = root && policy
        ? SecTrustCreateWithCertificates((__bridge CFArrayRef)ordered, policy, &trust)
        : errSecParam;
    BOOL valid = status == errSecSuccess && trust;
    if (valid) valid = SecTrustSetAnchorCertificates(trust, (__bridge CFArrayRef)@[(__bridge id)root]) == errSecSuccess;
    if (valid) valid = SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess;
    if (valid) SecTrustSetNetworkFetchAllowed(trust, false);
    if (valid) {
        CFErrorRef trustError = NULL;
        valid = SecTrustEvaluateWithError(trust, &trustError);
        if (trustError) CFRelease(trustError);
    }
    if (trust) CFRelease(trust);
    if (policy) CFRelease(policy);
    if (root) CFRelease(root);
    return valid;
}

static SecKeyAlgorithm NMLRSAAlgorithm(NMLCMSDigest digest) {
    switch (digest) {
        case NMLCMSDigest::SHA256: return kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256;
        case NMLCMSDigest::SHA384: return kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA384;
        case NMLCMSDigest::SHA512: return kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA512;
        default: return NULL;
    }
}

static SecKeyAlgorithm NMLECAlgorithm(NMLCMSDigest digest) {
    switch (digest) {
        case NMLCMSDigest::SHA256: return kSecKeyAlgorithmECDSASignatureMessageX962SHA256;
        case NMLCMSDigest::SHA384: return kSecKeyAlgorithmECDSASignatureMessageX962SHA384;
        case NMLCMSDigest::SHA512: return kSecKeyAlgorithmECDSASignatureMessageX962SHA512;
        default: return NULL;
    }
}

static SecKeyAlgorithm NMLSignatureKeyAlgorithm(NSData *block, const NMLDERNode &signatureAlgorithm, NMLCMSDigest digest) {
    std::vector<NMLDERNode> children;
    if (signatureAlgorithm.tag != 0x30 || !NMLDERChildren(block, signatureAlgorithm, children) || children.empty()) {
        return NULL;
    }
    const NMLDERNode &oid = children[0];
    static const uint8_t rsaEncryption[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01};
    static const uint8_t sha256WithRSA[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0b};
    static const uint8_t sha384WithRSA[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0c};
    static const uint8_t sha512WithRSA[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0d};
    static const uint8_t ecPublicKey[]   = {0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01};
    static const uint8_t ecdsaSHA256[]   = {0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02};
    static const uint8_t ecdsaSHA384[]   = {0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x03};
    static const uint8_t ecdsaSHA512[]   = {0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x04};

    if (NMLDEROIDEquals(block, oid, rsaEncryption, sizeof(rsaEncryption))) return NMLRSAAlgorithm(digest);
    if (digest == NMLCMSDigest::SHA256 && NMLDEROIDEquals(block, oid, sha256WithRSA, sizeof(sha256WithRSA))) return NMLRSAAlgorithm(digest);
    if (digest == NMLCMSDigest::SHA384 && NMLDEROIDEquals(block, oid, sha384WithRSA, sizeof(sha384WithRSA))) return NMLRSAAlgorithm(digest);
    if (digest == NMLCMSDigest::SHA512 && NMLDEROIDEquals(block, oid, sha512WithRSA, sizeof(sha512WithRSA))) return NMLRSAAlgorithm(digest);
    if (NMLDEROIDEquals(block, oid, ecPublicKey, sizeof(ecPublicKey))) return NMLECAlgorithm(digest);
    if (digest == NMLCMSDigest::SHA256 && NMLDEROIDEquals(block, oid, ecdsaSHA256, sizeof(ecdsaSHA256))) return NMLECAlgorithm(digest);
    if (digest == NMLCMSDigest::SHA384 && NMLDEROIDEquals(block, oid, ecdsaSHA384, sizeof(ecdsaSHA384))) return NMLECAlgorithm(digest);
    if (digest == NMLCMSDigest::SHA512 && NMLDEROIDEquals(block, oid, ecdsaSHA512, sizeof(ecdsaSHA512))) return NMLECAlgorithm(digest);
    return NULL;
}

static BOOL NMLVerifyCMSSigner(NSData *block, NSData *signatureFile, const NMLDERNode &signer,
                               const std::vector<NMLDERNode> &certificateNodes, NSArray *certificates) {
    std::vector<NMLDERNode> fields;
    if (signer.tag != 0x30 || !NMLDERChildren(block, signer, fields) || fields.size() < 5) return NO;
    NSInteger certificateIndex = NMLSignerCertificateIndex(block, fields[1], certificateNodes);
    if (certificateIndex < 0 || !NMLVerifyCertificateChain(certificates, (NSUInteger)certificateIndex)) return NO;

    NMLCMSDigest digest = NMLCMSDigestForAlgorithm(block, fields[2]);
    if (digest == NMLCMSDigest::Unsupported) return NO;
    NSUInteger signatureAlgorithmIndex = 3;
    NSData *signedContent = signatureFile;
    if (fields[3].tag == 0xa0) {
        static const uint8_t contentTypeOID[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x03};
        static const uint8_t messageDigestOID[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x04};
        static const uint8_t dataOID[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x01};
        NSData *expectedDigest = nil;
        NSUInteger contentTypeCount = 0;
        NSUInteger messageDigestCount = 0;
        BOOL validContentType = NO;
        std::vector<NMLDERNode> attributes;
        if (!NMLDERChildren(block, fields[3], attributes)) return NO;
        for (const NMLDERNode &attribute : attributes) {
            std::vector<NMLDERNode> pair;
            if (attribute.tag != 0x30 || !NMLDERChildren(block, attribute, pair) || pair.size() != 2 || pair[1].tag != 0x31) return NO;
            std::vector<NMLDERNode> values;
            if (!NMLDERChildren(block, pair[1], values) || values.empty()) return NO;
            if (NMLDEROIDEquals(block, pair[0], contentTypeOID, sizeof(contentTypeOID))) {
                contentTypeCount++;
                validContentType = values.size() == 1 && NMLDEROIDEquals(block, values[0], dataOID, sizeof(dataOID));
            } else if (NMLDEROIDEquals(block, pair[0], messageDigestOID, sizeof(messageDigestOID))) {
                messageDigestCount++;
                if (values.size() == 1 && values[0].tag == 0x04) {
                    expectedDigest = NMLDERData(block, values[0], NO);
                }
            }
        }
        if (contentTypeCount != 1 || messageDigestCount != 1 || !validContentType ||
            !expectedDigest || ![expectedDigest isEqualToData:NMLDigest(signatureFile, digest)]) {
            return NO;
        }
        NSMutableData *attributesDER = [NMLDERData(block, fields[3], YES) mutableCopy];
        uint8_t setTag = 0x31;
        [attributesDER replaceBytesInRange:NSMakeRange(0, 1) withBytes:&setTag];
        signedContent = attributesDER;
        signatureAlgorithmIndex = 4;
    }
    if (fields.size() <= signatureAlgorithmIndex + 1 || fields[signatureAlgorithmIndex].tag != 0x30 ||
        fields[signatureAlgorithmIndex + 1].tag != 0x04) {
        return NO;
    }

    SecKeyAlgorithm algorithm = NMLSignatureKeyAlgorithm(block, fields[signatureAlgorithmIndex], digest);
    if (!algorithm) return NO;

    SecCertificateRef signerCertificate = (__bridge SecCertificateRef)certificates[(NSUInteger)certificateIndex];
    SecKeyRef key = SecCertificateCopyKey(signerCertificate);
    if (!key) return NO;
    BOOL valid = SecKeyIsAlgorithmSupported(key, kSecKeyOperationTypeVerify, algorithm);
    CFErrorRef verificationError = NULL;
    if (valid) {
        NSData *signature = NMLDERData(block, fields[signatureAlgorithmIndex + 1], NO);
        valid = SecKeyVerifySignature(key, algorithm, (__bridge CFDataRef)signedContent,
                                      (__bridge CFDataRef)signature, &verificationError);
    }
    if (verificationError) CFRelease(verificationError);
    CFRelease(key);
    return valid;
}

static BOOL NMLVerifyCMS(NSData *block, NSData *signatureFile, NSError **error) {
    NMLDERNode outer = {};
    std::vector<NMLDERNode> outerFields;
    static const uint8_t signedDataOID[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x02};
    if (!NMLDERRead(block, 0, block.length, &outer) || outer.tag != 0x30 || outer.totalLength() != block.length ||
        !NMLDERChildren(block, outer, outerFields) || outerFields.size() != 2 ||
        !NMLDEROIDEquals(block, outerFields[0], signedDataOID, sizeof(signedDataOID)) || outerFields[1].tag != 0xa0) {
        if (error) *error = NMLSignatureError(1, @"Package signature is not valid PKCS#7 SignedData.");
        return NO;
    }
    std::vector<NMLDERNode> explicitContent;
    std::vector<NMLDERNode> signedFields;
    if (!NMLDERChildren(block, outerFields[1], explicitContent) || explicitContent.size() != 1 ||
        explicitContent[0].tag != 0x30 || !NMLDERChildren(block, explicitContent[0], signedFields)) {
        if (error) *error = NMLSignatureError(1, @"PKCS#7 SignedData is malformed.");
        return NO;
    }
    NMLDERNode certificateSet = {}, signerSet = {};
    for (NSUInteger index = 3; index < signedFields.size(); index++) {
        if (signedFields[index].tag == 0xa0) certificateSet = signedFields[index];
        else if (signedFields[index].tag == 0x31) signerSet = signedFields[index];
    }
    std::vector<NMLDERNode> certificateNodes;
    std::vector<NMLDERNode> signerNodes;
    if (!certificateSet.totalLength() || !signerSet.totalLength() ||
        !NMLDERChildren(block, certificateSet, certificateNodes) ||
        !NMLDERChildren(block, signerSet, signerNodes) || signerNodes.empty()) {
        if (error) *error = NMLSignatureError(1, @"PKCS#7 signature has no certificates or signers.");
        return NO;
    }
    if (signerNodes.size() > 1) {
        if (error) *error = NMLSignatureError(8, @"Package has more than one signature.");
        return NO;
    }
    NSMutableArray *certificates = [NSMutableArray array];
    std::vector<NMLDERNode> usableNodes;
    for (const NMLDERNode &node : certificateNodes) {
        if (node.tag != 0x30) continue;
        NSData *certificateData = NMLDERData(block, node, YES);
        SecCertificateRef certificate = SecCertificateCreateWithData(NULL, (__bridge CFDataRef)certificateData);
        if (!certificate) continue;
        [certificates addObject:(__bridge_transfer id)certificate];
        usableNodes.push_back(node);
    }
    if (NMLVerifyCMSSigner(block, signatureFile, signerNodes[0], usableNodes, certificates)) return YES;
    if (error) *error = NMLSignatureError(2, @"Modification signature is invalid, expired, or not rooted in the trusted NT certificate.");
    return NO;
}

@implementation NMLJarSignatureVerifier

+ (BOOL)verifyArchive:(NMLZipArchive *)archive extractedDirectory:(NSURL *)directory error:(NSError **)error {
    return [self verifyArchive:archive extractedDirectory:directory operation:nil error:error];
}

+ (BOOL)verifyArchive:(NMLZipArchive *)archive extractedDirectory:(NSURL *)directory
            operation:(NSProgress *)operation error:(NSError **)error {
    NSString *manifestName = nil;
    NSMutableDictionary<NSString *, NSString *> *sfByBaseName = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *blocksByBaseName = [NSMutableDictionary dictionary];
    NSUInteger sfCount = 0;
    NSUInteger blockCount = 0;
    BOOL sawDSA = NO;

    for (NSString *name in archive.entryNames) {
        if (NMLInstallationCancelled(operation, error)) return NO;
        NSString *upper = NMLASCIIUppercase(name);
        if ([upper isEqualToString:@"META-INF/MANIFEST.MF"]) {
            if (manifestName) {
                if (error) *error = NMLSignatureError(6, @"Package contains duplicate META-INF/MANIFEST.MF entries.");
                return NO;
            }
            manifestName = name;
            continue;
        }
        if (!NMLIsDirectMetaInfChild(upper)) continue;

        NSString *sfBase = NMLMetaInfSignatureBaseName(upper, @".SF");
        if (sfBase) {
            sfCount++;
            sfByBaseName[sfBase] = name;
            continue;
        }
        NSString *blockBase = NMLMetaInfSignatureBaseName(upper, @".RSA") ?: NMLMetaInfSignatureBaseName(upper, @".EC");
        if (blockBase) {
            blockCount++;
            blocksByBaseName[blockBase] = name;
            continue;
        }
        if (NMLMetaInfSignatureBaseName(upper, @".DSA")) {
            blockCount++;
            sawDSA = YES;
        }
    }

    if (sfCount > 1 || blockCount > 1) {
        if (error) *error = NMLSignatureError(8, @"Package has more than one signature.");
        return NO;
    }
    if (sawDSA && blockCount == 1 && sfCount == 1) {
        if (error) *error = NMLSignatureError(7, @"DSA package signatures are not supported.");
        return NO;
    }

    NSString *signatureBase = sfByBaseName.allKeys.firstObject;
    NSString *signatureName = signatureBase ? sfByBaseName[signatureBase] : nil;
    NSString *blockName = signatureBase ? blocksByBaseName[signatureBase] : nil;
    if (!signatureName || !blockName || !manifestName) {
        if (error) *error = NMLSignatureError(3, @"Modification package is unsigned.");
        return NO;
    }
    NSData *signatureFile = [archive dataForEntry:signatureName maximumSize:4 * 1024 * 1024 error:error];
    NSData *signatureBlock = [archive dataForEntry:blockName maximumSize:4 * 1024 * 1024 error:error];
    NSData *manifest = [archive dataForEntry:manifestName maximumSize:8 * 1024 * 1024 error:error];
    if (!signatureFile || !signatureBlock || !manifest || !NMLVerifyCMS(signatureBlock, signatureFile, error)) return NO;

    NSArray<NSDictionary<NSString *, NSString *> *> *signatureSections = NMLManifestSections(signatureFile);
    NSDictionary *signatureAttributes = signatureSections.firstObject;
    NMLCMSDigest manifestDigestAlgorithm = NMLCMSDigest::Unsupported;
    NSString *manifestDigestString = NMLDigestAttribute(signatureAttributes, @"-Manifest", &manifestDigestAlgorithm);
    NSData *expectedManifestDigest = [[NSData alloc] initWithBase64EncodedString:manifestDigestString ?: @"" options:0];
    if (!signatureSections.count || !expectedManifestDigest ||
        ![expectedManifestDigest isEqualToData:NMLDigest(manifest, manifestDigestAlgorithm)]) {
        if (error) *error = NMLSignatureError(4, @"Signed manifest digest does not match.");
        return NO;
    }

    NSArray<NSDictionary<NSString *, NSString *> *> *sections = NMLManifestSections(manifest);
    if (!sections.count) {
        if (error) *error = NMLSignatureError(4, @"JAR manifest is malformed.");
        return NO;
    }
    NSMutableDictionary<NSString *, NSDictionary *> *entryAttributes = [NSMutableDictionary dictionary];
    for (NSUInteger i = 1; i < sections.count; i++) {
        NSString *name = NMLAttributeValue(sections[i], @"Name");
        if (!name.length) continue;
        if (entryAttributes[name]) {
            NSMutableDictionary *merged = [entryAttributes[name] mutableCopy];
            [merged addEntriesFromDictionary:sections[i]];
            entryAttributes[name] = merged;
        } else {
            entryAttributes[name] = sections[i];
        }
    }
    for (NSString *name in archive.entryNames) {
        if (NMLInstallationCancelled(operation, error)) return NO;
        if ([name hasSuffix:@"/"] || [NMLArchiveRootKey(name) isEqualToString:@"META-INF"]) continue;
        NSDictionary *attributes = entryAttributes[name];
        NMLCMSDigest entryDigestAlgorithm = NMLCMSDigest::Unsupported;
        NSString *digestString = NMLDigestAttribute(attributes, @"", &entryDigestAlgorithm);
        NSData *expected = [[NSData alloc] initWithBase64EncodedString:digestString ?: @"" options:0];
        NSURL *file = [directory URLByAppendingPathComponent:name];
        NSError *digestError = nil;
        NSData *actual = expected ? NMLFileDigest(file, entryDigestAlgorithm, operation, &digestError) : nil;
        if (!expected || !actual || ![expected isEqualToData:actual]) {
            if (error) *error = digestError ?: NMLSignatureError(5, NMLFormat(@"Unsigned or modified file: %@", name));
            return NO;
        }
    }
    return YES;
}

@end
