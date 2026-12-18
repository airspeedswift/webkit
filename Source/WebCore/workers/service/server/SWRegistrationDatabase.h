/*
 * Copyright (C) 2023 Apple Inc. All rights reserved.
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

#include <WebCore/ClientOrigin.h>
#include <WebCore/SecurityOriginData.h>
#include <WebCore/ServiceWorkerContextData.h>
#include <WebCore/ServiceWorkerRegistrationKey.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <WebCore/ServiceWorkerUpdateViaCache.h>
#include <WebCore/WebCorePersistentCoders.h>
#include <wtf/Forward.h>
#include <wtf/HashSet.h>
#include <wtf/RefCountable.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMallocInlines.h> // NOLINT
#include <wtf/persistence/PersistentCoders.h>
#include <wtf/persistence/PersistentDecoder.h>
#include <wtf/persistence/PersistentEncoder.h>

namespace WebCore {

struct ImportedScriptAttributes {
    URL responseURL;
    String mimeType;
};

class SWIFT_PRIVATE_FILEID("WebCore/SWRegistrationDatabase.swift") SWRegistrationDatabase {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(SWRegistrationDatabase);
public:
    static constexpr uint64_t schemaVersion = 8;

    SWRegistrationDatabase(const String& path)
        : m_swiftKey(createState(path))
    {
    }
    ~SWRegistrationDatabase() { destroyState(m_swiftKey); }

    WEBCORE_EXPORT static String databaseFilePath(String directory);

    std::optional<Vector<ServiceWorkerContextData>> importRegistrations() { return importRegistrations(m_swiftKey, String()); }
    std::optional<Vector<ServiceWorkerContextData>> importRegistrations(const SecurityOriginData& topOrigin) { return importRegistrations(m_swiftKey, topOrigin.databaseIdentifier()); }
    std::optional<HashSet<ClientOrigin>> importOrigins() { return importOrigins(m_swiftKey); }
    std::optional<Vector<ServiceWorkerScripts>> updateRegistrations(const Vector<ServiceWorkerContextData>& toUpdate, const Vector<ServiceWorkerRegistrationKey>& toDelete)
    {
        RegistrationsVector copied;
        copied.reserveInitialCapacity(toUpdate.size());
        for (auto& item : toUpdate)
            copied.append(item.isolatedCopy());
        return updateRegistrations(m_swiftKey, WTF::move(copied), toDelete);
    }
    std::optional<ServiceWorkerScripts> retrieveWorkerScripts(ServiceWorkerIdentifier identifier, const ServiceWorkerRegistrationKey& key, const URL& mainScriptURL, const Vector<URL>& importedScriptURLs) { return retrieveWorkerScripts(m_swiftKey, identifier, key, mainScriptURL, importedScriptURLs); }
    void deleteAllFiles() { deleteAllFiles(m_swiftKey); }

    // FIXME: (rdar://170854276) Remove these aliases when Swift can spell C++ class template specializations.
    using OptionalRegistrations = std::optional<Vector<ServiceWorkerContextData>>;
    using OptionalOrigins = std::optional<HashSet<ClientOrigin>>;
    using OptionalScriptsList = std::optional<Vector<ServiceWorkerScripts>>;
    using OptionalScripts = std::optional<ServiceWorkerScripts>;
    using RegistrationsVector = Vector<ServiceWorkerContextData>;
    using RegistrationsVectorArgument = WTF::MoveOnlyArgument<RegistrationsVector>;
    using RegistrationKeysVector = Vector<ServiceWorkerRegistrationKey>;
    using RouteVector = Vector<ServiceWorkerRoute>;
    using ScriptsVector = Vector<ServiceWorkerScripts>;
    using COEPCoder = WTF::Persistence::Coder<CrossOriginEmbedderPolicy>;
    using CertificateInfoCoder = WTF::Persistence::Coder<CertificateInfo>;
    using NavigationPreloadStateCoder = WTF::Persistence::Coder<NavigationPreloadState>;
    using ImportedScriptAttributesCoder = WTF::Persistence::Coder<ImportedScriptAttributes>;
    using ServiceWorkerRouteCoder = WTF::Persistence::Coder<ServiceWorkerRoute>;

    struct ScriptEntry {
        URL url;
        ServiceWorkerImportedScript script;
    };

    // FIXME: Move RobinHoodHashMap iteration and insertion to Swift when WTF::HashMap imports safely.
    static Vector<ScriptEntry> scriptResourceEntries(const ServiceWorkerContextData& data)
    {
        Vector<ScriptEntry> entries;
        for (auto& [url, script] : data.scriptResourceMap)
            entries.append({ url, script });
        return entries;
    }
    static void addImportedScript(ServiceWorkerContextData& data, URL url, URL responseURL, String mimeType) { data.scriptResourceMap.add(WTF::move(url), ServiceWorkerImportedScript { ScriptBuffer(), WTF::move(responseURL), WTF::move(mimeType) }); }
    static void addWorkerScript(ServiceWorkerScripts& scripts, URL url, ScriptBuffer script) { scripts.importedScripts.add(WTF::move(url), WTF::move(script)); }
    static OptionalRegistrations makeOptionalRegistrations(RegistrationsVector&& v) { return WTF::move(v); }
    static OptionalScriptsList makeOptionalScriptsList(ScriptsVector&& v) { return WTF::move(v); }
    static OptionalScripts makeOptionalScripts(ServiceWorkerScripts&& v) { return WTF::move(v); }
    static ScriptBuffer copyScriptBuffer(const ScriptBuffer& script) { return script; }
    static URL resolveURL(const URL& base, const String& relative) { return URL { base, relative }; }
    [[nodiscard]] static bool decodeRoute(WTF::Persistence::Decoder& d, RouteVector& routes) { auto r = ServiceWorkerRouteCoder::decodeForPersistence(d); return r ? (routes.append(WTF::move(*r)), true) : false; } // NOLINT

private:

    WEBCORE_EXPORT static uint64_t createState(String path);
    WEBCORE_EXPORT static void destroyState(uint64_t key);
    WEBCORE_EXPORT static OptionalRegistrations importRegistrations(uint64_t key, String topOriginIdentifier);
    WEBCORE_EXPORT static OptionalOrigins importOrigins(uint64_t key);
    WEBCORE_EXPORT static OptionalScriptsList updateRegistrations(uint64_t key, RegistrationsVectorArgument, RegistrationKeysVector);
    WEBCORE_EXPORT static OptionalScripts retrieveWorkerScripts(uint64_t key, ServiceWorkerIdentifier, ServiceWorkerRegistrationKey, URL mainScriptURL, URLVector importedScriptURLs);
    WEBCORE_EXPORT static void deleteAllFiles(uint64_t key);

    uint64_t m_swiftKey;
};

} // namespace WebCore
