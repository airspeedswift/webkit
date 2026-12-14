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

import Synchronization
internal import WebCore_Private.CurlSwiftBoundary

// What a transfer does with what curl's callbacks give it, on the scheduler's thread. The request's Swift conforms.
protocol CurlTransferClient: AnyObject, Sendable {
    // One header line, its CRLF included.
    func didReceiveHeaderLine(_ line: Span<UInt8>) -> WebCore.CurlWriteAnswer
    // A piece of the body.
    func didReceiveData(_ data: Span<UInt8>) -> WebCore.CurlWriteAnswer
    // The next piece of the request's body, written at the start of the buffer: the count written, 0 at the end, nil to
    // fail the transfer.
    func willSendData(_ buffer: inout MutableSpan<UInt8>) -> Int?
    // What curl's debug callback gave: the request header curl sent, or anything else.
    func didReceiveDebugInfo(_ kind: WebCore.CurlDebugInfoKind, _ data: Span<UInt8>)
}

// The transfers curl holds, by the identifier each one's easy handle (WebCore::CurlEasyHandle) gives curl's callbacks.
// A callback for a transfer that has gone finds nothing and fails the transfer.
final class CurlTransfers: Sendable {
    static let shared = CurlTransfers()

    private let transfers = Mutex<[WebCore.CurlTransferIdentifier: any CurlTransferClient]>([:])
    private let lastIdentifier = Atomic<UInt64>(0)

    // The identifier, which is never 0 and never given twice.
    func add(_ client: any CurlTransferClient) -> WebCore.CurlTransferIdentifier {
        let identifier = lastIdentifier.add(1, ordering: .relaxed).newValue
        transfers.withLock { $0[identifier] = client }
        return identifier
    }

    // An identifier for a client still being made, which insert(_:_:) then gives it.
    func nextIdentifier() -> WebCore.CurlTransferIdentifier {
        lastIdentifier.add(1, ordering: .relaxed).newValue
    }

    func insert(_ client: any CurlTransferClient, _ identifier: WebCore.CurlTransferIdentifier) {
        transfers.withLock { $0[identifier] = client }
    }

    func remove(_ identifier: WebCore.CurlTransferIdentifier) {
        _ = transfers.withLock { $0.removeValue(forKey: identifier) }
    }

    func client(_ identifier: WebCore.CurlTransferIdentifier) -> (any CurlTransferClient)? {
        transfers.withLock { $0[identifier] }
    }

    // The transfers held, which every test ends with at 0.
    var count: Int { transfers.withLock { $0.count } }
}

/// The transfers curl holds, for the tests, which check it is 0 at their end.
@_expose(Cxx)
public func curlTransferCountForTesting() -> Int {
    CurlTransfers.shared.count
}

// The entries curl's trampolines call (CurlSwiftBoundary.cpp), on the curl thread, for the transfer named by the
// identifier. Each one's buffer is curl's: it stays allocated, at its length, for the call, and nothing but this call
// reads or writes it while the call runs (curl calls one callback of a transfer at a time, and neither it nor any other
// thread touches the buffer until the callback returns). Its elements are bytes, which have no invalid bit patterns.
// FIXME: receive the buffer as a Span once Swift can take a std::span safely (rdar://186723514).

// CURLOPT_HEADERFUNCTION: one header line. A transfer not found fails.
@_expose(Cxx)
func curlTransferDidReceiveHeaderLine(_ identifier: WebCore.CurlTransferIdentifier, _ line: CurlSpanConstByte) -> WebCore.CurlWriteAnswer {
    let line = unsafe Span<UInt8>(_unsafeCxxSpan: line)
    guard let client = CurlTransfers.shared.client(identifier) else {
        return .FailedWithZero
    }
    return client.didReceiveHeaderLine(line)
}

// CURLOPT_WRITEFUNCTION: a piece of the body. A transfer not found fails.
@_expose(Cxx)
func curlTransferDidReceiveData(_ identifier: WebCore.CurlTransferIdentifier, _ data: CurlSpanConstByte) -> WebCore.CurlWriteAnswer {
    let data = unsafe Span<UInt8>(_unsafeCxxSpan: data)
    guard let client = CurlTransfers.shared.client(identifier) else {
        return .FailedWithZero
    }
    return client.didReceiveData(data)
}

// CURLOPT_READFUNCTION: the count written at the start of the buffer, 0 at the end, -1 to fail the transfer. The
// buffer is curl's output only: nothing reads it while the span exists, and it overlaps no input.
@_expose(Cxx)
func curlTransferWillSendData(_ identifier: WebCore.CurlTransferIdentifier, _ buffer: CurlSpanByte) -> Int {
    var buffer = unsafe MutableSpan<UInt8>(_unsafeCxxSpan: buffer)
    guard let client = CurlTransfers.shared.client(identifier),
        let written = client.willSendData(&buffer), written >= 0, written <= buffer.count
    else {
        return -1
    }
    return written
}

// CURLOPT_DEBUGFUNCTION: what curl reports of the transfer, the request header it sent included.
@_expose(Cxx)
func curlTransferDidReceiveDebugInfo(
    _ identifier: WebCore.CurlTransferIdentifier,
    _ kind: WebCore.CurlDebugInfoKind,
    _ data: CurlSpanConstByte
) {
    let data = unsafe Span<UInt8>(_unsafeCxxSpan: data)
    CurlTransfers.shared.client(identifier)?.didReceiveDebugInfo(kind, data)
}
