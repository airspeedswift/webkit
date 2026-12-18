/*
 * Copyright (C) 2011, 2012, 2013 Apple Inc. All rights reserved.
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

#include "MessageReceiver.h"
#include "SwiftStateKey.h"
#include "WebNotificationManagerMessages.h"
#include "WebPage.h"
#include "WebProcess.h"
#include "WebProcessCreationParameters.h"
#include "WebProcessSupplement.h"
#include <WebCore/NotificationClient.h>
#include <WebCore/NotificationData.h>
#include <WebCore/NotificationResources.h>
#include <WebCore/PageIdentifier.h>
#include <WebCore/PushPermissionState.h>
#include <WebCore/ScriptExecutionContextIdentifier.h>
#include <WebCore/SecurityOriginData.h>
#include <WebCore/Settings.h>
#include <optional>
#include <wtf/CompletionHandler.h>
#include <wtf/Noncopyable.h>
#include <wtf/RefCountable.h>
#include <wtf/RefPtr.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMallocInlines.h> // NOLINT
#include <wtf/UUID.h>
#include <wtf/Vector.h>
#include <wtf/WeakRef.h>
#include <wtf/text/WTFString.h>

#if ENABLE(NOTIFICATIONS)
#include "NetworkProcessConnection.h"
#include "NotificationManagerMessageHandlerMessages.h"
#include <WebCore/Notification.h>
#include <WebCore/SWContextManager.h>
#include <WebCore/UserGestureIndicator.h>
#endif

namespace WebCore {
class SecurityOrigin;
}

namespace WebKit {

class WebPage;

class SWIFT_SHARED_REFERENCE(.ref, .deref) SWIFT_RETURNED_AS_UNRETAINED_BY_DEFAULT SWIFT_PRIVATE_FILEID("WebKit/ServiceWorkerNotifications.swift") WebNotificationManager : public WebProcessSupplement, public IPC::MessageReceiver, public SwiftStateKey {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(WebNotificationManager);
    WTF_MAKE_NONCOPYABLE(WebNotificationManager);
public:
    static Ref<WebNotificationManager> singletonRef() { return WebProcess::singleton().notificationManager(); }
#if ENABLE(NOTIFICATIONS)
    static Ref<IPC::Connection> networkProcessIPCConnection() { return WebProcess::singleton().ensureNetworkProcessConnection().connection(); }
#endif
    static WebCore::SecurityOriginData originFromURLString(const String& originString) { return WebCore::SecurityOriginData::fromURL(URL { originString }); }
    enum class NotificationEventKind : uint8_t { Show, Click, Close };
    struct SyncPermissionResult {
        bool succeeded;
        uint8_t error;
        WebCore::PushPermissionState permission;
    };

    explicit WebNotificationManager(WebProcess& process)
        : m_process(process)
    {
#if ENABLE(NOTIFICATIONS)
        process.addMessageReceiver(Messages::WebNotificationManager::messageReceiverName(), *this);
#endif
    }

    ~WebNotificationManager()
    {
        destroyState();
    }

    SWIFT_UNSAFE void ref() const final
    {
        m_process->ref();
    }
    SWIFT_UNSAFE void deref() const final
    {
        m_process->deref();
    }

    static ASCIILiteral supplementName()
    {
        return "WebNotificationManager"_s;
    }

    bool show(WebCore::NotificationData, RefPtr<WebCore::NotificationResources>, WebPage*, VoidCallbackArgument);
    void cancel(WebCore::NotificationData, WebPage*);
    void requestPermission(WebCore::SecurityOriginData, WebPage*, BoolCallbackArgument);

    // This callback comes from WebCore, not messaged from the UI process.
    void didDestroyNotification(WebCore::NotificationData, WebPage*);

    void didUpdateNotificationDecision(String originString, bool allowed);

    // Looks in local cache for permission. If not found, returns DefaultDenied.
    WebCore::NotificationClient::Permission policyForOrigin(String originString, WebPage* = nullptr) const;

    void removeAllPermissionsForTesting();

private:
    // WebProcessSupplement
    void initialize(const WebProcessCreationParameters& parameters) override
    {
#if ENABLE(NOTIFICATIONS)
        for (auto& [origin, allowed] : parameters.notificationPermissions)
            didUpdateNotificationDecision(origin, allowed);
#else
        UNUSED_PARAM(parameters);
#endif
    }

    // IPC::MessageReceiver
    // Implemented in generated WebNotificationManagerMessageReceiver.cpp
    void didReceiveMessage(IPC::Connection&, IPC::Decoder&) override;

    void destroyState();
    static bool pageNotificationsEnabled(WebPage* page) { return !page || page->corePage()->settings().notificationsEnabled(); }

#if ENABLE(NOTIFICATIONS)
    static void dispatchNotificationEvent(WebCore::ScriptExecutionContextIdentifier contextIdentifier, const WTF::UUID& notificationID, NotificationEventKind kind)
    {
        WebCore::Notification::ensureOnNotificationThread(contextIdentifier, notificationID, [kind](auto* notification) {
            if (!notification)
                return;
            switch (kind) {
            case NotificationEventKind::Show:
                notification->dispatchShowEvent();
                return;
            case NotificationEventKind::Click:
                if (isMainRunLoop()) {
                    WebCore::UserGestureIndicator indicator(WebCore::IsProcessingUserGesture::Yes);
                    notification->dispatchClickEvent();
                } else
                    notification->dispatchClickEvent();
                return;
            case NotificationEventKind::Close:
                notification->dispatchCloseEvent();
                return;
            }
        });
    }
#endif

#if ENABLE(WEB_PUSH_NOTIFICATIONS) && ENABLE(NOTIFICATIONS)
    static SyncPermissionResult sendGetPermissionStateSync(IPC::Connection& connection, uint64_t destinationID, WebCore::SecurityOriginData origin)
    {
        auto result = connection.sendSync(Messages::NotificationManagerMessageHandler::GetPermissionStateSync(WTF::move(origin)), destinationID);
        bool succeeded = result.succeeded();
        uint8_t error = succeeded ? 0 : static_cast<uint8_t>(result.error());
        auto [pushPermission] = result.takeReplyOr(WebCore::PushPermissionState::Denied);
        return { succeeded, error, pushPermission };
    }
#endif

    WeakRef<WebProcess> m_process;
};

} // namespace WebKit
