// Copyright (C) 2021-2024 Apple Inc. All rights reserved.
// Copyright (C) 2026 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
// BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.

private import Foundation
internal import WebCore_Private.Core.PushCrypto
internal import WebCore_Private.Core.PushMessageCrypto
internal import WebCore_Private.Core.PushSubscriptionData
internal import WebCore_Private.Core.PushSubscriptionIdentifier
internal import wtf

#if canImport(CryptoKit)
private import CryptoKit
#endif
#if canImport(Security)
private import Security
#endif

// Arbitrary limit that's larger than the largest payload APNS should ever give us.
private let maxPushPayloadLength = 65535

// From RFC8291.
private let saltLength = 16
private let sharedAuthSecretLength = 16
private let p256dhPublicKeyLength = 65
private let p256dhPrivateKeyLength = 32
private let p256dhSharedSecretLength = 32
private let aes128GCMTagLength = 16

private let aes128GCMHeaderLength = saltLength + 4 + 1 + p256dhPublicKeyLength
private let aes128GCMMinPushPayloadLength = aes128GCMHeaderLength + 1 + aes128GCMTagLength

private let webPushInfoLabel: [UInt8] = Array("WebPush: info\0".utf8)
private let aes128GCMCEKInfo: [UInt8] = Array("Content-Encoding: aes128gcm\0\u{01}".utf8)
private let aes128GCMNonceInfo: [UInt8] = Array("Content-Encoding: nonce\0\u{01}".utf8)
private let aesGCMAuthInfo: [UInt8] = Array("Content-Encoding: auth\0\u{01}".utf8)
private let aesGCMP256Label: [UInt8] = Array("P-256\0".utf8)
private let aesGCMCEKInfoHeader: [UInt8] = Array("Content-Encoding: aesgcm\0".utf8)
private let aesGCMNonceInfoHeader: [UInt8] = Array("Content-Encoding: nonce\0".utf8)

// MARK: - Byte conversions

private func toArray(_ vector: WebCore.PushCrypto.ByteVector) -> [UInt8] {
    let count = Int(vector.size())
    var bytes: [UInt8] = []
    bytes.reserveCapacity(count)
    for index in 0..<count {
        bytes.append(vector[index])
    }
    return bytes
}

private func toByteVector(_ bytes: some Collection<UInt8>) -> WebCore.PushCrypto.ByteVector {
    var result = WebCore.PushCrypto.ByteVector()
    result.reserveInitialCapacity(bytes.count)
    for byte in bytes {
        result.append(consuming: byte)
    }
    return result
}

// MARK: - Cryptographic primitives

private func generateKeyPairBytes() -> (publicKey: [UInt8], privateKey: [UInt8]) {
    #if canImport(CryptoKit)
    let privateKey = P256.KeyAgreement.PrivateKey()
    return (Array(privateKey.publicKey.x963Representation), Array(privateKey.rawRepresentation))
    #else
    return ([], [])
    #endif
}

private func validatePublicKeyBytes(_ publicKey: [UInt8]) -> Bool {
    #if canImport(CryptoKit)
    guard publicKey.count == p256dhPublicKeyLength else {
        return false
    }
    return (try? P256.KeyAgreement.PublicKey(x963Representation: publicKey)) != nil
    #else
    return false
    #endif
}

