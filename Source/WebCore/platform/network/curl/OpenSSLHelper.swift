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

internal import WebCore_Private.CurlSwiftBoundary

// The curl back end's certificate code: the chains a transfer's certificate information carries, the summary WebCore
// shows for a certificate. OpenSSLSwiftBoundary.h owns the certificates and chains, and gives this their fields copied.
// A connection's chain, TLS version and cipher are its transfer handle's (CurlTransferHandle.swift).
enum OpenSSLCertificates {
    // A chain of PEM blocks, copied out of WebCore's form.
    static func pemChain(_ chain: borrowing WebCore.CertificateInfo.CertificateChain) -> [[UInt8]] {
        var result: [[UInt8]] = []
        let count = chain.size()
        result.reserveCapacity(count)
        var index = 0
        while index < count {
            result.append(bytes(of: chain[index]))
            index += 1
        }
        return result
    }

    // CertificateInfo's verification error is an int, as OpenSSL's verify result is.
    static func makeCertificateInfo(verifyResult: Int, chain: [[UInt8]]) -> WebCore.CertificateInfo {
        WebCore.CertificateInfo(Int32(truncatingIfNeeded: verifyResult), consuming: makeCertificateChain(chain))
    }

    static func makeCertificateChain(_ chain: [[UInt8]]) -> WebCore.CertificateInfo.CertificateChain {
        var certificates = WebCore.CertificateInfo.CertificateChain()
        for certificate in chain {
            // An empty span may have no address, which the conversion to std::span traps on.
            certificates.append(
                consuming: certificate.isEmpty ? WebCore.CertificateInfo.Certificate() : WebCore.openSSLCopyBytes(certificate.span)
            )
        }
        return certificates
    }

    // MARK: The summary

    // A certificate's summary, as SecCertificateCopySubjectSummary on macOS: the subject is the common name, else the
    // organization, else the whole subject name.
    struct Summary: Equatable {
        // Latin-1 bytes; nil for WTF's null string.
        var subject: [UInt8]?
        var validFrom: Double?
        var validUntil: Double?
        var dnsNames: [[UInt8]] = []
        var ipAddresses: [[UInt8]] = []
    }

    // What the summary reads of a certificate (certificateFields(pem:)).
    struct Fields {
        var hasCommonNameOrOrganization = false
        // Latin-1 bytes, as openSSLSubjectNameFlags() prints the subject name; read only where there is no common name
        // or organization, and nil where OpenSSL prints none.
        var printedSubjectName: [UInt8]?
        var notBefore: ASN1Time?
        var notAfter: ASN1Time?
        var alternativeNames: [AlternativeName]
    }

    // A subject alternative name the summary shows: a dNSName keeps only whether it is null (the summary prints the
    // pointer as a bool, as the C++ did), an iPAddress its bytes. Other types, and an iPAddress with no data, are left
    // out.
    struct AlternativeName {
        var isDNSName = false
        var isPresent = false
        var ipAddress: [UInt8] = []
    }

    static func summary(_ certificate: Fields) -> Summary {
        var summary = Summary()
        // FIXME: "true" for every subject entry and DNS name, kept from the C++ implementation, whose
        // toString(const ASN1_STRING*) lost overload resolution to WTF::toString(const Types&...),
        // which prints the pointer as a bool.
        summary.subject = certificate.hasCommonNameOrOrganization ? printedPointer(true) : certificate.printedSubjectName
        summary.validFrom = certificate.notBefore.flatMap(secondsSinceEpoch)
        summary.validUntil = certificate.notAfter.flatMap(secondsSinceEpoch)
        for name in certificate.alternativeNames {
            if name.isDNSName {
                summary.dnsNames.append(printedPointer(name.isPresent))
            } else if let text = ipAddressText(name.ipAddress) {
                summary.ipAddresses.append(text)
            }
        }
        return summary
    }

    // WTF::toString of a pointer: printInternal(PrintStream&, bool) of whether it is null.
    private static func printedPointer(_ isNonNull: Bool) -> [UInt8] {
        Array((isNonNull ? "true" : "false").utf8)
    }

    // An ASN1_TIME's form and digits.
    struct ASN1Time {
        var type: Int32
        var data: [UInt8]
    }

