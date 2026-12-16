// Copyright (C) 2013 University of Szeged
// Copyright (C) 2018 Sony Interactive Entertainment Inc.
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
// THIS SOFTWARE IS PROVIDED BY UNIVERSITY OF SZEGED ``AS IS'' AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL UNIVERSITY OF SZEGED OR
// CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
// EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
// PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
// PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
// OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

internal import WebCore_Private.Core.CurlParsersSwiftTypes
internal import WebCore_Private.Core.ParsedContentType
internal import WebCore_Private.Core.SecurityPoliciesSwiftTypes
internal import WebCore_Private.CurlSwiftBoundary
internal import WebCore_Private.HTTPHeaderParsersTypes
internal import wtf.Core.text.WTFString

// What a multipart parser gives its client, on the parser's thread: CurlRequestTransfer. CurlMultipartHandle's C++ client
// is called through its CurlMultipartHandleCalls instead.
protocol CurlMultipartParserClient: AnyObject {
    func didReceiveHeaderFromMultipart(_ headers: [WTF.String])
    func didReceiveDataFromMultipart(_ data: Span<UInt8>)
    func didCompleteFromMultipart()
}

// The parser of a multipart/x-mixed-replace body (RFC 2046, section 5.1.1), which hands each part's headers and data to
// its client as they arrive. CurlMultipartHandle (CurlMultipartHandle.cpp) holds one for its C++ callers; the request's
// Swift holds one itself. It is used on one thread at a time, the one curl's callbacks run on.
//
// Every method the C++ calls is in the class body: @_expose(Cxx) does not reach an extension's members.
@_expose(Cxx)
final class CurlMultipartParser {
    // FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
    enum State {
        case findBoundaryStart
        case inHeader
        case waitingForHeaderProcessing
        case inBody
        case waitingForTerminate
        case terminating
        case end
    }

    private enum ParseHeadersResult {
        case success
        case needMoreData
        case headerSizeTooLarge
    }

    private struct FindBoundaryResult {
        var isSyntaxError = false
        var hasBoundary = false
        var hasCloseDelimiter = false
        var processed = 0
        var dataEnd = 0
    }

    // A part's header block, its terminator included, of at most this many bytes; the bytes buffered while no
    // terminator has arrived are held to the same limit.
    static let maxHeaderSize = 300 * 1024

    // The buffer starts with this capacity and grows past it (a header block can take up to maxHeaderSize).
    static let initialBufferCapacity = 32 * 1024

    // The bytes the parser has consumed are kept at the front of the buffer, behind readOffset, until there are at
    // least this many: then they are removed before the next bytes are appended. Each removal copies only the bytes
    // not yet consumed, so the cost of a body is linear in its length.
    static let compactionThreshold = 32 * 1024

    // The request's transfer, which holds this parser; nil for CurlMultipartHandle's, whose C++ client is called through
    // the calls each of its entry points takes.
    private weak var client: (any CurlMultipartParserClient)?
    // "--" and the boundary parameter, as Latin-1.
    private let boundary: [UInt8]
    private var buffer: [UInt8] = []
    private var readOffset = 0
    private var headers: [WTF.String] = []
    private var state = State.findBoundaryStart
    private var didCompleteMessageFlag = false
    private var hasErrorFlag = false

    // CurlMultipartHandle's parser, whose client calls go to the calls its C++ gives each entry point.
    @_expose(Cxx)
    init(boundary: consuming WTF.String) {
        self.client = nil
        self.boundary = curlMultipartBoundaryBytes(boundary)
        buffer.reserveCapacity(Self.initialBufferCapacity)
    }

    init(client: any CurlMultipartParserClient, boundary: consuming WTF.String) {
        self.client = client
        self.boundary = curlMultipartBoundaryBytes(boundary)
        buffer.reserveCapacity(Self.initialBufferCapacity)
    }

    init(client: any CurlMultipartParserClient, boundaryBytes: [UInt8]) {
        self.client = client
        self.boundary = boundaryBytes
        buffer.reserveCapacity(Self.initialBufferCapacity)
    }

    // CurlMultipartHandle::createIfNeeded: a parser when the response is multipart/x-mixed-replace with a boundary.
    static func createIfNeeded(
        _ client: any CurlMultipartParserClient,
        _ responseHeaders: borrowing WebCore.CurlMultipartHeaderVector
    ) -> CurlMultipartParser? {
        guard let boundary = curlMultipartBoundary(responseHeaders) else {
            return nil
        }
        return CurlMultipartParser(client: client, boundaryBytes: boundary)
    }

    var completed: Bool { didCompleteMessageFlag }
    var hasError: Bool { hasErrorFlag }