private func computeSharedSecretBytes(
    publicKey: [UInt8],
    clientPublicKey: [UInt8],
    clientPrivateKey: [UInt8]
) -> [UInt8]? {
    #if canImport(CryptoKit)
    guard publicKey.count == p256dhPublicKeyLength,
        clientPublicKey.count == p256dhPublicKeyLength,
        clientPrivateKey.count == p256dhPrivateKeyLength
    else {
        return nil
    }

    guard (try? P256.KeyAgreement.PublicKey(x963Representation: publicKey)) != nil else {
        return nil
    }

    // X9.63 private key format is the 65-byte uncompressed public key followed by the 32-byte private key.
    var keyBuffer: [UInt8] = []
    keyBuffer.reserveCapacity(p256dhPublicKeyLength + p256dhPrivateKeyLength)
    keyBuffer.append(contentsOf: clientPublicKey)
    keyBuffer.append(contentsOf: clientPrivateKey)

    #if canImport(Security)
    let publicAttrs: [CFString: Any] = [
        kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
        kSecAttrKeyClass: kSecAttrKeyClassPublic,
        kSecAttrKeySizeInBits: 256,
    ]
    let privateAttrs: [CFString: Any] = [
        kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
        kSecAttrKeyClass: kSecAttrKeyClassPrivate,
        kSecAttrKeySizeInBits: 256,
    ]
    guard let peerKey = SecKeyCreateWithData(Data(publicKey) as CFData, publicAttrs as CFDictionary, nil),
        let privKey = SecKeyCreateWithData(Data(keyBuffer) as CFData, privateAttrs as CFDictionary, nil),
        let shared = SecKeyCopyKeyExchangeResult(privKey, .ecdhKeyExchangeStandard, peerKey, [:] as CFDictionary, nil)
    else {
        return nil
    }

    let bytes = Array(shared as Data)
    return bytes.count == p256dhSharedSecretLength ? bytes : nil
    #else
    return nil
    #endif
    #else
    return nil
    #endif
}

private func computeHMACSHA256(key: [UInt8], message: [UInt8]) -> [UInt8] {
    #if canImport(CryptoKit)
    let mac = HMAC<SHA256>.authenticationCode(for: Data(message), using: SymmetricKey(data: Data(key)))
    return Array(mac)
    #else
    return []
    #endif
}

private func decryptAES128GCMBytes(key: [UInt8], iv: [UInt8], cipherTextWithTag: ArraySlice<UInt8>) -> [UInt8]? {
    #if canImport(CryptoKit)
    guard cipherTextWithTag.count >= aes128GCMTagLength else {
        return nil
    }

    let nonTagLength = cipherTextWithTag.count - aes128GCMTagLength
    let splitIndex = cipherTextWithTag.index(cipherTextWithTag.startIndex, offsetBy: nonTagLength)
    let ciphertext = Data(cipherTextWithTag[..<splitIndex])
    let tag = Data(cipherTextWithTag[splitIndex...])

    guard let nonce = try? AES.GCM.Nonce(data: Data(iv)),
        let sealedBox = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag),
        let plainText = try? AES.GCM.open(sealedBox, using: SymmetricKey(data: Data(key)))
    else {
        return nil
    }

    return Array(plainText)
    #else
    return nil
    #endif
}

// MARK: - Padding & payload decryption

private func areClientKeyLengthsValid(
    clientPublicKey: [UInt8],
    clientPrivateKey: [UInt8],
    sharedAuthSecret: [UInt8]
) -> Bool {
    clientPublicKey.count == p256dhPublicKeyLength
        && clientPrivateKey.count == p256dhPrivateKeyLength
        && sharedAuthSecret.count == sharedAuthSecretLength
}

private func computeAES128GCMPaddingLength(_ data: [UInt8]) -> Int? {
    // Compute padding length as defined in RFC8188 Section 2:
    //
    //   +-----------+-----+
    //   |   data    | pad |
    //   +-----------+-----+
    //
    // pad must be of non-zero length and is a delimiter octet (0x02) followed by any number of 0x00 octets.
    guard !data.isEmpty else {
        return nil
    }

    var current = data.count - 1
    while current > 0 && data[current] == 0x00 {
        current -= 1
    }
    guard data[current] == 0x02 else {
        return nil
    }

    return data.count - current
}

private func computeAESGCMPaddingLength(_ data: [UInt8]) -> Int? {
    // Compute padding length as defined in draft-ietf-httpbis-encryption-encoding-03:
    //
    //   +-----+-----------+
    //   | pad |   data    |
    //   +-----+-----------+
    //
    // Padding consists of a two octet unsigned integer in network byte order, followed by that
    // number of 0x00 octets. The minimum padding size is 2 bytes.
    guard data.count >= 2 else {
        return nil
    }

    let paddingLength = (Int(data[0]) << 8) | Int(data[1])
    var current = 2
    var paddingLeft = paddingLength
    while current < data.count && data[current] == 0x00 && paddingLeft > 0 {
        current += 1
        paddingLeft -= 1
    }

    guard paddingLeft == 0 else {
        return nil
    }

    return current
}

