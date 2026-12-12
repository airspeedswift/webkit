/*
 * Copyright (C) 2014-2019 Apple Inc. All rights reserved.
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

#include "AuthenticationChallengeDisposition.h"
#include "AuthenticationChallengeProxy.h"
#include "WebsiteDataStoreClient.h"
#include <JavaScriptCore/ConsoleTypes.h>
#include <WebCore/Credential.h>
#include <WebCore/NotificationData.h>
#include <WebCore/RegistrableDomain.h>
#include <wtf/CompletionHandler.h>
#include <wtf/HashMap.h>
#include <wtf/RefCountable.h>
#include <wtf/RetainPtr.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/URL.h>
#include <wtf/Vector.h>
#include <wtf/text/WTFString.h>

OBJC_CLASS WKWebsiteDataStoreClientHolder;

namespace WebKit {

class WebPageProxy;

// FIXME: Swift does not import -[_WKNotificationData _initWithCoreData:], whose argument is a C++ reference.
RetainPtr<CFTypeRef> createNotificationData(const WebCore::NotificationData&);

// The client the Cocoa API installs for a _WKWebsiteDataStoreDelegate. Each override is one call to the member after it,
// whose body is Swift (WKWebsiteDataStore+Client.swift); the Swift messages the delegate through the holder this client keeps.
class SWIFT_PRIVATE_FILEID("WebKit/WKWebsiteDataStore+Client.swift") WebsiteDataStoreClientCocoa final : public WebsiteDataStoreClient {
    WTF_MAKE_TZONE_ALLOCATED(WebsiteDataStoreClientCocoa);
public:
    explicit WebsiteDataStoreClientCocoa(WKWebsiteDataStoreClientHolder *);

    // FIXME: RegistrableDomain::string() returns a reference, which Swift does not import.
    static String domainString(const WebCore::RegistrableDomain& domain) { return domain.string(); }

    using NotificationPermissionMap = HashMap<String, bool>;
    using StorageSpaceHandler = CompletionHandler<void(std::optional<uint64_t>)>;
    using StorageSpaceHandlerArgument = MoveOnlyArgument<StorageSpaceHandler>;
    using BoolHandlerArgument = MoveOnlyArgument<CompletionHandler<void(bool)>>;
    using AuthenticationChallengeHandlerBox = CompletionHandlerBox<void(AuthenticationChallengeDisposition, WebCore::Credential)>;
    using OptionalMasterKey = std::optional<Vector<uint8_t>>;
    using MasterKeyHandlerBox = CompletionHandlerBox<void(OptionalMasterKey)>;
    using NotificationDataVector = Vector<WebCore::NotificationData>;
    using NotificationDataVectorHandlerBox = CompletionHandlerBox<void(NotificationDataVector)>;
    using WebPageProxyHandlerBox = CompletionHandlerBox<void(WebPageProxy*)>;

    // FIXME: HashMap::set is a template Swift does not import.
    static void setNotificationPermission(NotificationPermissionMap& map, const String& origin, bool isGranted) { map.set(origin, isGranted); }

    // FIXME: URL's constructor from a string takes a text encoding pointer, which Swift reads as unsafe.
    static String originStringForURLString(const String& urlString) { return WebCore::SecurityOriginData::fromURL(URL { urlString }).toString(); }

private:
    void didExceedMemoryFootprintThreshold(size_t, const String&, unsigned, Seconds, bool, WebCore::WasPrivateRelayed, CanSuspend) final;
    void reportServiceWorkerConsoleMessage(const URL&, const WebCore::SecurityOriginData&, MessageSource, MessageLevel, const String&, unsigned long) final;
    void notifyBackgroundFetchChange(const String&, BackgroundFetchChange) final;
    void didEvictDataForDomains(const Vector<WebCore::RegistrableDomain>&) final;
    void navigationToNotificationActionURL(const URL&) final;
    void didAllowPrivateTokenUsageByThirdPartyForTesting(bool, URL&&) final;
    bool hasGetDisplayedNotifications() const final;
    void workerUpdatedAppBadge(const WebCore::SecurityOriginData&, std::optional<uint64_t>) final;
    void requestStorageSpace(const WebCore::SecurityOriginData&, const WebCore::SecurityOriginData&, uint64_t, uint64_t, uint64_t, CompletionHandler<void(std::optional<uint64_t>)>&&) final;
    void requestBackgroundFetchPermission(const WebCore::SecurityOriginData&, const WebCore::SecurityOriginData&, CompletionHandler<void(bool)>&&) final;
    HashMap<String, bool> notificationPermissions() final;
    bool showNotification(const WebCore::NotificationData&) final;
    void didReceiveAuthenticationChallenge(Ref<AuthenticationChallengeProxy>&&) final;
    void webCryptoMasterKey(CompletionHandler<void(std::optional<Vector<uint8_t>>&&)>&&) final;
    void getDisplayedNotifications(const WebCore::SecurityOriginData&, CompletionHandler<void(Vector<WebCore::NotificationData>&&)>&&) final;
    void openWindowFromServiceWorker(const String&, const WebCore::SecurityOriginData&, CompletionHandler<void(WebPageProxy*)>&&) final;

    static void memoryFootprintExceeded(CFTypeRef holder, size_t footprint, String domain, unsigned pageCount, double processLifetime, bool inForeground, bool wasPrivateRelayed, bool canSuspend);
    static void serviceWorkerConsoleMessageReported(CFTypeRef holder, String message);
    static void backgroundFetchChanged(CFTypeRef holder, String identifier, BackgroundFetchChange);
    static void dataEvictedForDomains(CFTypeRef holder, Vector<WebCore::RegistrableDomain> domains);
    static void notificationActionURLNavigated(CFTypeRef holder, URL);
    static void privateTokenUsageAllowedForTesting(CFTypeRef holder, bool wasAllowed, URL resourceURL);
    static bool delegateGetsDisplayedNotifications(CFTypeRef holder);
    static void appBadgeUpdated(CFTypeRef holder, WebCore::SecurityOriginData, bool hasBadge, uint64_t badge);
    static void storageSpaceRequested(CFTypeRef holder, URL topOrigin, URL frameOrigin, uint64_t quota, uint64_t currentSize, uint64_t spaceRequired, StorageSpaceHandlerArgument);
    static void backgroundFetchPermissionRequested(CFTypeRef holder, URL topOrigin, URL frameOrigin, BoolHandlerArgument);
    static NotificationPermissionMap delegateNotificationPermissions(CFTypeRef holder);
    static bool notificationShown(CFTypeRef holder, CFTypeRef notification);

    // Each box below is called once, by the delegate's block on the queue the delegate calls it on, or on the main run loop
    // when the delegate is not asked.
    SWIFT_UNSAFE static void authenticationChallengeReceived(CFTypeRef holder, AuthenticationChallengeProxy&, AuthenticationChallengeHandlerBox&);
    SWIFT_UNSAFE static void masterKeyRequested(CFTypeRef holder, MasterKeyHandlerBox&);
    SWIFT_UNSAFE static void displayedNotificationsRequested(CFTypeRef holder, WebCore::SecurityOriginData, NotificationDataVectorHandlerBox&);
    SWIFT_UNSAFE static void openWindowRequested(CFTypeRef holder, URL, WebCore::SecurityOriginData, WebPageProxyHandlerBox&);

    RetainPtr<WKWebsiteDataStoreClientHolder> m_holder;
};

} // namespace WebKit
