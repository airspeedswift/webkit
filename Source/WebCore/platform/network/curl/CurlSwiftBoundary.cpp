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

#include "config.h"
#include "CurlSwiftBoundary.h"

#include "BlobRegistry.h"
#include "BlobRegistryImpl.h"
#include "CurlContext.h"
#include "CurlStreamSwiftBoundary.h"
#include "OpenSSLSwiftBoundary.h"
#include "WebCore-Swift.h"
#include <wtf/CheckedArithmetic.h>
#include <wtf/CheckedPtr.h>
#include <wtf/MainThread.h>
#include <wtf/NeverDestroyed.h>
#include <wtf/StdLibExtras.h>
#include <wtf/TZoneMallocInlines.h>

namespace WebCore {

// The trampolines convert and validate: curl's (buffer, item size, item count, user data) become the transfer's
// identifier and a span of size * count bytes, the Swift's answer becomes curl's, and an answer outside what curl
// allows fails the transfer. The user data is the identifier's address that CurlEasyHandle gave curl, which the handle
// keeps until curl_easy_cleanup. curl's buffers are at most CURL_MAX_WRITE_SIZE or CURLOPT_UPLOAD_BUFFERSIZE, so the product
// does not overflow; one that does fails the transfer.

std::optional<size_t> curlCallbackByteCount(size_t size, size_t count)
{
    CheckedSize bytes = size;
    bytes *= count;
    if (bytes.hasOverflowed())
        return std::nullopt;
    return bytes.value();
}

// What Swift's header and write entries answer becomes curl's: the bytes taken, a pause, or a failure, which is
// CURL_WRITEFUNC_ERROR where curl has it.
static size_t curlWriteResult(CurlWriteAnswer answer, size_t bytes)
{
    switch (answer) {
    case CurlWriteAnswer::Taken:
        return bytes;
    case CurlWriteAnswer::Pause:
        return CURL_WRITEFUNC_PAUSE;
    case CurlWriteAnswer::FailedWithZero:
        return 0;
    case CurlWriteAnswer::Failed:
        break;
    }
#if LIBCURL_VERSION_NUM >= 0x075700
    return CURL_WRITEFUNC_ERROR;
#else
    return 0;
#endif
}

// CURLOPT_HEADERFUNCTION, CURLOPT_WRITEFUNCTION and CURLOPT_READFUNCTION: Swift's entry `receive` gets the buffer,
// and `answer` turns what it gives into curl's answer. A read entry gives the count it wrote, or a negative count to
// fail the transfer.
template<auto receive, auto answer, size_t overflowAnswer>
static size_t curlDataTrampoline(char* buffer, size_t size, size_t count, void* userData)
{
    auto bytes = curlCallbackByteCount(size, count);
    if (!bytes)
        return overflowAnswer;
    return answer(receive(*static_cast<CurlTransferIdentifier*>(userData), byteCast<uint8_t>(unsafeMakeSpan(buffer, *bytes))), *bytes);
}

size_t curlReadCallbackResult(ptrdiff_t written, size_t bytes)
{
    if (written < 0 || static_cast<size_t>(written) > bytes)
        return CURL_READFUNC_ABORT;
    return written;
}

size_t curlTransferCountForTests()
{
    return static_cast<size_t>(curlTransferCountForTesting());
}

// CURLOPT_DEBUGFUNCTION. Only the request header curl sent is read; the callback's answer is always 0.
static int curlDebugTrampoline(CURL*, curl_infotype type, char* data, size_t size, void* userData)
{
    if (!data)
        return 0;
    auto kind = type == CURLINFO_HEADER_OUT ? CurlDebugInfoKind::HeaderOut : CurlDebugInfoKind::Other;
    curlTransferDidReceiveDebugInfo(*static_cast<CurlTransferIdentifier*>(userData), kind, byteCast<uint8_t>(unsafeMakeSpan(data, size)));
    return 0;
}

// CURLOPT_SSL_CTX_FUNCTION: the OpenSSL verifier setup (OpenSSLSwiftBoundary.cpp).
static CURLcode curlSSLContextTrampoline(CURL*, void* sslContext, void* userData)
{
    return openSSLSetUpContext(sslContext, *static_cast<CurlTransferIdentifier*>(userData));
}

CurlEasyHandle::CurlEasyHandle(CurlTransferIdentifier identifier)
    : m_identifier(makeUniqueWithoutFastMallocCheck<CurlTransferIdentifier>(identifier))
    , m_errorBuffer(makeUniqueWithoutFastMallocCheck<std::array<char, CURL_ERROR_SIZE>>())
    , m_requestHeaders(makeUniqueWithoutFastMallocCheck<CurlStringList>())
    , m_proxyRequestHeaders(makeUniqueWithoutFastMallocCheck<CurlStringList>())
    , m_resolve(makeUniqueWithoutFastMallocCheck<CurlStringList>())
    , m_handle(curl_easy_init())
{
    m_errorBuffer->fill(0);
    if (!m_handle)
        return;
    curl_easy_setopt(handle(), CURLOPT_ERRORBUFFER, m_errorBuffer->data());
}

CurlEasyHandle::~CurlEasyHandle() = default;

CURLcode curlEasySet(CurlTransferIdentifier identifier, CURLoption option, int64_t number)
{
    RefPtr easy = curlEasyHandle(identifier);
    if (!easy)
        return CURLE_FAILED_INIT;
    // Each call is made only where the ones before it succeeded.
    CURLcode result = CURLE_OK;
    auto set = [&](CURLoption name, auto value) {
        if (result == CURLE_OK)
            result = curl_easy_setopt(easy->handle(), name, value);
    };
    void* userData = easy->callbackData();
    switch (option) {
    case CURLOPT_PROTOCOLS_STR:
        set(option, "file,http,https");
        break;
    case CURLOPT_SHARE:
        set(option, curlShareHandle().handle());
        break;
    case CURLOPT_STDERR:
#ifndef NDEBUG
        if (auto* file = curlContextLogFile())
            set(option, file);
#endif
        break;
    case CURLOPT_HEADERFUNCTION:
        set(option, curlDataTrampoline<curlTransferDidReceiveHeaderLine, curlWriteResult, 0>);
        set(CURLOPT_HEADERDATA, userData);
        set(CURLOPT_WRITEFUNCTION, curlDataTrampoline<curlTransferDidReceiveData, curlWriteResult, 0>);
        set(CURLOPT_WRITEDATA, userData);
        break;
    case CURLOPT_READFUNCTION:
        set(option, curlDataTrampoline<curlTransferWillSendData, curlReadCallbackResult, CURL_READFUNC_ABORT>);
        set(CURLOPT_READDATA, userData);
        break;
    case CURLOPT_DEBUGFUNCTION:
        set(option, curlDebugTrampoline);
        set(CURLOPT_DEBUGDATA, userData);
        set(CURLOPT_VERBOSE, 1L);
        break;
    case CURLOPT_SSL_CTX_FUNCTION:
        set(CURLOPT_SSL_CTX_DATA, userData);
        set(option, curlSSLContextTrampoline);
        break;
    default:
        if (option >= CURLOPTTYPE_OFF_T)
            set(option, static_cast<curl_off_t>(number));
        else if (option >= CURLOPTTYPE_OBJECTPOINT)
            set(option, number ? "" : static_cast<const char*>(nullptr));
        else
            set(option, static_cast<long>(number));
    }
    return result;
}

CURLcode curlEasySet(CurlTransferIdentifier identifier, CURLoption option, const ASCIICString& value)
{
    RefPtr easy = curlEasyHandle(identifier);
    return easy ? curl_easy_setopt(easy->handle(), option, value.data()) : CURLE_FAILED_INIT;
}

CURLcode curlEasySetCACertBlob(CurlTransferIdentifier identifier, std::span<const uint8_t> bytes)
{
    RefPtr easy = curlEasyHandle(identifier);
    if (!easy)
        return CURLE_FAILED_INIT;
    if (bytes.empty())
        return CURLE_OK;
    // curl_blob takes a mutable pointer, so give it a copy this call owns. CURL_BLOB_COPY has curl copy it in turn
    // before returning: the caller's bytes need not outlive the handle.
    Vector<uint8_t> copy(bytes);
    curl_blob blob;
    blob.data = copy.mutableSpan().data();
    blob.len = copy.size();
    blob.flags = CURL_BLOB_COPY;
    return curl_easy_setopt(easy->handle(), CURLOPT_CAINFO_BLOB, &blob);
}

// curl_slist_append copies the string; a list is given to curl again only when it was empty, as curl keeps its head.
static CURLcode curlAppendToList(const CurlEasyHandle& easy, CurlStringList& list, CURLoption option, const UTF8CString& string)
{
    bool needToEnable = list.isEmpty();
    list.append(string);
    if (!needToEnable || list.isEmpty())
        return CURLE_OK;
    return curl_easy_setopt(easy.handle(), option, list.head());
}

CURLcode curlEasySet(CurlTransferIdentifier identifier, CURLoption option, const UTF8CString& value)
{
    RefPtr easy = curlEasyHandle(identifier);
    if (!easy)
        return CURLE_FAILED_INIT;
    switch (option) {
    case CURLOPT_HTTPHEADER:
        return curlAppendToList(*easy, easy->requestHeaders(), option, value);
    case CURLOPT_PROXYHEADER:
        return curlAppendToList(*easy, easy->proxyRequestHeaders(), option, value);
    case CURLOPT_RESOLVE:
        easy->resolveList().clear();
        easy->resolveList().append(value);
        return curl_easy_setopt(easy->handle(), option, easy->resolveList().head());
    default:
        return curl_easy_setopt(easy->handle(), option, byteCast<char>(value.data()));
    }
}

// The one maker of the key the three Swift entries take (CurlSwiftBoundaryTypes.h): only the three functions below use
// it.
struct CurlSwiftEntryKeyMaker {
    static CurlSwiftEntryKey make() { return { }; }
};

CurlSchedulerThread curlCreateSchedulerThread()
{
    return { Thread::create("curlThread"_s, [key = CurlSwiftEntryKeyMaker::make()] {
        curlSchedulerThreadMain(key);
    }, ThreadType::Network) };
}

CurlSchedulerThread curlCreateStreamThread()
{
    return { Thread::create("curlStreamThread"_s, [key = CurlSwiftEntryKeyMaker::make()] {
        curlStreamThreadMain(key);
    }, ThreadType::Network) };
}

void curlCallOnMainThread(uint64_t hop)
{
    callOnMainThread([hop, key = CurlSwiftEntryKeyMaker::make()] {
        curlRunMainThreadHop(hop, key);
    });
}

static Lock easyHandlesLock;

static HashMap<CurlTransferIdentifier, Ref<CurlEasyHandle>>& easyHandles() WTF_REQUIRES_LOCK(easyHandlesLock)
{
    static NeverDestroyed<HashMap<CurlTransferIdentifier, Ref<CurlEasyHandle>>> handles;
    return handles;
}

RefPtr<CurlEasyHandle> curlEasyHandle(CurlTransferIdentifier identifier)
{
    Locker locker { easyHandlesLock };
    return easyHandles().get(identifier);
}

bool curlEasyCreate(CurlTransferIdentifier identifier)
{
    Ref easy = CurlEasyHandle::create(identifier);
    if (!easy->isValid())
        return false;
    Locker locker { easyHandlesLock };
    return easyHandles().add(identifier, WTF::move(easy)).isNewEntry;
}

// The handle is let go outside the lock: its last reference may be this one, and its cleanup is curl's.
void curlEasyDestroy(CurlTransferIdentifier identifier)
{
    RefPtr<CurlEasyHandle> easy;
    {
        Locker locker { easyHandlesLock };
        easy = easyHandles().take(identifier);
    }
}

// The scheduler thread's multi handle, which only multiHandle() owns. Only that thread makes it, drops it and uses it,
// with no lock held, as curl_multi_poll waits until curlMultiWakeUp; the lock orders its making and dropping with the
// wake-ups from other threads, which are made under it.
class CurlMultiHandle final : public CanMakeCheckedPtr<CurlMultiHandle> {
    WTF_MAKE_NONCOPYABLE(CurlMultiHandle);
    WTF_MAKE_TZONE_ALLOCATED_INLINE(CurlMultiHandle);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(CurlMultiHandle);
public:
    CurlMultiHandle()
        : m_handle(curl_multi_init())
    {
    }
    ~CurlMultiHandle()
    {
        if (m_handle)
            curl_multi_cleanup(m_handle);
    }