private func decryptAES128GCMMessage(
    clientPublicKey: [UInt8],
    clientPrivateKey: [UInt8],
    sharedAuthSecret: [UInt8],
    payload: [UInt8]
) -> [UInt8]? {
    guard
        areClientKeyLengthsValid(
            clientPublicKey: clientPublicKey,
            clientPrivateKey: clientPrivateKey,
            sharedAuthSecret: sharedAuthSecret
        )
    else {
        return nil
    }

    // Extract encryption parameters from header as described in RFC8188.
    // The 4-byte record size field after the salt is ignored.
    guard payload.count >= aes128GCMMinPushPayloadLength && payload.count <= maxPushPayloadLength else {
        return nil
    }

    let salt = Array(payload[0..<saltLength])
    let keyLength = Int(payload[saltLength + 4])
    guard keyLength == p256dhPublicKeyLength else {
        return nil
    }

    let serverPublicKeyStart = saltLength + 5
    let serverPublicKey = Array(payload[serverPublicKeyStart..<aes128GCMHeaderLength])

    // The rest of the comments are snippets from RFC8291 3.4.
    //
    // -- For a user agent:
    // ecdh_secret = ECDH(ua_private, as_public)
    guard
        let ecdhSecret = computeSharedSecretBytes(
            publicKey: serverPublicKey,
            clientPublicKey: clientPublicKey,
            clientPrivateKey: clientPrivateKey
        )
    else {
        return nil
    }

    // # HKDF-Extract(salt=auth_secret, IKM=ecdh_secret)
    // PRK_key = HMAC-SHA-256(auth_secret, ecdh_secret)
    let prkKey = computeHMACSHA256(key: sharedAuthSecret, message: ecdhSecret)

    // # HKDF-Expand(PRK_key, key_info, L_key=32)
    // key_info = "WebPush: info" || 0x00 || ua_public || as_public
    // IKM = HMAC-SHA-256(PRK_key, key_info || 0x01)
    var keyInfo: [UInt8] = []
    keyInfo.reserveCapacity(145)
    keyInfo.append(contentsOf: webPushInfoLabel)
    keyInfo.append(contentsOf: clientPublicKey)
    keyInfo.append(contentsOf: serverPublicKey)
    keyInfo.append(0x01)

    let ikm = computeHMACSHA256(key: prkKey, message: keyInfo)

    // # HKDF-Extract(salt, IKM)
    // PRK = HMAC-SHA-256(salt, IKM)
    let prk = computeHMACSHA256(key: salt, message: ikm)

    // # HKDF-Expand(PRK, cek_info, L_cek=16)
    // cek_info = "Content-Encoding: aes128gcm" || 0x00
    // CEK = HMAC-SHA-256(PRK, cek_info || 0x01)[0..15]
    let cek = Array(computeHMACSHA256(key: prk, message: aes128GCMCEKInfo).prefix(16))

    // # HKDF-Expand(PRK, nonce_info, L_nonce=12)
    // nonce_info = "Content-Encoding: nonce" || 0x00
    // NONCE = HMAC-SHA-256(PRK, nonce_info || 0x01)[0..11]
    let nonce = Array(computeHMACSHA256(key: prk, message: aes128GCMNonceInfo).prefix(12))

    // Finally, decrypt with AES128GCM and return the unpadded plaintext.
    guard var plainText = decryptAES128GCMBytes(key: cek, iv: nonce, cipherTextWithTag: payload[aes128GCMHeaderLength...]),
        let paddingLength = computeAES128GCMPaddingLength(plainText)
    else {
        return nil
    }

    plainText.removeLast(paddingLength)
    return plainText
}

