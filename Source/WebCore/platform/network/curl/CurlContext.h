/*
 * Copyright (C) 2013 Apple Inc. All rights reserved.
 * Copyright (C) 2018 Sony Interactive Entertainment Inc.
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
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. ``AS IS'' AND ANY
 * EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE INC. OR
 * CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
 * EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
 * PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
 * PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
 * OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE. 
 */

#pragma once

#include "CertificateInfo.h"
#include "CurlProxySettings.h"
#include "CurlSSLHandle.h"
#include "CurlSwiftBoundary.h"
#include <wtf/CheckedPtr.h>

#include <wtf/Lock.h>
#include <wtf/MonotonicTime.h>
#include <wtf/NeverDestroyed.h>
#include <wtf/Noncopyable.h>
#include <wtf/Seconds.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/URL.h>
#include <wtf/text/UTF8CStringView.h>

#if OS(WINDOWS)
#include <windows.h>
#include <winsock2.h>
#endif

#include <curl/curl.h>

namespace WebCore {

// CurlGlobal --------------------------------------------
// to make the initialization of libcurl happen before other initialization of CurlContext

class CurlGlobal {
protected:
    CurlGlobal()
    {
        curl_global_init(CURL_GLOBAL_ALL);
    }
    
    virtual ~CurlGlobal()
    {
        curl_global_cleanup();
    }
};

// CurlContext --------------------------------------------

class CurlStreamScheduler;

class SWIFT_PRIVATE_FILEID("WebCore/CurlContext.swift") CurlContext : public CurlGlobal {
    WTF_MAKE_NONCOPYABLE(CurlContext);
    WTF_MAKE_TZONE_ALLOCATED(CurlContext);
    friend NeverDestroyed<CurlContext>;
public:
    WEBCORE_EXPORT static CurlContext& singleton();

    virtual ~CurlContext();

    WEBCORE_EXPORT CurlStreamScheduler& streamScheduler();

    // Alt-Svc
    String alternativeServicesStorageFile() const { return m_alternativeServicesStorageFile; }
    void setAlternativeServicesStorageFile(const String& cacheFile) { m_alternativeServicesStorageFile = cacheFile; }

    // Proxy
    CurlProxySettings proxySettings() const { return m_proxySettings; }
    void setProxySettings(const CurlProxySettings& settings) { m_proxySettings = settings; }
    void setProxyUserPass(const String& user, const String& password) { m_proxySettings.setUserPass(user, password); }
    void setDefaultProxyAuthMethod() { m_proxySettings.setDefaultAuthMethod(); }
    void setProxyAuthMethod(long authMethod) { m_proxySettings.setAuthMethod(authMethod); }

    // SSL
    CurlSSLHandle& sslHandle() LIFETIME_BOUND { return m_sslHandle; }

#ifndef NDEBUG
    FILE* getLogFile() const { return m_logFile; }
#endif

private:
    CurlContext();

    CurlProxySettings m_proxySettings;
    CurlSSLHandle m_sslHandle;

    String m_alternativeServicesStorageFile;

#ifndef NDEBUG
    FILE* m_logFile { nullptr };
#endif
};

// What the Swift transfer reads of the context. Swift does not hold the context.
inline String curlContextAlternativeServicesStorageFile() { return CurlContext::singleton().alternativeServicesStorageFile(); }
inline CurlProxySettings curlContextProxySettings() { return CurlContext::singleton().proxySettings(); }
inline void curlContextSetProxyAuthMethod(long authMethod) { CurlContext::singleton().setProxyAuthMethod(authMethod); }
#ifndef NDEBUG
inline FILE* curlContextLogFile() { return CurlContext::singleton().getLogFile(); }
#endif

// The TLS settings a transfer is set up with, copied out of the context's SSL handle when the transfer reads them.
struct CurlSSLSettings {
    bool ignoreSSLErrors { false };
    ASCIICString cipherList;
    ASCIICString ecCurves;
    String caCertPath;
    std::optional<CertificateInfo::Certificate> caCertData;
};
CurlSSLSettings curlContextSSLSettings();

} // namespace WebCore