    @_expose(Cxx)
    func isCompleted() -> Bool {
        didCompleteMessageFlag
    }

    @_expose(Cxx)
    func isInError() -> Bool {
        hasErrorFlag
    }

    // A call to the parser's client: the part's headers, a piece of its body, or the end of the message.
    private enum ClientCall {
        case header([WTF.String])
        case data([UInt8])
        case complete
    }

    // Makes `call` on the request's transfer, the client of a parser made with init(client:boundary:).
    private func callClient(_ clientCall: ClientCall) {
        switch clientCall {
        case .header(let headers):
            client?.didReceiveHeaderFromMultipart(headers)
        case .data(let part):
            client?.didReceiveDataFromMultipart(part.span)
        case .complete:
            client?.didCompleteFromMultipart()
        }
    }

    // Makes `call` on CurlMultipartHandle's C++ client, through the calls it made for the parser.
    private static func call(_ clientCall: ClientCall, _ calls: borrowing WebCore.CurlMultipartHandleCalls) {
        switch clientCall {
        case .header(let headers):
            var cxxHeaders = WebCore.CurlMultipartHeaderVector()
            for header in headers {
                cxxHeaders.append(consuming: header)
            }
            calls.didReceiveHeader(cxxHeaders)
        case .data(let part):
            WebCore.curlMultipartCallDidReceiveData(calls, part.span)
        case .complete:
            calls.didComplete()
        }
    }

    // CurlMultipartHandle::didReceiveMessage, from C++ (curlMultipartParserDidReceiveMessage).
    func didReceiveMessage(_ data: Span<UInt8>, calls: borrowing WebCore.CurlMultipartHandleCalls) {
        didReceiveMessage(data) { Self.call($0, calls) }
    }

    func didReceiveMessage(_ data: Span<UInt8>) {
        didReceiveMessage(data) { callClient($0) }
    }

    private func didReceiveMessage(_ data: Span<UInt8>, _ emit: (ClientCall) -> Void) {
        if state == .waitingForTerminate || state == .end || didCompleteMessageFlag {
            return // The handler is closed down so ignore everything.
        }

        append(data)

        while processContent(emit) {}
    }

    @_expose(Cxx)
    func completeHeaderProcessing(calls: borrowing WebCore.CurlMultipartHandleCalls) {
        completeHeaderProcessing { Self.call($0, calls) }
    }

    func completeHeaderProcessing() {
        completeHeaderProcessing { callClient($0) }
    }

    private func completeHeaderProcessing(_ emit: (ClientCall) -> Void) {
        if state == .waitingForTerminate || state == .end {
            return // The handler is closed down so ignore everything.
        }

        precondition(state == .waitingForHeaderProcessing)

        state = .inBody

        while processContent(emit) {}
    }

    @_expose(Cxx)
    func didCompleteMessage(calls: borrowing WebCore.CurlMultipartHandleCalls) {
        didCompleteMessage { Self.call($0, calls) }
    }

    func didCompleteMessage() {
        didCompleteMessage { callClient($0) }
    }

    private func didCompleteMessage(_ emit: (ClientCall) -> Void) {
        if state == .end {
            return // The handler is closed down so ignore everything.
        }

        didCompleteMessageFlag = true

        if state == .waitingForTerminate {
            state = .terminating
        }

        while processContent(emit) {}
    }

    // MARK: The buffer

    private var unconsumedCount: Int {
        // readOffset never passes the end of the buffer.
        buffer.count &- readOffset
    }

    private func append(_ data: Span<UInt8>) {
        if readOffset >= Self.compactionThreshold {
            buffer.removeSubrange(0..<readOffset)
            readOffset = 0
        }
        for index in data.indices {
            buffer.append(data[index])
        }
    }