    // UTCTIME is YYmmddHHMM[SS], GENERALIZEDTIME YYYYmmddHHMM[SS]. The fields are read as a local time by mktime, and
    // the local time offset at that instant added back, as the C++ this replaces does.
    static func secondsSinceEpoch(_ time: ASN1Time) -> Double? {
        let isUTCTime = time.type == V_ASN1_UTCTIME
        guard isUTCTime || time.type == V_ASN1_GENERALIZEDTIME else {
            return nil
        }
        let data = time.data
        let digitLength = isUTCTime ? 10 : 12
        guard data.count >= digitLength else {
            return nil
        }
        for index in 0..<digitLength where !isASCIIDigit(data[index]) {
            return nil
        }
        func number(_ index: Int) -> Int32 {
            (Int32(data[index]) - 0x30) * 10 + (Int32(data[index + 1]) - 0x30)
        }
        var fields = tm()
        if isUTCTime {
            fields.tm_year = number(0)
            if fields.tm_year < 50 {
                fields.tm_year += 100
            }
        } else {
            fields.tm_year = number(0) * 100 + number(2) - 1900
        }
        let start = isUTCTime ? 2 : 4
        fields.tm_mon = number(start) - 1
        guard (0...11).contains(fields.tm_mon) else {
            return nil
        }
        fields.tm_mday = number(start + 2)
        fields.tm_hour = number(start + 4)
        fields.tm_min = number(start + 6)
        if data.count >= digitLength + 2 && isASCIIDigit(data[start + 8]) && isASCIIDigit(data[start + 9]) {
            fields.tm_sec = number(start + 8)
        }
        let localTime = Double(localTimeToSeconds(&fields))
        let offset = WTF.calculateLocalTimeOffset(localTime * 1000.0, WTF.TimeType.UTCTime)
        return localTime + Double(offset.offset) / 1000.0
    }

    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte)
    }

    // MARK: Addresses

    // IPv4 as four decimal bytes; IPv6 as canonicalIPv6Address gives it; other lengths none.
    static func ipAddressText(_ address: [UInt8]) -> [UInt8]? {
        switch address.count {
        case 4:
            return Array(address.map { Swift.String($0) }.joined(separator: ".").utf8)
        case 16:
            return canonicalIPv6Address(address)
        default:
            return nil
        }
    }

    // RFC 5952: lowercase hexadecimal without leading zeros, and the first longest run of two or more zero words as "::".
    static func canonicalIPv6Address(_ bytes: [UInt8]) -> [UInt8] {
        precondition(bytes.count == 16)
        func word(_ index: Int) -> UInt16 {
            UInt16(bytes[2 * index]) << 8 | UInt16(bytes[2 * index + 1])
        }
        var longestRun: Range<Int>?
        var runStart: Int?
        for index in 0..<8 {
            guard word(index) == 0 else {
                runStart = nil
                continue
            }
            let start = runStart ?? index
            runStart = start
            if index - start + 1 > longestRun?.count ?? 0 {
                longestRun = start..<(index + 1)
            }
        }
        if let run = longestRun, run.count < 2 {
            longestRun = nil
        }
        var text: Swift.String = ""
        var index = 0
        while index < 8 {
            if let run = longestRun, index == run.lowerBound {
                text += text.isEmpty ? "::" : ":"
                index = run.upperBound
                continue
            }
            text += Swift.String(word(index), radix: 16)
            if index != 7 {
                text += ":"
            }
            index += 1
        }
        return Array(text.utf8)
    }

    // MARK: OpenSSL

    // The fields of the first certificate the PEM bytes hold: whether its subject name has a common name or an
    // organization entry with data, the printed subject name where it has neither, its validity times and its subject
    // alternative names; nil where they hold no certificate. Safe: the BIOs keep their own copies of the bytes, and the
    // BIOs, the certificate and what is read of it are this member's locals, freed or copied before it returns.
    fileprivate static func certificateFields(pem: [UInt8]) -> Fields? {
        // Safe: BIO_s_mem's method is static, and the BIO is freed on every return.
        guard let bio = unsafe BIO_new(BIO_s_mem()) else {
            return nil
        }
        defer {
            unsafe BIO_free(bio) // Safe: the BIO is this member's, and nothing reads it after this.
        }
        // Safe: BIO_write copies the bytes, which the array keeps alive for the call. A length that does not fit in an
        // int is truncated, as the C++ this replaces passes it, and BIO_write writes no more than the array holds.
        unsafe BIO_write(bio, pem, Int32(truncatingIfNeeded: pem.count))
        // Safe: as BIO_new_mem_buf's BIO, reading past the bytes gives end of file rather than a retry.
        unsafe BIO_ctrl(bio, BIO_C_SET_BUF_MEM_EOF_RETURN, 0, nil)
        // Safe: the BIO is this member's, and the certificate is freed on every return.
        guard let certificate = unsafe PEM_read_bio_X509(bio, nil, nil, nil) else {
            return nil
        }
        defer {
            unsafe X509_free(certificate) // Safe: the certificate is this member's, and nothing reads it after this.
        }
        // The subject name and its entries are the certificate's, which this member holds while it reads them.
        let subjectName = unsafe X509_get_subject_name(certificate) // Safe: the certificate is held for the call.
        let hasCommonNameOrOrganization: Bool
        subjectEntries: do {
            guard let name = unsafe subjectName else { // Safe: the name is the held certificate's.
                hasCommonNameOrOrganization = false
                break subjectEntries
            }
            for nid in [NID_commonName, NID_organizationName] {
                let index = unsafe X509_NAME_get_index_by_NID(name, nid, -1) // Safe: the name is the held certificate's.
                guard index >= 0 else {
                    continue
                }
                // Safe: the index is one X509_NAME_get_index_by_NID gave for the name, which the held certificate keeps.
                guard let entry = unsafe X509_NAME_get_entry(name, index) else {
                    continue
                }
                if unsafe X509_NAME_ENTRY_get_data(entry) != nil { // Safe: the entry is the held certificate's.
                    hasCommonNameOrOrganization = true
                    break subjectEntries
                }
            }
            hasCommonNameOrOrganization = false
        }
        // Where the subject name has neither, it is printed into a memory BIO of this member's and copied out of it
        // with BIO_read; nil where OpenSSL prints none.
        let printedSubjectName: [UInt8]?
        // Safe: the name is the held certificate's, and the BIO is freed when this block ends.
        if !hasCommonNameOrOrganization, let name = unsafe subjectName, let printed = unsafe BIO_new(BIO_s_mem()) {
            defer {
                unsafe BIO_free(printed) // Safe: the BIO is this member's, and nothing reads it after this.
            }
            // Safe: OpenSSL writes into the BIO, which is this member's, and reads the held certificate's name.
            if unsafe X509_NAME_print_ex(printed, name, 0, WebCore.openSSLSubjectNameFlags()) > 0 {
                let length = unsafe BIO_ctrl_pending(printed) // Safe: the BIO is this member's.
                var bytes = [UInt8](repeating: 0, count: Int(length))
                // Safe: BIO_read copies at most the array's count of bytes into it, which it keeps alive for the call.
                let read = unsafe BIO_read(printed, &bytes, Int32(truncatingIfNeeded: bytes.count))
                // Nothing read is WTF's null string, as the C++ gave for a memory BIO with no data.
                printedSubjectName = read > 0 ? Array(bytes.prefix(Int(read))) : nil
            } else {
                printedSubjectName = nil
            }
        } else {
            printedSubjectName = nil
        }
        // Each validity time is copied while the certificate is held. A null time, a null data or a negative length
        // gives no time, as in the C++ this replaces.
        let notBefore: ASN1Time?
        // Safe: the time is the held certificate's, borrowed (get0) and not freed, and its data is checked for null.
        if let time = unsafe X509_get0_notBefore(certificate), let data = unsafe ASN1_STRING_get0_data(time) {
            let length = unsafe ASN1_STRING_length(time) // Safe: the time is the held certificate's.
            if length >= 0 {
                // Safe: the string's data holds ASN1_STRING_length bytes, which the held certificate keeps.
                let bytes = (0..<Int(length)).map { index in unsafe data[index] }
                notBefore = ASN1Time(type: unsafe ASN1_STRING_type(time), data: bytes) // Safe: as above.
            } else {
                notBefore = nil
            }
        } else {
            notBefore = nil
        }
        let notAfter: ASN1Time?
        // Safe: the time is the held certificate's, borrowed (get0) and not freed, and its data is checked for null.
        if let time = unsafe X509_get0_notAfter(certificate), let data = unsafe ASN1_STRING_get0_data(time) {
            let length = unsafe ASN1_STRING_length(time) // Safe: the time is the held certificate's.
            if length >= 0 {
                // Safe: the string's data holds ASN1_STRING_length bytes, which the held certificate keeps.
                let bytes = (0..<Int(length)).map { index in unsafe data[index] }
                notAfter = ASN1Time(type: unsafe ASN1_STRING_type(time), data: bytes) // Safe: as above.
            } else {
                notAfter = nil
            }
        } else {
            notAfter = nil
        }
        // The subject alternative names are copied while the certificate is held; the stack X509_get_ext_d2i gives is a
        // copy this member owns and frees on every path. A null name, or an iPAddress with no data, gives nothing.
        var alternativeNames: [AlternativeName] = []
        // Safe: the certificate is held for the call, and the stack is freed below.
        if let names = unsafe X509_get_ext_d2i(certificate, NID_subject_alt_name, nil, nil) {
            defer {
                unsafe WebCore.openSSLFreeGeneralNames(names) // Safe: the stack is this member's, and nothing reads it after this.
            }
            var index: Int32 = 0
            while true {
                // Safe: the index is not past the end, which this reports, and the stack is this member's.
                let type = unsafe WebCore.openSSLGeneralNameType(names, index)
                // -2: past the last name; -1: a null name, which gives nothing.
                guard type != -2 else {
                    break
                }
                // Safe: as above; the string is the stack's, which is freed after this loop.
                let string = unsafe WebCore.openSSLGeneralNameString(names, index)
                index += 1
                if type == GEN_DNS {
                    alternativeNames.append(AlternativeName(isDNSName: true, isPresent: unsafe string != nil)) // Safe: only whether the string is null.
                } else if type == GEN_IPADD, let string = unsafe string, let data = unsafe ASN1_STRING_get0_data(string) { // Safe: the data is checked for null.
                    let length = unsafe ASN1_STRING_length(string) // Safe: the string is the stack's.
                    if length >= 0 {
                        // Safe: the string's data holds ASN1_STRING_length bytes, which the stack keeps until it is freed.
                        alternativeNames.append(AlternativeName(ipAddress: (0..<Int(length)).map { index in unsafe data[index] }))
                    }
                }
            }
        }
        return Fields(
            hasCommonNameOrOrganization: hasCommonNameOrOrganization,
            printedSubjectName: printedSubjectName,
            notBefore: notBefore,
            notAfter: notAfter,
            alternativeNames: alternativeNames
        )
    }

    // Safe: the fields are this member's local, which mktime normalizes in place.
    private static func localTimeToSeconds(_ fields: inout tm) -> time_t {
        unsafe mktime(&fields)
    }

    private static func bytes(of vector: borrowing WTF.VectorUInt8) -> [UInt8] {
        // Safe: the vector is borrowed for the whole member and the bytes are copied out before it returns.
        let span = unsafe Span<UInt8>(_unsafeCxxSpan: vector.span())
        var result: [UInt8] = []
        result.reserveCapacity(span.count)
        for index in span.indices {
            result.append(span[index])
        }
        return result
    }
}