    CURLM* handle() const { return m_handle; }
    // The easy handles added, by transfer identifier, held until they are removed: curl uses them meanwhile.
    HashMap<CurlTransferIdentifier, Ref<CurlEasyHandle>>& transfers() { return m_transfers; }
    // The same transfers by their easy handle, which is how curl names a finished one.
    HashMap<CURL*, CurlTransferIdentifier>& identifiers() { return m_identifiers; }

private:
    CURLM* m_handle { nullptr };
    HashMap<CurlTransferIdentifier, Ref<CurlEasyHandle>> m_transfers;
    HashMap<CURL*, CurlTransferIdentifier> m_identifiers;
};

static Lock multiHandleLock;

static std::unique_ptr<CurlMultiHandle>& multiHandle() WTF_REQUIRES_LOCK(multiHandleLock)
{
    static NeverDestroyed<std::unique_ptr<CurlMultiHandle>> handle;
    return handle;
}

// The scheduler thread's own: no other thread drops it.
static CheckedPtr<CurlMultiHandle> currentMultiHandle()
{
    Locker locker { multiHandleLock };
    return multiHandle().get();
}

void curlMultiCreate()
{
    auto multi = makeUnique<CurlMultiHandle>();
    Locker locker { multiHandleLock };
    multiHandle() = WTF::move(multi);
}

// Dropped outside the lock, as its cleanup is curl's.
void curlMultiDestroy()
{
    std::unique_ptr<CurlMultiHandle> multi;
    {
        Locker locker { multiHandleLock };
        multi = std::exchange(multiHandle(), nullptr);
    }
}

CURLMcode curlMultiSetLong(CURLMoption option, long value)
{
    CheckedPtr multi = currentMultiHandle();
    return multi ? curl_multi_setopt(multi->handle(), option, value) : CURLM_BAD_HANDLE;
}

CURLMcode curlMultiAddHandle(CurlTransferIdentifier identifier)
{
    CheckedPtr multi = currentMultiHandle();
    if (!multi)
        return CURLM_BAD_HANDLE;
    // One add per identifier, so each of identifiers()' keys is the handle of the Ref transfers() holds for it.
    if (multi->transfers().contains(identifier))
        return CURLM_ADDED_ALREADY;
    RefPtr easy = curlEasyHandle(identifier);
    if (!easy)
        return CURLM_BAD_EASY_HANDLE;
    auto* handle = easy->handle();
    multi->identifiers().set(handle, identifier);
    multi->transfers().set(identifier, easy.releaseNonNull());
    return curl_multi_add_handle(multi->handle(), handle);
}

// The entries go only once curl has let the handle go: where it refuses (from inside one of its callbacks), the handle
// stays held, a leak rather than a handle freed while curl still uses it.
CURLMcode curlMultiRemoveHandle(CurlTransferIdentifier identifier)
{
    CheckedPtr multi = currentMultiHandle();
    if (!multi)
        return CURLM_BAD_HANDLE;
    RefPtr easy = multi->transfers().get(identifier);
    if (!easy)
        return CURLM_BAD_EASY_HANDLE;
    auto result = curl_multi_remove_handle(multi->handle(), easy->handle());
    if (result != CURLM_OK)
        return result;
    multi->identifiers().remove(easy->handle());
    multi->transfers().remove(identifier);
    return CURLM_OK;
}

CURLMcode curlMultiPoll(int timeoutMS)
{
    CheckedPtr multi = currentMultiHandle();
    if (!multi)
        return CURLM_BAD_HANDLE;
    int numFds = 0;
    return curl_multi_poll(multi->handle(), nullptr, 0, timeoutMS, &numFds);
}

// Under the lock, as it comes from other threads than the one that drops the handle.
CURLMcode curlMultiWakeUp()
{
    Locker locker { multiHandleLock };
    auto& multi = multiHandle();
    return multi ? curl_multi_wakeup(multi->handle()) : CURLM_BAD_HANDLE;
}

CURLMcode curlMultiPerform(int& runningHandles)
{
    CheckedPtr multi = currentMultiHandle();
    return multi ? curl_multi_perform(multi->handle(), &runningHandles) : CURLM_BAD_HANDLE;
}

// A finished handle is mapped back to its transfer by the handle the multi handle recorded when it was added, if the
// multi handle still holds it.
bool curlMultiReadDone(CurlTransferIdentifier& identifier, CURLcode& result)
{
    CheckedPtr multi = currentMultiHandle();
    if (!multi)
        return false;
    while (true) {
        int messagesInQueue = 0;
        CURLMsg* message = curl_multi_info_read(multi->handle(), &messagesInQueue);
        if (!message)
            return false;
        ASSERT(message->msg == CURLMSG_DONE);
        auto finished = multi->identifiers().find(message->easy_handle);
        if (finished == multi->identifiers().end() || !multi->transfers().contains(finished->value))
            continue;
        identifier = finished->value;
        result = message->data.result;
        return true;
    }
}

// The four locks curl takes through the share handle, one per kind of shared data.
static Lock* curlShareLock(curl_lock_data data)
{
    static Lock cookieLock;
    static Lock dnsLock;
    static Lock shareLock;
    static Lock sslSessionLock;
    switch (data) {
    case CURL_LOCK_DATA_COOKIE:
        return &cookieLock;
    case CURL_LOCK_DATA_DNS:
        return &dnsLock;
    case CURL_LOCK_DATA_SHARE:
        return &shareLock;
    case CURL_LOCK_DATA_SSL_SESSION:
        return &sslSessionLock;
    default:
        ASSERT_NOT_REACHED();
        return nullptr;
    }
}

static void curlShareLockTrampoline(CURL*, curl_lock_data data, curl_lock_access, void*) WTF_IGNORES_THREAD_SAFETY_ANALYSIS
{
    if (auto* lock = curlShareLock(data))
        lock->lock();
}

static void curlShareUnlockTrampoline(CURL*, curl_lock_data data, void*) WTF_IGNORES_THREAD_SAFETY_ANALYSIS
{
    if (auto* lock = curlShareLock(data))
        lock->unlock();
}

CurlShareHandle::CurlShareHandle()
    : m_handle(curl_share_init())
{
    curl_share_setopt(m_handle, CURLSHOPT_SHARE, CURL_LOCK_DATA_COOKIE);
    curl_share_setopt(m_handle, CURLSHOPT_SHARE, CURL_LOCK_DATA_DNS);
    curl_share_setopt(m_handle, CURLSHOPT_SHARE, CURL_LOCK_DATA_SSL_SESSION);
    curl_share_setopt(m_handle, CURLSHOPT_LOCKFUNC, curlShareLockTrampoline);
    curl_share_setopt(m_handle, CURLSHOPT_UNLOCKFUNC, curlShareUnlockTrampoline);
}

CurlShareHandle::~CurlShareHandle()
{
    if (m_handle)
        curl_share_cleanup(m_handle);
}

const CurlShareHandle& curlShareHandle()
{
    static NeverDestroyed<CurlShareHandle> shareHandle;
    return shareHandle;
}

void curlInitializeShareHandle()
{
    curlShareHandle();
}

CurlFeatures curlFeatures()
{
    auto* info = curl_version_info(CURLVERSION_NOW);
    CurlFeatures features;
    features.largeFile = info->features & CURL_VERSION_LARGEFILE;
    features.altSvc = info->features & CURL_VERSION_ALTSVC;
    features.http2 = info->features & CURL_VERSION_HTTP2;
#if LIBCURL_VERSION_NUM >= 0x080500
    features.http3 = info->features & CURL_VERSION_HTTP3;
#endif
    return features;
}

RefPtr<FormData> curlResolvedFormData(FormData* formData)
{
    ASSERT(isMainThread());
    if (!formData || formData->isEmpty())
        return nullptr;
    // Resolve the blob elements so the formData can correctly report it's size.
    return formData->isolatedCopy()->resolveBlobReferences(blobRegistry()->blobRegistryImpl());
}

size_t curlFormDataElementCount(const FormData& formData)
{
    return formData.elements().size();
}

CurlFormDataElementKind curlFormDataElementKind(const FormData& formData, size_t index)
{
    return switchOn(formData.elements()[index].data,
        [](const Vector<uint8_t>&) { return CurlFormDataElementKind::Data; },
        [](const FormDataElement::EncodedFileData&) { return CurlFormDataElementKind::File; },
        [](const auto&) { return CurlFormDataElementKind::Other; });
}

size_t curlFormDataElementCopyBytes(const FormData& formData, size_t index, size_t offset, std::span<uint8_t> buffer)
{
    auto* bytes = std::get_if<Vector<uint8_t>>(&formData.elements()[index].data);
    if (!bytes || offset >= bytes->size())
        return 0;
    auto source = bytes->span().subspan(offset);
    auto count = std::min(source.size(), buffer.size());
    memcpySpan(buffer, source.first(count));
    return count;
}

String curlFormDataElementFileName(const FormData& formData, size_t index)
{
    if (auto* file = std::get_if<FormDataElement::EncodedFileData>(&formData.elements()[index].data))
        return file->filename;
    return { };
}

uint64_t curlFormDataElementLength(const FormData& formData, size_t index)
{
    return formData.elements()[index].lengthInBytes();
}

bool curlPublicSuffixRegistrableDomainOffset(std::span<const uint8_t> domain, size_t& offset)
{
    if (domain.empty() || domain.back())
        return false;

    auto* characters = byteCast<char>(domain.data());
    auto* registrableDomain = psl_registrable_domain(psl_builtin(), characters);
    if (!registrableDomain)
        return false;
    offset = registrableDomain - characters;
    return true;
}

String curlErrorDescription(CURLcode code)
{
    return String::fromLatin1(curl_easy_strerror(code));
}

} // namespace WebCore
