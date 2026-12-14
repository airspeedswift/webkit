/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
 * BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
 * THE POSSIBILITY OF SUCH DAMAGE.
 */

#pragma once

// The types the curl back end's exposed Swift functions take, which WebCore's generated Swift header names
// (WebCore-Swift.h includes this, not CurlSwiftBoundary.h, which brings in curl's, OpenSSL's and Windows' headers).

#include "ProtectionSpaceBase.h"
#include <cstdint>
#include <span>

// The buffers curl's callbacks give a transfer, as Swift receives them.
using CurlSpanConstByte = std::span<const uint8_t>;
using CurlSpanByte = std::span<uint8_t>;

namespace WebCore {

// Named by the generated header's thunks, which take it by reference: OpenSSLSwiftBoundary.h defines it.
class OpenSSLCertificateStack;

// What only curlCreateSchedulerThread, curlCallOnMainThread (CurlSwiftBoundary.h) and curlCreateStreamThread
// (CurlStreamSwiftBoundary.h) make, through CurlSwiftEntryKeyMaker, which CurlSwiftBoundary.cpp alone defines, for the
// Swift entries they call (curlSchedulerThreadMain, curlRunMainThreadHop, curlStreamThreadMain). Its constructor is
// private to that maker, so those three calls are the only way into the entries.
class CurlSwiftEntryKey {
public:
    CurlSwiftEntryKey(const CurlSwiftEntryKey&) = default;

private:
    CurlSwiftEntryKey() = default;
    friend struct CurlSwiftEntryKeyMaker;
};

// A transfer's identifier, which the Swift transfer table gives: never 0, never given twice. A callback for a transfer
// the table no longer has fails the transfer.
using CurlTransferIdentifier = uint64_t;

// What curl's debug callback was given (curl_infotype), as the transfer's Swift reads it.
enum class CurlDebugInfoKind : uint8_t {
    Other,
    HeaderOut,
};

// What a header or write callback tells curl: the bytes were taken, pause the transfer, or fail it (with
// CURL_WRITEFUNC_ERROR where curl has it, or with 0).
enum class CurlWriteAnswer : uint8_t {
    Taken,
    Pause,
    Failed,
    FailedWithZero,
};

} // namespace WebCore