private func decryptAESGCMMessage(
    clientPublicKey: [UInt8],
    clientPrivateKey: [UInt8],
    sharedAuthSecret: [UInt8],
    serverPublicKey: [UInt8],
    salt: [UInt8],
    payload: [UInt8]
) -> [UInt8]? {
    guard
        areClientKeyLengthsValid(
            clientPublicKey: clientPublicKey,
            clientPrivateKey: clientPrivateKey,
            sharedAuthSecret: sharedAuthSecret
        ),
        serverPublicKey.count == p256dhPublicKeyLength,
        salt.count == saltLength
    else {
        return nil
    }

    // Padding must be at least the size of the two octet unsigned integer used in the padding scheme plus the size of the AES128GCM tag.
    guard payload.count >= 2 + aes128GCMTagLength && payload.count <= maxPushPayloadLength else {
        return nil
    }

    // These comments are snippets from draft-ietf-webpush-encryption-04.
    //
    // -- For a User Agent:
    // ecdh_secret = ECDH(ua_private, as_public)
    guard
        let ecdhSecret = computeSharedSecretBytes(
            publicKey: serverPublicKey,
            clientPublicKey: clientPublicKey,
            clientPrivateKey: clientPrivateKey
        )
    else {
        return nil
    }

    // auth_info = "Content-Encoding: auth" || 0x00
    // PRK_combine = HMAC-SHA-256(auth_secret, ecdh_secret)
    // IKM = HMAC-SHA-256(PRK_combine, auth_info || 0x01)
    // PRK = HMAC-SHA-256(salt, IKM)
    let prkCombine = computeHMACSHA256(key: sharedAuthSecret, message: ecdhSecret)
    let ikm = computeHMACSHA256(key: prkCombine, message: aesGCMAuthInfo)
    let prk = computeHMACSHA256(key: salt, message: ikm)

    // context = "P-256" || 0x00 ||
    //           0x00 || 0x41 || ua_public ||
    //           0x00 || 0x41 || as_public
    //
    // Note that we also append a 0x01 byte at the end here since the cek and nonce
    // derivation functions below require that trailing 0x01 byte.
    var context: [UInt8] = []
    context.reserveCapacity(141)
    context.append(contentsOf: aesGCMP256Label)
    context.append(0x00)
    context.append(0x41)
    context.append(contentsOf: clientPublicKey)
    context.append(0x00)
    context.append(0x41)
    context.append(contentsOf: serverPublicKey)
    context.append(0x01)

    // cek_info = "Content-Encoding: aesgcm" || 0x00 || context
    // CEK = HMAC-SHA-256(PRK, cek_info || 0x01)[0..15]
    var cekInfo: [UInt8] = []
    cekInfo.reserveCapacity(aesGCMCEKInfoHeader.count + context.count)
    cekInfo.append(contentsOf: aesGCMCEKInfoHeader)
    cekInfo.append(contentsOf: context)
    let cek = Array(computeHMACSHA256(key: prk, message: cekInfo).prefix(16))

    // nonce_info = "Content-Encoding: nonce" || 0x00 || context
    // NONCE = HMAC-SHA-256(PRK, nonce_info || 0x01)[0..11]
    var nonceInfo: [UInt8] = []
    nonceInfo.reserveCapacity(aesGCMNonceInfoHeader.count + context.count)
    nonceInfo.append(contentsOf: aesGCMNonceInfoHeader)
    nonceInfo.append(contentsOf: context)
    let nonce = Array(computeHMACSHA256(key: prk, message: nonceInfo).prefix(12))

    // Finally, decrypt with AES128GCM and return the unpadded plaintext.
    guard let plainText = decryptAES128GCMBytes(key: cek, iv: nonce, cipherTextWithTag: payload[...]),
        let paddingLength = computeAESGCMPaddingLength(plainText)
    else {
        return nil
    }

    return Array(plainText[paddingLength...])
}

// MARK: - C++ entry points

extension WebCore.PushCrypto.P256DHKeyPair {
    /// Implements `generate()`.
    @cxx
    @implementation
    public static func generate() -> WebCore.PushCrypto.P256DHKeyPair {
        let pair = generateKeyPairBytes()
        return WebCore.PushCrypto.P256DHKeyPair(
            publicKey: toByteVector(pair.publicKey),
            privateKey: toByteVector(pair.privateKey)
        )
    }
}

