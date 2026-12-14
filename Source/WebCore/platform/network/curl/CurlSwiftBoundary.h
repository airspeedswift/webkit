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

// The curl back end's Swift boundary. curl calls its callbacks with a raw buffer and a user-data address; the
// trampolines (CurlSwiftBoundary.cpp) turn those into the transfer's identifier and a span, and call the Swift that
// owns the transfer, so no Swift receives a CURL*, a char* or a void*. CurlEasyHandle owns a transfer's easy handle,
// which C++ holds by the transfer's identifier: Swift calls libcurl's variadic option and information functions as
// typed functions given the identifier (curlEasy*). C++ owns the scheduler thread's multi handle, which Swift calls
// the same way (curlMulti*); CurlShareHandle owns the share handle and the locks curl takes through it. The OpenSSL
// macros the importer cannot see are typed functions. Swift imports this header as WebCore_Private.CurlSwiftBoundary, on the
// ports that build curl (WebCore's CMakeLists.txt).

#include <cstdint>
#include <wtf/Platform.h>

#if OS(WINDOWS)
#include <windows.h>
#include <winsock2.h>
#endif

#include "CurlSwiftBoundaryTypes.h"
#include "FormData.h"
#include "HTTPHeaderMap.h"
#include "HTTPParsers.h"
#include "NetworkLoadMetrics.h"
#include "SharedBuffer.h"
#include <curl/curl.h>
#include <libpsl.h>
#include <memory>
#include <openssl/ssl.h>
#include <openssl/x509v3.h>
#include <wtf/FileHandle.h>
#include <wtf/HashMap.h>
#include <wtf/Lock.h>
#include <wtf/Noncopyable.h>
#include <wtf/StdLibExtras.h>
#include <wtf/SwiftBridging.h>
#include <wtf/ThreadSafeRefCounted.h>
#include <wtf/Threading.h>
#include <wtf/URL.h>
#include <wtf/text/CString.h>
#include <wtf/text/MakeString.h>

namespace WebCore {

// size * count, the bytes a callback's buffer holds, or nullopt where the product overflows (the transfer then fails).
WEBCORE_EXPORT std::optional<size_t> curlCallbackByteCount(size_t, size_t count);
// What the read callback answers curl for the count the transfer wrote into a buffer of the given bytes: the count, or
// CURL_READFUNC_ABORT for a negative count or one past the buffer.
WEBCORE_EXPORT size_t curlReadCallbackResult(ptrdiff_t written, size_t bytes);
// The transfers the Swift holds (requests and their handles), for the tests, which end with none.
WEBCORE_EXPORT size_t curlTransferCountForTests();

// A list of strings curl reads while the handle that was given it is in use.
class CurlStringList {
    WTF_MAKE_NONCOPYABLE(CurlStringList);
public:
    CurlStringList() = default;
    ~CurlStringList() { clear(); }

    const curl_slist* head() const { return m_list; }
    bool isEmpty() const { return !m_list; }
    void clear()
    {
        if (m_list) {
            curl_slist_free_all(m_list);
            m_list = nullptr;
        }
    }
    void append(const UTF8CString& string) { m_list = curl_slist_append(m_list, byteCast<char>(string.data())); }

private:
    curl_slist* m_list { nullptr };
};

// A transfer's easy handle, which it owns, and the transfer's identifier, which curl's callbacks are given through
// their user data. Only C++ holds one: the handles below hold it by the identifier (curlEasyCreate), and the multi
// handle holds the ones it was given.
class SWIFT_UNAVAILABLE_IN_SWIFT CurlEasyHandle : public ThreadSafeRefCounted<CurlEasyHandle> {
    WTF_MAKE_NONCOPYABLE(CurlEasyHandle);
public:
    static Ref<CurlEasyHandle> create(CurlTransferIdentifier identifier) { return adoptRef(*new CurlEasyHandle(identifier)); }
    ~CurlEasyHandle();