    private func consume(_ count: Int) {
        // count is at most unconsumedCount, which is less than buffer.count.
        readOffset &+= count
        if readOffset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            readOffset = 0
        }
    }

    // MARK: Parsing

    private func processContent(_ emit: (ClientCall) -> Void) -> Bool {
        switch state {
        case .findBoundaryStart, .inBody:
            let result = findBoundary()
            if result.isSyntaxError {
                hasErrorFlag = true
                state = .end
                return false
            }

            if state == .inBody && result.dataEnd != 0 {
                // The client may call back into this parser, which appends to the buffer, so it is given a copy of
                // the part's bytes rather than a span that borrows the buffer for the call.
                let part = Array(buffer[readOffset..<(readOffset + result.dataEnd)])
                emit(.data(part))
            }

            if result.processed != 0 {
                consume(result.processed)
            }

            if !result.hasBoundary || result.hasCloseDelimiter {
                if didCompleteMessageFlag {
                    state = .terminating
                    return true
                }

                if result.hasCloseDelimiter {
                    state = .waitingForTerminate
                }

                return false
            }

            headers.removeAll()
            state = .inHeader
            return true

        case .inHeader:
            switch parseHeadersIfPossible() {
            case .success:
                let partHeaders = headers
                headers.removeAll()
                state = .waitingForHeaderProcessing
                emit(.header(partHeaders))
                return true

            case .needMoreData:
                if didCompleteMessageFlag {
                    state = .terminating
                    return true
                }
                return false

            case .headerSizeTooLarge:
                hasErrorFlag = true
                state = .end
                return false
            }

        case .waitingForHeaderProcessing:
            // Wait until completeHeaderProcessing() is called.
            return false

        case .waitingForTerminate:
            // Wait until didCompleteMessage() is called.
            return false

        case .terminating:
            state = .end
            emit(.complete)
            return false

        case .end:
            return false
        }
    }

    private func findBoundary() -> FindBoundaryResult {
        var result = FindBoundaryResult()

        let content = buffer.span.extracting(readOffset..<buffer.count)
        let contentLength = content.count
        let boundaryLength = boundary.count

        guard let matchedIndex = curlMultipartFind(boundary.span, in: content, from: 0) else {
            if !didCompleteMessageFlag {
                // Not enough data to check the boundary (temporarily retain "initial CRLF + (boundary - 1)" bytes for
                // the next search). The lengths are narrowed to int, as the C++ narrowed them; the arithmetic after is
                // 64-bit, where the C++'s int arithmetic could overflow, which has no defined result.
                let length = Int64(Int32(truncatingIfNeeded: contentLength))
                let retained = Int64(Int32(truncatingIfNeeded: boundaryLength))
                result.dataEnd = Int(max(length - retained + 1 - 2, 0))
            } else {
                result.dataEnd = contentLength
            }

            result.processed = result.dataEnd
            return result
        }

        var matchedStart = matchedIndex
        // A match lies within the content, so its end does too.
        var matchedEnd = matchedIndex &+ boundaryLength

        // The initial CRLF is considered to be attached to the boundary delimiter line rather than part of the
        // preceding part (RFC 2046, section 5.1.1).
        if matchedStart >= 2 && content[matchedStart - 2] == 0x0D && content[matchedStart - 1] == 0x0A {
            matchedStart -= 2
        } else if matchedStart >= 1 && content[matchedStart - 1] == 0x0A {
            matchedStart -= 1
        }

        result.dataEnd = matchedStart
        result.processed = result.dataEnd

        // Check the close delimiter.
        if contentLength - matchedEnd < 2 {
            if !didCompleteMessageFlag {
                // Not enough data to check the close delimiter.
                return result
            }
        } else if content[matchedEnd] == 0x2D && content[matchedEnd + 1] == 0x2D {
            result.hasBoundary = true
            result.hasCloseDelimiter = true
            result.processed = matchedEnd + 2
            return result
        }

        // Skip transport padding.
        while matchedEnd < contentLength && (content[matchedEnd] == 0x20 || content[matchedEnd] == 0x09) {
            matchedEnd += 1
        }

        // There should be a CR and an LF, but servers send a lone LF too, which is accepted.
        if contentLength - matchedEnd >= 2 && content[matchedEnd] == 0x0D && content[matchedEnd + 1] == 0x0A {
            matchedEnd += 2
        } else if contentLength - matchedEnd >= 1 && content[matchedEnd] == 0x0A {
            matchedEnd += 1
        } else if matchedEnd >= contentLength {
            // Not enough data to check the boundary.
            return result
        } else {
            result.isSyntaxError = true
            return result
        }

        result.hasBoundary = true
        result.processed = matchedEnd
        return result
    }

    private func parseHeadersIfPossible() -> ParseHeadersResult {
        let content = buffer.span.extracting(readOffset..<buffer.count)
        let contentLength = content.count

        // Check if we have the header closing strings.
        let end: Int
        if let index = curlMultipartFind(curlMultipartCRLFCRLF.span, in: content, from: 0) {
            end = index + 4
        } else if let index = curlMultipartFind(curlMultipartLFLF.span, in: content, from: 0) {
            end = index + 2
        } else {
            if contentLength > Self.maxHeaderSize {
                return .headerSizeTooLarge
            }
            // Don't have the header closing string. Wait for more data.
            return .needMoreData
        }

        if end > Self.maxHeaderSize {
            return .headerSizeTooLarge
        }

        // Parse the HTTP headers. After each line the C++ loop's increment skips one more byte, which is kept.
        // parseHTTPHeader() resets the name and value on each call.
        var position = 0
        while position < end {
            let lineStart = position
            let lineBytes = content.extracting(lineStart..<end)
            let line = httpHeaderLine(lineBytes, strict: false)
            if line.consumed == 0 {
                break // No more header to parse.
            }

            position = lineStart + line.consumed

            // The name should not be empty, but the value could be empty.
            guard let name = line.name, name.length != 0 else {
                break
            }

            // parseHTTPHeader() fails (returns 0) when String::fromUTF8() of the value is null: the bytes are not
            // UTF-8, or there are none. The C++ checked that before the name, which is the same break.
            var value: Swift.String? = nil
            if let extent = line.value {
                var bytes: [UInt8] = []
                bytes.reserveCapacity(extent.length)
                for index in extent.start..<extent.end {
                    bytes.append(lineBytes[index])
                }
                guard !bytes.isEmpty, let decoded = Swift.String(validating: bytes, as: UTF8.self) else {
                    break
                }
                value = decoded
            }
            headers.append(curlMultipartHeaderString(lineBytes, name: name, value: value))
            position += 1
        }

        consume(end)
        return .success
    }
}

