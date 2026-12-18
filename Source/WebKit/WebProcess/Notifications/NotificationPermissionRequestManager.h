/*
 * Copyright (C) 2011, 2012 Apple Inc. All rights reserved.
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

#ifndef NotificationPermissionRequestManager_h
#define NotificationPermissionRequestManager_h

#include "SwiftStateKey.h"
#include "WebPageProxyMessages.h"
#include "WebProcess.h"
#include <WebCore/NotificationClient.h>
#include <WebCore/NotificationPermissionCallback.h>
#include <WebCore/PageIdentifier.h>
#include <WebCore/SecurityOriginData.h>
#include <wtf/RefCountable.h>
#include <wtf/RefCounted.h>
#include <wtf/RefPtr.h>
#include <wtf/SwiftBridging.h>
#include <wtf/text/WTFString.h>

namespace WebCore {
class Notification;
}

namespace WebKit {

class WebPage;

/// FIXME: Need to keep a queue of pending notifications which permission is still being requested.
class SWIFT_PRIVATE_FILEID("WebKit/ServiceWorkerNotifications.swift") NotificationPermissionRequestManager : public RefCounted<NotificationPermissionRequestManager>, public SwiftStateKey {
public:
    using Permission = WebCore::NotificationClient::Permission;
    using PermissionHandler = WebCore::NotificationClient::PermissionHandler;
    using PermissionHandlerArgument = WTF::MoveOnlyArgument<PermissionHandler>;

    template<typename Page = WebPage>
    static Ref<NotificationPermissionRequestManager> create(Page* page)
    {
        return adoptRef(*new NotificationPermissionRequestManager(page ? std::optional { page->identifier() } : std::nullopt));
    }

    ~NotificationPermissionRequestManager() { destroyState(); }

#if ENABLE(NOTIFICATIONS)
    void startRequest(WebCore::SecurityOriginData, PermissionHandlerArgument);
#endif

    // For testing purposes only.
    void setPermissionLevelForTesting(String originString, bool allowed);
    void removeAllPermissionsForTesting();

private:
    explicit NotificationPermissionRequestManager(std::optional<WebCore::PageIdentifier> pageIdentifier)
        : m_pageIdentifier(pageIdentifier)
    { }

    void destroyState();
    static void sendRequestNotificationPermission(IPC::Connection& connection, uint64_t pageID, const String& originString, CompletionHandler<void(bool)>&& cb)
    {
        connection.sendWithAsyncReply(Messages::WebPageProxy::RequestNotificationPermission(originString), WTF::move(cb), pageID);
    }

    std::optional<WebCore::PageIdentifier> m_pageIdentifier;
};

} // namespace WebKit

#endif // NotificationPermissionRequestManager_h