    CurlTransferIdentifier identifier() const { return *m_identifier; }
    CURL* handle() const { return m_handle.get(); }
    bool isValid() const { return !!m_handle; }

    // The identifier's address, which curl gives the callbacks as their user data (curlEasySetTransferCallbacks).
    void* callbackData() const { return m_identifier.get(); }
    // The header lists, which the handle owns while curl reads them (curlEasyAppendRequestHeader).
    CurlStringList& requestHeaders() const { return *m_requestHeaders; }
    CurlStringList& proxyRequestHeaders() const { return *m_proxyRequestHeaders; }
    CurlStringList& resolveList() const { return *m_resolve; }
    // openSSLConnection (OpenSSLSwiftBoundary.cpp) reads the connection through this.
    CURLcode getTLSSession(curl_tlssessioninfo*& value) const { return curl_easy_getinfo(handle(), CURLINFO_TLS_SSL_PTR, &value); }

private:
    explicit CurlEasyHandle(CurlTransferIdentifier);

    struct Cleanup {
        void operator()(CURL* handle) const { curl_easy_cleanup(handle); }
    };
    // Declared first, so destroyed after the handle that holds their addresses.
    std::unique_ptr<CurlTransferIdentifier> m_identifier;
    std::unique_ptr<std::array<char, CURL_ERROR_SIZE>> m_errorBuffer;
    std::unique_ptr<CurlStringList> m_requestHeaders;
    std::unique_ptr<CurlStringList> m_proxyRequestHeaders;
    std::unique_ptr<CurlStringList> m_resolve;
    std::unique_ptr<CURL, Cleanup> m_handle;
};

// The easy handles, by transfer identifier, on any thread. curlEasyCreate makes a handle and holds it until
// curlEasyDestroy, only where curl made one, and says whether it did. A lookup gives the handle's own reference, so a call holds it however the map changes meanwhile. Making
// and dropping an entry are unsafe in Swift: every by-identifier call below rests on one owner per identifier, on the
// one thread that uses its handle. A transfer's owner is its CurlTransferHandle (its init, its deinit), with the
// transfer's identifier, which is never given twice, on the scheduler's thread. A WebSocket stream's is its
// CurlStreamHandle (CurlContext.swift), with an identifier the transfer table gives, on the stream thread.
SWIFT_UNAVAILABLE_IN_SWIFT RefPtr<CurlEasyHandle> curlEasyHandle(CurlTransferIdentifier);
SWIFT_UNSAFE bool curlEasyCreate(CurlTransferIdentifier);
SWIFT_UNSAFE void curlEasyDestroy(CurlTransferIdentifier);

// libcurl's easy calls, for the transfer's handle; CURLE_FAILED_INIT (or false) where it has none. A curl easy handle
// is not thread-safe, and the map's lock covers only the map: the caller owns the handle the identifier names and calls
// on the thread that uses it, so these are unsafe in Swift, where only the owner's private members call them, with its
// own identifier: CurlTransferHandle's for a transfer, CurlStreamHandle's for a stream's, on the stream thread.

// curl_easy_setopt, by the type of the option's value.
SWIFT_UNSAFE inline CURLcode curlEasySetLong(CurlTransferIdentifier identifier, CURLoption option, long value)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_setopt(easy->handle(), option, value) : CURLE_FAILED_INIT;
}

SWIFT_UNSAFE inline CURLcode curlEasySetOffset(CurlTransferIdentifier identifier, CURLoption option, curl_off_t value)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_setopt(easy->handle(), option, value) : CURLE_FAILED_INIT;
}

// curl copies the string (CURLOPT_* string options since 7.17), so it need not outlive the call.
SWIFT_UNSAFE inline CURLcode curlEasySetString(CurlTransferIdentifier identifier, CURLoption option, const UTF8CString& value)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_setopt(easy->handle(), option, byteCast<char>(value.data())) : CURLE_FAILED_INIT;
}