// MARK: Helpers

private let curlMultipartCRLFCRLF: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A]
private let curlMultipartLFLF: [UInt8] = [0x0A, 0x0A]

// The index of the first occurrence of `pattern` in `content` at or after `start`, as WTF's find() of a span in a span.
private func curlMultipartFind(_ pattern: Span<UInt8>, in content: Span<UInt8>, from start: Int) -> Int? {
    let patternLength = pattern.count
    let contentLength = content.count
    if patternLength == 0 {
        return start <= contentLength ? start : nil
    }
    if patternLength > contentLength {
        return nil
    }
    let first = pattern[0]
    let lastStart = contentLength - patternLength
    var index = start
    while index <= lastStart {
        if content[index] == first {
            var matched = 1
            while matched < patternLength && content[index + matched] == pattern[matched] {
                matched += 1
            }
            if matched == patternLength {
                return index
            }
        }
        index += 1
    }
    return nil
}

// makeString(name, ": "_s, value, "\r\n"_s), with the name's Latin-1 bytes and the value decoded from UTF-8, as
// parseHTTPHeader() gives them (the value is absent when the line has none). String::fromUTF8() makes a value with any
// non-ASCII character 16-bit, even one that fits in Latin-1, and makeString() is then 16-bit too, so the line is made
// 8-bit only when the value is ASCII.
private func curlMultipartHeaderString(
    _ line: Span<UInt8>,
    name: HTTPHeaderSubstringExtent,
    value: Swift.String?
) -> WTF.String {
    var units: [UInt16] = []
    var isASCII = true
    for index in name.start..<name.end {
        units.append(UInt16(line[index]))
    }
    units.append(0x3A)
    units.append(0x20)
    if let value {
        for unit in value.utf16 {
            if unit > 0x7F {
                isASCII = false
            }
            units.append(unit)
        }
    }
    units.append(0x0D)
    units.append(0x0A)
    if isASCII {
        var latin1: [UInt8] = []
        latin1.reserveCapacity(units.count)
        for unit in units {
            latin1.append(UInt8(truncatingIfNeeded: unit))
        }
        return WTF.makeStringFromLatin1Characters(latin1.span)
    }
    return WTF.makeStringFromUTF16Characters(units.span)
}

// `makeString("--"_s, boundary).latin1()`: a code unit past Latin-1 is '?'.
private func curlMultipartBoundaryBytes(_ boundary: borrowing WTF.String) -> [UInt8] {
    var bytes: [UInt8] = [0x2D, 0x2D]
    let characters: Span<UInt8> = WebCore.securityPoliciesSpan8(boundary)
    if !characters.isEmpty {
        for index in characters.indices {
            bytes.append(characters[index])
        }
        return bytes
    }
    let units: Span<UInt16> = boundary.checkedSpan16()
    for index in units.indices {
        let unit = units[index]
        bytes.append(unit > 0xFF ? 0x3F : UInt8(truncatingIfNeeded: unit))
    }
    return bytes
}

private let curlMultipartContentTypePrefix: [UInt8] = Array("content-type:".utf8)
private let curlMultipartMixedReplace: [UInt8] = Array("multipart/x-mixed-replace".utf8)
private let curlMultipartBoundaryName: [UInt8] = Array("boundary".utf8)