extension WebCore.PushCrypto.ClientKeys {
    /// Implements `generate()`.
    @cxx
    @implementation
    public static func generate() -> WebCore.PushCrypto.ClientKeys {
        var generator = SystemRandomNumberGenerator()
        var secretBytes: [UInt8] = []
        secretBytes.reserveCapacity(sharedAuthSecretLength)
        for _ in 0..<sharedAuthSecretLength {
            secretBytes.append(UInt8.random(in: 0...UInt8.max, using: &generator))
        }

        return WebCore.PushCrypto.ClientKeys(
            clientP256DHKeyPair: WebCore.PushCrypto.P256DHKeyPair.generate(),
            sharedAuthSecret: toByteVector(secretBytes)
        )
    }
}

extension WebCore.PushCrypto {
    /// Implements `validateP256DHPublicKeyVector(_:)`.
    @cxx
    @implementation
    public static func validateP256DHPublicKeyVector(_ publicKey: WebCore.PushCrypto.ByteVector) -> Bool {
        validatePublicKeyBytes(toArray(publicKey))
    }

    /// Implements `computeP256DHSharedSecretVector(_:_:)`.
    @cxx
    @implementation
    public static func computeP256DHSharedSecretVector(
        _ publicKey: WebCore.PushCrypto.ByteVector,
        _ keyPair: WebCore.PushCrypto.P256DHKeyPair
    ) -> WebCore.PushCrypto.OptionalByteVector {
        guard
            let secret = computeSharedSecretBytes(
                publicKey: toArray(publicKey),
                clientPublicKey: toArray(keyPair.publicKey),
                clientPrivateKey: toArray(keyPair.privateKey)
            )
        else {
            return WebCore.PushCrypto.OptionalByteVector()
        }
        return WebCore.PushCrypto.OptionalByteVector(toByteVector(secret))
    }

    /// Implements `hmacSHA256Vector(_:_:)`.
    @cxx
    @implementation
    public static func hmacSHA256Vector(
        _ key: WebCore.PushCrypto.ByteVector,
        _ message: WebCore.PushCrypto.ByteVector
    ) -> WebCore.PushCrypto.ByteVector {
        toByteVector(computeHMACSHA256(key: toArray(key), message: toArray(message)))
    }

    /// Implements `decryptAES128GCMVector(_:_:_:)`.
    @cxx
    @implementation
    public static func decryptAES128GCMVector(
        _ key: WebCore.PushCrypto.ByteVector,
        _ iv: WebCore.PushCrypto.ByteVector,
        _ cipherTextWithTag: WebCore.PushCrypto.ByteVector
    ) -> WebCore.PushCrypto.OptionalByteVector {
        let cipherBytes = toArray(cipherTextWithTag)
        guard let plainText = decryptAES128GCMBytes(key: toArray(key), iv: toArray(iv), cipherTextWithTag: cipherBytes[...]) else {
            return WebCore.PushCrypto.OptionalByteVector()
        }
        return WebCore.PushCrypto.OptionalByteVector(toByteVector(plainText))
    }

    /// Implements `decryptAES128GCMPayloadVector(_:_:)`.
    @cxx
    @implementation
    public static func decryptAES128GCMPayloadVector(
        _ clientKeys: WebCore.PushCrypto.ClientKeys,
        _ payload: WebCore.PushCrypto.ByteVector
    ) -> WebCore.PushCrypto.OptionalByteVector {
        guard
            let plainText = decryptAES128GCMMessage(
                clientPublicKey: toArray(clientKeys.clientP256DHKeyPair.publicKey),
                clientPrivateKey: toArray(clientKeys.clientP256DHKeyPair.privateKey),
                sharedAuthSecret: toArray(clientKeys.sharedAuthSecret),
                payload: toArray(payload)
            )
        else {
            return WebCore.PushCrypto.OptionalByteVector()
        }
        return WebCore.PushCrypto.OptionalByteVector(toByteVector(plainText))
    }