SWIFT_UNSAFE inline CURLcode curlEasySetString(CurlTransferIdentifier identifier, CURLoption option, const ASCIICString& value)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_setopt(easy->handle(), option, value.data()) : CURLE_FAILED_INIT;
}

SWIFT_UNSAFE inline CURLcode curlEasySetEmptyString(CurlTransferIdentifier identifier, CURLoption option)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_setopt(easy->handle(), option, "") : CURLE_FAILED_INIT;
}

SWIFT_UNSAFE inline CURLcode curlEasySetNullString(CurlTransferIdentifier identifier, CURLoption option)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_setopt(easy->handle(), option, static_cast<char*>(nullptr)) : CURLE_FAILED_INIT;
}

SWIFT_UNSAFE inline CURLcode curlEasySetAllowedProtocols(CurlTransferIdentifier identifier)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_setopt(easy->handle(), CURLOPT_PROTOCOLS_STR, "file,http,https") : CURLE_FAILED_INIT;
}

// The share handle every easy handle uses (curlShareHandle()).
SWIFT_UNSAFE CURLcode curlEasySetShareHandle(CurlTransferIdentifier);

SWIFT_UNSAFE inline CURLcode curlEasySetStandardError(CurlTransferIdentifier identifier, FILE* file)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_setopt(easy->handle(), CURLOPT_STDERR, file) : CURLE_FAILED_INIT;
}

// curl copies the CA bundle before the call returns (CURL_BLOB_COPY), so the bytes need live only for the call.
SWIFT_UNSAFE CURLcode curlEasySetCACertBlob(CurlTransferIdentifier, std::span<const uint8_t>);
// The header lists, which the handle owns while curl reads them.
SWIFT_UNSAFE CURLcode curlEasyAppendRequestHeader(CurlTransferIdentifier, const UTF8CString&);
SWIFT_UNSAFE CURLcode curlEasyAppendProxyRequestHeader(CurlTransferIdentifier, const UTF8CString&);
SWIFT_UNSAFE CURLcode curlEasySetResolve(CurlTransferIdentifier, const UTF8CString&);
// The header, write and read callbacks, which call the transfer's Swift by identifier.
SWIFT_UNSAFE bool curlEasySetTransferCallbacks(CurlTransferIdentifier);
// The read callback alone, for a request with a body.
SWIFT_UNSAFE bool curlEasySetReadCallback(CurlTransferIdentifier);
// The debug callback (CURLOPT_VERBOSE on), which gives the transfer's Swift the request header curl sent.
SWIFT_UNSAFE bool curlEasySetDebugCallback(CurlTransferIdentifier);
// The SSL context callback, which sets the OpenSSL verifier up on the context before the handshake.
SWIFT_UNSAFE bool curlEasySetSSLContextCallback(CurlTransferIdentifier);

SWIFT_UNSAFE inline CURLcode curlEasyPerform(CurlTransferIdentifier identifier)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_perform(easy->handle()) : CURLE_FAILED_INIT;
}

SWIFT_UNSAFE inline CURLcode curlEasyPause(CurlTransferIdentifier identifier, int bitmask)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_pause(easy->handle(), bitmask) : CURLE_FAILED_INIT;
}

// curl_easy_getinfo, by the type of the information.
SWIFT_UNSAFE inline CURLcode curlEasyGetLong(CurlTransferIdentifier identifier, CURLINFO info, long& value)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_getinfo(easy->handle(), info, &value) : CURLE_FAILED_INIT;
}

SWIFT_UNSAFE inline CURLcode curlEasyGetOffset(CurlTransferIdentifier identifier, CURLINFO info, curl_off_t& value)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_getinfo(easy->handle(), info, &value) : CURLE_FAILED_INIT;
}