// MARK: - The C++ that stays (OpenSSLHelper.cpp's declarations: the tests, the benchmark and
// CertificateInfoCurl.cpp call them)

// OpenSSL::createSummaryInfo: false where the bytes hold no certificate. The PEM bytes are the C++ caller's Vector,
// allocated at their length for the call; nothing writes them while it runs (OpenSSL only reads them); bytes have no
// invalid bit patterns. The summary is the caller's, which nothing else reaches during the call.
// FIXME: receive the bytes as a Span once Swift can take a std::span safely (rdar://186723514).
@_expose(Cxx)
func openSSLCertificateSummary(_ pem: CurlSpanConstByte, _ summary: inout WebCore.CertificateSummary) -> Bool {
    let pem = unsafe Span<UInt8>(_unsafeCxxSpan: pem)
    // An empty Span may have no address, which the conversion to std::span traps on; empty bytes hold no certificate.
    guard !pem.isEmpty else {
        return false
    }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(pem.count)
    for index in pem.indices {
        bytes.append(pem[index])
    }
    guard let certificate = OpenSSLCertificates.certificateFields(pem: bytes) else {
        return false
    }
    let result = OpenSSLCertificates.summary(certificate)
    summary.subject = makeWTFString(latin1: result.subject)
    if let validFrom = result.validFrom {
        summary.validFrom = WTF.Seconds(validFrom)
    }
    if let validUntil = result.validUntil {
        summary.validUntil = WTF.Seconds(validUntil)
    }
    for name in result.dnsNames {
        summary.dnsNames.append(consuming: makeWTFString(latin1: name))
    }
    for address in result.ipAddresses {
        summary.ipAddresses.append(consuming: makeWTFString(latin1: address))
    }
    return true
}

// A WTF string of Latin-1 bytes; nil is WTF's null string.
func makeWTFString(latin1 bytes: [UInt8]?) -> WTF.String {
    guard let bytes else {
        return WTF.String()
    }
    return WTF.String(WTF.latin1CharactersOfBytes(bytes.span))
}