    /// Implements `decryptAESGCMPayloadVector(_:_:_:_:)`.
    @cxx
    @implementation
    public static func decryptAESGCMPayloadVector(
        _ clientKeys: WebCore.PushCrypto.ClientKeys,
        _ serverP256DHPublicKey: WebCore.PushCrypto.ByteVector,
        _ salt: WebCore.PushCrypto.ByteVector,
        _ payload: WebCore.PushCrypto.ByteVector
    ) -> WebCore.PushCrypto.OptionalByteVector {
        guard
            let plainText = decryptAESGCMMessage(
                clientPublicKey: toArray(clientKeys.clientP256DHKeyPair.publicKey),
                clientPrivateKey: toArray(clientKeys.clientP256DHKeyPair.privateKey),
                sharedAuthSecret: toArray(clientKeys.sharedAuthSecret),
                serverPublicKey: toArray(serverP256DHPublicKey),
                salt: toArray(salt),
                payload: toArray(payload)
            )
        else {
            return WebCore.PushCrypto.OptionalByteVector()
        }
        return WebCore.PushCrypto.OptionalByteVector(toByteVector(plainText))
    }

    private static let emptyPushMessageUTF8Bytes: [UInt8] = []

    /// Implements `decodePushMessageTextUTF8(_:)`.
    @cxx
    @implementation
    public static func decodePushMessageTextUTF8(_ data: WebCore.PushCrypto.ByteVector) -> WTF.String {
        let bytes = toArray(data)
        if bytes.isEmpty {
            return WTF.makeStringFromLatin1Characters(emptyPushMessageUTF8Bytes.span)
        }
        // Strip a leading UTF-8 BOM per the WHATWG Encoding Standard's UTF-8 decode algorithm.
        let slice: ArraySlice<UInt8> =
            if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
                bytes[3...]
            } else {
                bytes[...]
            }
        if slice.isEmpty {
            return WTF.makeStringFromLatin1Characters(emptyPushMessageUTF8Bytes.span)
        }
        return sqliteWTFString(Swift.String(decoding: slice, as: UTF8.self))
    }
}

// MARK: - PushSubscriptionIdentifier & PushSubscriptionData

extension WebCore {
    // Do not change this without thinking about backwards compatibility. Topics are persisted in both PushDatabase and APS.
    /// Implements `makePushTopic(_:_:)`.
    @cxx
    @implementation
    public static func makePushTopic(
        _ set: WebCore.PushSubscriptionSetIdentifier,
        _ scope: WTF.String
    ) -> WTF.String {
        var result = sqliteSwiftString(set.bundleIdentifier)
        if !set.pushPartition.isEmpty() {
            result += " part:"
            result += sqliteSwiftString(set.pushPartition)
        }
        if let uuid = set.optionalDataStoreIdentifier().value {
            result += " ds:"
            result += sqliteSwiftString(uuid.toString())
        }
        result += " "
        result += sqliteSwiftString(scope)
        return sqliteWTFString(result)
    }
}

extension WebCore.PushSubscriptionSetIdentifier {
    /// Implements `debugDescriptionFor(_:)`.
    @cxx
    @implementation
    public static func debugDescriptionFor(_ set: WebCore.PushSubscriptionSetIdentifier) -> WTF.String {
        var result = "["
        result += sqliteSwiftString(set.bundleIdentifier)
        if !set.pushPartition.isEmpty() {
            result += " part:"
            result += sqliteSwiftString(set.pushPartition)
        }
        if let uuid = set.optionalDataStoreIdentifier().value {
            result += " ds:"
            result += Swift.String(sqliteSwiftString(uuid.toString()).prefix(8))
        }
        result += "]"
        return sqliteWTFString(result)
    }
}

extension WebCore.PushSubscriptionData {
    /// Implements `isolatedCopyValue(_:)`.
    @cxx
    @implementation
    public static func isolatedCopyValue(_ data: WebCore.PushSubscriptionData) -> WebCore.PushSubscriptionData {
        WebCore.PushSubscriptionData(
            identifier: data.identifier,
            endpoint: data.endpoint.isolatedCopy(),
            expirationTime: data.expirationTime,
            serverVAPIDPublicKey: data.serverVAPIDPublicKey,
            clientECDHPublicKey: data.clientECDHPublicKey,
            sharedAuthenticationSecret: data.sharedAuthenticationSecret
        )
    }
}