SWIFT_UNSAFE inline CURLcode curlEasyGetDouble(CurlTransferIdentifier identifier, CURLINFO info, double& value)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_getinfo(easy->handle(), info, &value) : CURLE_FAILED_INIT;
}

// The string copied out, null where curl has none.
SWIFT_UNSAFE inline CURLcode curlEasyGetString(CurlTransferIdentifier identifier, CURLINFO info, String& value)
{
    RefPtr easy = curlEasyHandle(identifier);
    if (!easy)
        return CURLE_FAILED_INIT;
    char* string = nullptr;
    auto result = curl_easy_getinfo(easy->handle(), info, &string);
    value = string ? String::fromLatin1(string) : String();
    return result;
}

// The scheduler thread's multi handle, which C++ owns: the thread makes it when it starts and drops it when it ends.
// Only that thread calls these, but for curlMultiWakeUp, which curl allows from any thread. Each gives CURLM_BAD_HANDLE
// (or false) where there is no multi handle, and adding or removing a transfer with no easy handle gives
// CURLM_BAD_EASY_HANDLE. The multi handle holds each easy handle it was given until it is removed. Called on another
// thread, all but curlMultiWakeUp race with the scheduler's poll, so they are unsafe in Swift, where only the
// scheduler actor's (CurlActor's) members call them.
SWIFT_UNSAFE void curlMultiCreate();
SWIFT_UNSAFE void curlMultiDestroy();
SWIFT_UNSAFE CURLMcode curlMultiSetLong(CURLMoption, long);
SWIFT_UNSAFE CURLMcode curlMultiAddHandle(CurlTransferIdentifier);
SWIFT_UNSAFE CURLMcode curlMultiRemoveHandle(CurlTransferIdentifier);
SWIFT_UNSAFE CURLMcode curlMultiPoll(int timeoutMS);
CURLMcode curlMultiWakeUp();
SWIFT_UNSAFE CURLMcode curlMultiPerform(int& runningHandles);
// The next finished transfer, by its identifier, and its result. False when none is left.
SWIFT_UNSAFE bool curlMultiReadDone(CurlTransferIdentifier&, CURLcode&);


// The share handle every easy handle uses (cookies, DNS and TLS sessions), and the locks curl takes and releases through
// it, on any thread. A lock and its release are two callbacks, so the locks are C++'s (Swift's Mutex has no separate
// lock and unlock).
class CurlShareHandle {
    WTF_MAKE_NONCOPYABLE(CurlShareHandle);
public:
    CurlShareHandle();
    ~CurlShareHandle();

    CURLSH* handle() const { return m_handle; }

private:
    CURLSH* m_handle { nullptr };
};

WEBCORE_EXPORT const CurlShareHandle& curlShareHandle();
// Makes the share handle, which also orders curl's global initialization first; Swift calls this, as it cannot hold
// the noncopyable handle.
WEBCORE_EXPORT void curlInitializeShareHandle();

// libcurl's CURLAUTH_* values, whose macros are casts Swift does not import; as long, as CURLOPT_HTTPAUTH takes them.
inline long curlAuthBasic() { return static_cast<long>(CURLAUTH_BASIC); }
inline long curlAuthDigest() { return static_cast<long>(CURLAUTH_DIGEST); }
inline long curlAuthNTLM() { return static_cast<long>(CURLAUTH_NTLM); }
inline long curlAuthNegotiate() { return static_cast<long>(CURLAUTH_NEGOTIATE); }
inline long curlAuthAny() { return static_cast<long>(CURLAUTH_ANY); }
inline long curlAuthNone() { return static_cast<long>(CURLAUTH_NONE); }

// The proxy URL's default port, which CurlProxySettings.swift reads: defaultPortForProtocol takes the protocol as a
// StringView.
inline std::optional<uint16_t> curlProxyDefaultPort(const URL& url) { return defaultPortForProtocol(url.protocol()); }

