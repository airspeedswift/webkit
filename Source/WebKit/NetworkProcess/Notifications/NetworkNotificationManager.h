/*
 * Copyright (C) 2021 Apple Inc. All rights reserved.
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

#if ENABLE(WEB_PUSH_NOTIFICATIONS)

#include "NetworkProcess.h"
#include "NotificationManagerMessageHandler.h"
#include "SharedPreferencesForWebProcess.h"
#include "SwiftStateKey.h"
#include "WebPushDaemonConnectionConfiguration.h"
#include "WebPushMessage.h"
#include <WebCore/ExceptionData.h>
#include <WebCore/NotificationData.h>
#include <WebCore/NotificationDirection.h>
#include <WebCore/NotificationResources.h>
#include <WebCore/PushSubscriptionData.h>
#include <WebCore/SecurityOriginData.h>
#include <WebCore/ServiceWorkerIdentifier.h>
#include <WebCore/ServiceWorkerTypes.h>
#include <wtf/HashSet.h>
#include <wtf/RefCountable.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/UniqueRef.h>
#include <wtf/text/WTFString.h>

namespace WebCore {
class NotificationResources;
class SecurityOriginData;
}

namespace WebKit {

namespace WebPushD {
class Connection;
enum class MessageType : uint8_t;
}

class NetworkNotificationManager : public NotificationManagerMessageHandler, public RefCounted<NetworkNotificationManager> {
    WTF_MAKE_TZONE_ALLOCATED(NetworkNotificationManager);
public:
    using UnsignedHandlerArgument = WTF::MoveOnlyArgument<CompletionHandler<void(unsigned)>>;
    using OptionalUInt64HandlerArgument = WTF::MoveOnlyArgument<CompletionHandler<void(std::optional<uint64_t>)>>;
    using PendingPushMessageHandlerArgument = WTF::MoveOnlyArgument<CompletionHandler<void(const std::optional<WebPushMessage>&)>>;
    using PendingPushMessagesHandlerArgument = WTF::MoveOnlyArgument<CompletionHandler<void(const Vector<WebPushMessage>&)>>;
    using SubscribeHandlerArgument = WTF::MoveOnlyArgument<CompletionHandler<void(std::expected<WebCore::PushSubscriptionData, WebCore::ExceptionData>&&)>>;
    using UnsubscribeHandlerArgument = WTF::MoveOnlyArgument<CompletionHandler<void(std::expected<bool, WebCore::ExceptionData>&&)>>;
    using GetPushSubscriptionHandlerArgument = WTF::MoveOnlyArgument<CompletionHandler<void(std::expected<std::optional<WebCore::PushSubscriptionData>, WebCore::ExceptionData>&&)>>;
    using OriginsHandlerArgument = WTF::MoveOnlyArgument<CompletionHandler<void(Vector<WebCore::SecurityOriginData>&&)>>;
    using GetNotificationsHandlerArgument = WTF::MoveOnlyArgument<CompletionHandler<void(std::expected<Vector<WebCore::NotificationData>, WebCore::ExceptionData>&&)>>;
    using OptionalPushSubscriptionIdentifier = std::optional<WebCore::PushSubscriptionIdentifier>;
    using OptionalUInt64 = std::optional<uint64_t>;
    using RefPtrNotificationResources = RefPtr<WebCore::NotificationResources>;

    static Ref<NetworkNotificationManager> create(const String& webPushMachServiceName, WebPushD::WebPushDaemonConnectionConfiguration&&);
    ~NetworkNotificationManager();

    SWIFT_UNSAFE void ref() const final { RefCounted::ref(); }
    SWIFT_UNSAFE void deref() const final { RefCounted::deref(); }

    void setPushAndNotificationsEnabledForOrigin(WebCore::SecurityOriginData, bool, VoidCallbackArgument);
    void getPendingPushMessage(PendingPushMessageHandlerArgument);
    void getPendingPushMessages(PendingPushMessagesHandlerArgument);

    void subscribeToPushService(URL scopeURL, WebCore::ServiceWorkerByteVector applicationServerKey, SubscribeHandlerArgument);
    void unsubscribeFromPushService(URL scopeURL, OptionalPushSubscriptionIdentifier, UnsubscribeHandlerArgument);
    void getPushSubscription(URL scopeURL, GetPushSubscriptionHandlerArgument);

    void requestPermission(WebCore::SecurityOriginData&&, CompletionHandler<void(bool)>&&) final;
    void getPermissionState(WebCore::SecurityOriginData&&, CompletionHandler<void(WebCore::PushPermissionState)>&&) final;

    void incrementSilentPushCount(WebCore::SecurityOriginData, UnsignedHandlerArgument);
    void removeAllPushSubscriptions(UnsignedHandlerArgument);
    void removePushSubscriptionsForOrigin(WebCore::SecurityOriginData, UnsignedHandlerArgument);
    void getAllPushSubscriptionOrigins(OriginsHandlerArgument);

    void showNotification(WebCore::NotificationData, RefPtrNotificationResources, VoidCallbackArgument);
    void getNotifications(URL registrationURL, String tag, GetNotificationsHandlerArgument);
    void clearNotifications(NotificationUUIDVector) final;

    void getAppBadgeForTesting(OptionalUInt64HandlerArgument);
    void setAppBadge(WebCore::SecurityOriginData, OptionalUInt64) final;

    void setServiceWorkerIsBeingInspected(URL, bool isInspected);

private:
    NetworkNotificationManager(const String& webPushMachServiceName, WebPushD::WebPushDaemonConnectionConfiguration&&);

    void showNotification(IPC::Connection&, const WebCore::NotificationData&, RefPtr<WebCore::NotificationResources>&&, CompletionHandler<void()>&&) final;
    void cancelNotification(WebCore::SecurityOriginData, WTF::UUID) final;
    void didDestroyNotification(WTF::UUID) final;
    void pageWasNotifiedOfNotificationPermission() final { }
    void getPermissionStateSync(WebCore::SecurityOriginData&&, CompletionHandler<void(WebCore::PushPermissionState)>&&) final;
    std::optional<SharedPreferencesForWebProcess> sharedPreferencesForWebProcess(const IPC::Connection&) const final;

    const RefPtr<WebPushD::Connection> m_connection;
};

} // namespace WebKit

#endif // ENABLE(WEB_PUSH_NOTIFICATIONS)