// Whether `characters` start with `prefix`, ignoring ASCII case; `prefix` is lowercase ASCII.
func curlMultipartStartsWithIgnoringASCIICase<CodeUnit: FixedWidthInteger & UnsignedInteger>(
    _ characters: Span<CodeUnit>,
    _ prefix: [UInt8]
) -> Bool {
    if characters.count < prefix.count {
        return false
    }
    for index in prefix.indices {
        var unit = UInt32(truncatingIfNeeded: characters[index])
        if unit >= 0x41 && unit <= 0x5A {
            unit |= 0x20
        }
        if unit != UInt32(prefix[index]) {
            return false
        }
    }
    return true
}

// equalLettersIgnoringASCIICase() with a lowercase ASCII literal, which sets bit 0x20 of every code unit (a carriage
// return matches a hyphen).
private func curlMultipartEqualLettersIgnoringASCIICase(_ string: borrowing WTF.String, _ literal: [UInt8]) -> Bool {
    if Int(string.length()) != literal.count {
        return false
    }
    let characters: Span<UInt8> = WebCore.securityPoliciesSpan8(string)
    if !characters.isEmpty {
        return HTTPHeaderCodeUnits.equalLettersIgnoringASCIICase(characters, literal.span)
    }
    let units: Span<UInt16> = string.checkedSpan16()
    return HTTPHeaderCodeUnits.equalLettersIgnoringASCIICase(units, literal.span)
}

private func curlMultipartIsContentTypeHeader(_ header: borrowing WTF.String) -> Bool {
    let characters: Span<UInt8> = WebCore.securityPoliciesSpan8(header)
    if !characters.isEmpty {
        return curlMultipartStartsWithIgnoringASCIICase(characters, curlMultipartContentTypePrefix)
    }
    let units: Span<UInt16> = header.checkedSpan16()
    return curlMultipartStartsWithIgnoringASCIICase(units, curlMultipartContentTypePrefix)
}

// extractBoundary(): the first "Content-Type:" header decides. Its value, parsed by ParsedContentType, must be
// multipart/x-mixed-replace with a boundary parameter that is not empty. The result is that parameter, or nil.
private func curlMultipartBoundaryParameter(_ responseHeaders: borrowing WebCore.CurlMultipartHeaderVector) -> WTF.String? {
    let count = responseHeaders.size()
    var index = 0
    while index < count {
        let header = responseHeaders[index]
        index += 1
        guard curlMultipartIsContentTypeHeader(header) else {
            continue
        }
        // "content-type:" is 13 code units, all ASCII, which the header starts with.
        let value = header.substring(UInt32(curlMultipartContentTypePrefix.count), UInt32.max)
        let contentType = WebCore.curlParseContentType(value, WTF.makeStringFromLatin1Characters(curlMultipartBoundaryName.span))
        guard contentType.isValid else {
            return nil
        }
        guard curlMultipartEqualLettersIgnoringASCIICase(contentType.mimeType, curlMultipartMixedReplace) else {
            return nil
        }
        let boundary = contentType.parameter
        if boundary.isEmpty() {
            return nil
        }
        return boundary
    }
    return nil
}

private func curlMultipartBoundary(_ responseHeaders: borrowing WebCore.CurlMultipartHeaderVector) -> [UInt8]? {
    guard let boundary = curlMultipartBoundaryParameter(responseHeaders) else {
        return nil
    }
    return curlMultipartBoundaryBytes(boundary)
}

// CurlMultipartHandle::createIfNeeded's boundary parameter, for its C++: the null string when the response is not
// multipart/x-mixed-replace with a boundary. CurlMultipartParser(client:boundary:) puts "--" in front.
@_expose(Cxx)
func curlMultipartBoundaryForResponse(_ responseHeaders: borrowing WebCore.CurlMultipartHeaderVector) -> WTF.String {
    curlMultipartBoundaryParameter(responseHeaders) ?? WTF.String()
}

/// `CurlMultipartHandle::didReceiveMessage`: the body bytes curl gave the transfer.
///
/// The span is the caller's: it stays allocated, at its length, for the call, and nothing writes it while the call
/// runs. Its elements are bytes, which have no invalid bit patterns.
/// FIXME: Receive the bytes as a Span once Swift can take a std::span safely (rdar://186723514).
@_expose(Cxx)
func curlMultipartParserDidReceiveMessage(
    _ parser: CurlMultipartParser,
    _ data: CurlSpanConstByte,
    _ calls: borrowing WebCore.CurlMultipartHandleCalls
) {
    let data = unsafe Span<UInt8>(_unsafeCxxSpan: data)
    parser.didReceiveMessage(data, calls: calls)
}