// What curl_version_info gives, as the back end reads it.
struct CurlFeatures {
    bool largeFile { false };
    bool altSvc { false };
    bool http2 { false };
    bool http3 { false };
};
CurlFeatures curlFeatures();
String curlErrorDescription(CURLcode);

// The pieces Swift's makeString calls join (Swift has no variadic makeString).
inline String curlConcatenate(const String& first, const String& second) { return makeString(first, second); }
// The URL as curl is given it, in UTF-8: without its fragment, which curl would send, and for a file URL without its
// query.
inline UTF8CString curlRequestURLString(const URL& url)
{
    auto curlURL = url;
    curlURL.removeFragmentIdentifier();
    if (curlURL.protocolIsFile() && !curlURL.query().isEmpty())
        curlURL.setQuery({ });
    return makeUTF8CString(curlURL.string());
}
// CURLOPT_RESOLVE's "host:port:127.0.0.1"; null where the URL has no port and its protocol no default one.
inline UTF8CString curlLocalhostAlias(const URL& url)
{
    auto port = url.port();
    if (!port)
        port = defaultPortForProtocol(url.protocol());
    if (!port)
        return { };
    return makeUTF8CString(makeString(url.host(), ':', static_cast<unsigned>(*port), ":127.0.0.1"_s));
}
// The inspector's metrics of a transfer, which Swift cannot reach through the RefPtr.
inline void curlSetAdditionalNetworkLoadMetrics(NetworkLoadMetrics& metrics, uint64_t requestBodyBytesSent, uint64_t responseHeaderBytesReceived, const String& ip, long port, const String& tlsProtocol, const String& tlsCipher)
{
    auto additionalMetrics = AdditionalNetworkLoadMetricsForWebInspector::create();
    additionalMetrics->requestBodyBytesSent = requestBodyBytesSent;
    additionalMetrics->responseHeaderBytesReceived = responseHeaderBytesReceived;
    if (!ip.isNull())
        additionalMetrics->remoteAddress = port ? makeString(ip, ':', port) : ip;
    additionalMetrics->tlsProtocol = tlsProtocol;
    additionalMetrics->tlsCipher = tlsCipher;
    metrics.additionalNetworkLoadMetricsForWebInspector = WTF::move(additionalMetrics);
}
inline void curlSetRequestHeaderMetrics(NetworkLoadMetrics& metrics, uint64_t requestHeaderBytesSent, const HTTPHeaderMap& requestHeaders)
{
    if (RefPtr additionalMetrics = metrics.additionalNetworkLoadMetricsForWebInspector) {
        additionalMetrics->requestHeaderBytesSent = requestHeaderBytesSent;
        additionalMetrics->requestHeaders = requestHeaders;
    }
}
// A "Content-Length:" response header's length (CurlRequest::getContentLength's, per header), set in length; false for
// another header or a value that does not parse. An out argument, since on Windows Swift must not use
// std::optional<uint64_t> through CxxOptional.
inline bool curlContentLengthOfHeader(const String& header, uint64_t& length)
{
    if (!header.startsWithIgnoringASCIICase("content-length:"_s))
        return false;
    auto splitPosition = header.find(':');
    if (splitPosition == notFound)
        return false;
    auto parsedLength = parseContentLength(header.substring(splitPosition + 1).trim(deprecatedIsSpaceOrNewline));
    if (!parsedLength)
        return false;
    length = *parsedLength;
    return true;
}
// The scheduler's thread, which Swift holds by this reference: WTF::Thread is not a Swift shared reference. Swift keeps it
// behind a lock and never hands it across threads, and compares threads by their identifiers.
struct CurlSchedulerThread {
    Ref<Thread> thread;
};
// The scheduler's thread, which runs the scheduler's Swift (curlSchedulerThreadMain). Unsafe in Swift: a second thread
// would run a second loop on the same multi handle; only the scheduler starts it, after the last one has ended.
SWIFT_UNSAFE CurlSchedulerThread curlCreateSchedulerThread();
// Hops to the main thread with a hop's identifier only, where curlRunMainThreadHop runs the Swift task queued for it.
void curlCallOnMainThread(uint64_t hop);
inline uint32_t curlCurrentThreadIdentifier() { return Thread::currentSingleton().uid(); }
inline void curlWaitForCompletion(const CurlSchedulerThread& thread) { thread.thread->waitForCompletion(); }

// The header fields of the request header curl sent (CURLINFO_HEADER_OUT), its request line dropped, added to the map.
inline void curlAddSentRequestHeaders(const String& requestHeader, HTTPHeaderMap& headers)
{
    auto headerFields = requestHeader.split("\r\n"_s);
    if (headerFields.size())
        headerFields.removeAt(0);
    for (auto& header : headerFields) {
        auto position = header.find(':');
        if (position != notFound)
            headers.add(header.left(position).trim(deprecatedIsSpaceOrNewline), header.substring(position + 1).trim(deprecatedIsSpaceOrNewline));
    }
}

// CStringBase::isNull, which Swift does not find through the per-encoding CString template.
inline bool curlIsNull(const UTF8CString& string) { return string.isNull(); }
inline bool curlIsNull(const ASCIICString& string) { return string.isNull(); }

// The return types of the functions below, named: Swift makes no Span overload for a NOESCAPE span parameter of a function
// whose return type is a class template spelled out (as NetworkStorageSwiftTypes.h's OptionalUInt64 in WebKit).
using CurlSharedBufferRef = Ref<SharedBuffer>;

// A copy of bytes Swift holds, as a SharedBuffer. With NOESCAPE, Swift gets an overload that takes a Span.
inline CurlSharedBufferRef curlMakeSharedBuffer(std::span<const uint8_t> bytes NOESCAPE)
{
    return SharedBuffer::create(bytes);
}

// FileHandle::read into bytes Swift holds, its count set in bytesRead; false when the read fails. With NOESCAPE, Swift
// gets an overload that takes a MutableSpan. An out argument, since on Windows Swift must not use std::optional<uint64_t>
// through CxxOptional.
inline bool curlReadFile(FileSystem::FileHandle& handle, std::span<uint8_t> buffer NOESCAPE, uint64_t& bytesRead)
{
    auto result = handle.read(buffer);
    if (!result)
        return false;
    bytesRead = *result;
    return true;
}

// A request body's elements, which Swift cannot read from FormDataElement's variant: what kind each is, its bytes or its
// file's name. The form data is resolved (blob references replaced by their data and files) and isolated, on the main
// thread; it is read on the scheduler's thread.
enum class CurlFormDataElementKind : uint8_t {
    Data,
    File,
    Other,
};
RefPtr<FormData> curlResolvedFormData(FormData*);
size_t curlFormDataElementCount(const FormData&);
CurlFormDataElementKind curlFormDataElementKind(const FormData&, size_t index);
// The element's bytes from `offset`, as many as `buffer` holds, copied into it: the count copied, 0 past the end or for an
// element that is not bytes. With NOESCAPE, Swift gets an overload that takes a MutableSpan.
size_t curlFormDataElementCopyBytes(const FormData&, size_t index, size_t offset, std::span<uint8_t> buffer NOESCAPE);
String curlFormDataElementFileName(const FormData&, size_t index);
uint64_t curlFormDataElementLength(const FormData&, size_t index);

// libpsl's registrable domain of a domain's UTF-8 ending in its NUL, which libpsl answers with a pointer into the domain:
// where it starts in `domain`, set in `offset`. False where libpsl finds none, or `domain` does not end in a NUL. With
// NOESCAPE, Swift gets an overload that takes a Span.
bool curlPublicSuffixRegistrableDomainOffset(std::span<const uint8_t> domain NOESCAPE, size_t& offset);

} // namespace WebCore
