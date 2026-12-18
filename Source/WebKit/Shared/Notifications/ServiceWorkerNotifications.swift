// Copyright (C) 2011, 2012 Apple Inc. All rights reserved.
// Copyright (C) 2011-2025 Apple Inc. All rights reserved.
// Copyright (C) 2021 Apple Inc. All rights reserved.
// Copyright (C) 2022 Apple Inc. All rights reserved.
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

import WebKit_Internal
import wtf

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Shared Keys

#if ENABLE_NOTIFICATIONS
private enum SecurityOriginKey: Hashable {
    case tuple(scheme: String, host: String, port: UInt16?)
    case opaque(process: UInt64, object: UInt64)

    init(_ origin: WebCore.SecurityOriginData) {
        if let opaqueID = Optional(fromCxx: origin.opaqueOriginIdentifier()) {
            self = .opaque(
                process: opaqueID.processIdentifier().toUInt64(),
                object: WebCore.SWServer.opaqueOriginObjectID(origin)
            )
        } else {
            self = .tuple(
                scheme: origin[.Protocol].description,
                host: origin[.Host].description,
                port: Optional(fromCxx: origin.port())
            )
        }
    }
}
#endif

// MARK: - NetworkNotificationManager

#if ENABLE_WEB_PUSH_NOTIFICATIONS
extension WebKit.NetworkNotificationManager {
    private func pushSender() -> IPC.RefCountedMessageSender? {
        hasPushSender() ? protectedPushSender().get() : nil
    }

    @cxx
    @implementation
    func setPushAndNotificationsEnabledForOrigin(
        _ origin: WebCore.SecurityOriginData,
        _ enabled: Bool,
        _ completionHandler: WebKit.VoidCallbackArgument
    ) {
        guard let sender = pushSender() else {
            var handler = completionHandler.take()
            handler()
            return
        }

        _ = Messages.PushClientConnection.sendWithAsyncReplySetPushAndNotificationsEnabledForOrigin(
            sender,
            origin.toString(),
            enabled,
            completionHandler.take()
        )
    }

    @cxx
    @implementation
    func getPendingPushMessage(_ completionHandler: PendingPushMessageHandlerArgument) {
        guard let sender = pushSender() else {
            return
        }

        let handlerBox = NonCopyableBox(consuming: completionHandler.take())
        _ = Messages.PushClientConnection.sendWithAsyncReplyGetPendingPushMessage(
            sender,
            .init { message in
                let count: UInt32 = message.value != nil ? 1 : 0
                WebKit.LogChannel.Push().releaseLog.log("Done getting \(count) push messages")
                var handler = handlerBox.take()
                handler(message)
            }
        )
    }

    @cxx
    @implementation
    func getPendingPushMessages(_ completionHandler: PendingPushMessagesHandlerArgument) {
        guard let sender = pushSender() else {
            return
        }

        let handlerBox = NonCopyableBox(consuming: completionHandler.take())
        _ = Messages.PushClientConnection.sendWithAsyncReplyGetPendingPushMessages(
            sender,
            .init { messages in
                let count = UInt32(messages.size())
                WebKit.LogChannel.Push().debugLog.log("Done getting \(count) push messages")
                var handler = handlerBox.take()
                handler(messages)
            }
        )
    }

    @cxx
    @implementation
    func showNotification(
        _ notification: WebCore.NotificationData,
        _ notificationResources: RefPtrNotificationResources,
        _ completionHandler: WebKit.VoidCallbackArgument
    ) {
        guard let sender = pushSender() else {
            var handler = completionHandler.take()
            handler()
            return
        }

        _ = Messages.PushClientConnection.sendWithAsyncReplyShowNotification(
            sender,
            notification,
            notificationResources.get(),
            completionHandler.take()
        )
    }

    @cxx
    @implementation
    func getNotifications(
        _ registrationURL: WTF.URL,
        _ tag: WTF.String,
        _ completionHandler: GetNotificationsHandlerArgument
    ) {
        guard let sender = pushSender() else {
            var handler = completionHandler.take()
            handler(
                consuming: WTF.makeUnexpected(
                    WebCore.ExceptionData(code: .InvalidStateError, message: WTF.String("No active connection to webpushd"))
                )
            )
            return
        }

        _ = Messages.PushClientConnection.sendWithAsyncReplyGetNotifications(
            sender,
            registrationURL,
            tag,
            completionHandler.take()
        )
    }

    @cxx
    @implementation
    func cancelNotification(_ origin: WebCore.SecurityOriginData, _ notificationID: WTF.UUID) {
        guard let sender = pushSender() else {
            return
        }

        Messages.PushClientConnection.sendCancelNotification(sender, origin, notificationID)
    }

    @cxx
    @implementation
    func clearNotifications(_ notificationIDs: WebKit.NotificationUUIDVector) {
        _ = pushSender()
    }

    @cxx
    @implementation
    func didDestroyNotification(_ notificationID: WTF.UUID) {
        _ = pushSender()
    }

    @cxx
    @implementation
    func requestPermissionImpl(
        _ origin: WebCore.SecurityOriginData,
        _ completionHandler: WebKit.BoolCallbackArgument
    ) {
        guard let sender = pushSender() else {
            WebKit.LogChannel.Push().releaseLog
                .error(
                    "requestPermission failed: no active connection to webpushd"
                )
            var handler = completionHandler.take()
            handler(false)
            return
        }

        _ = Messages.PushClientConnection.sendWithAsyncReplyRequestPushPermission(
            sender,
            origin,
            completionHandler.take()
        )
    }

    @cxx
    @implementation
    func setAppBadge(_ origin: WebCore.SecurityOriginData, _ badge: OptionalUInt64) {
        guard let sender = pushSender() else {
            return
        }

        Messages.PushClientConnection.sendSetAppBadge(sender, origin, badge)
    }

    @cxx
    @implementation
    func subscribeToPushService(
        _ scopeURL: WTF.URL,
        _ applicationServerKey: WebCore.ServiceWorkerByteVector,
        _ completionHandler: SubscribeHandlerArgument
    ) {
        guard let sender = pushSender() else {
            var handler = completionHandler.take()
            handler(
                consuming: WTF.makeUnexpected(WebCore.ExceptionData(code: .AbortError, message: WTF.String("No connection to push daemon")))
            )
            return
        }

        _ = Messages.PushClientConnection.sendWithAsyncReplySubscribeToPushService(
            sender,
            scopeURL,
            applicationServerKey,
            completionHandler.take()
        )
    }

    @cxx
    @implementation
    func unsubscribeFromPushService(
        _ scopeURL: WTF.URL,
        _ pushSubscriptionIdentifier: OptionalPushSubscriptionIdentifier,
        _ completionHandler: UnsubscribeHandlerArgument
    ) {
        guard let sender = pushSender() else {
            var handler = completionHandler.take()
            handler(
                consuming: WTF.makeUnexpected(WebCore.ExceptionData(code: .AbortError, message: WTF.String("No connection to push daemon")))
            )
            return
        }

        _ = Messages.PushClientConnection.sendWithAsyncReplyUnsubscribeFromPushService(
            sender,
            scopeURL,
            pushSubscriptionIdentifier,
            completionHandler.take()
        )
    }

    @cxx
    @implementation
    func getPushSubscription(
        _ scopeURL: WTF.URL,
        _ completionHandler: GetPushSubscriptionHandlerArgument
    ) {
        guard let sender = pushSender() else {
            var handler = completionHandler.take()
            handler(consuming: .init())
            return
        }

        _ = Messages.PushClientConnection.sendWithAsyncReplyGetPushSubscription(
            sender,
            scopeURL,
            completionHandler.take()
        )
    }

    @cxx
    @implementation
    func incrementSilentPushCount(
        _ origin: WebCore.SecurityOriginData,
        _ completionHandler: UnsignedHandlerArgument
    ) {
        guard let sender = pushSender() else {
            var handler = completionHandler.take()
            handler(0)
            return
        }

        let handlerBox = NonCopyableBox(consuming: completionHandler.take())
        _ = Messages.PushClientConnection.sendWithAsyncReplyIncrementSilentPushCount(
            sender,
            origin,
            .init { count in
                var handler = handlerBox.take()
                handler(count)
            }
        )
    }

    @cxx
    @implementation
    func removeAllPushSubscriptions(_ completionHandler: UnsignedHandlerArgument) {
        guard let sender = pushSender() else {
            var handler = completionHandler.take()
            handler(0)
            return
        }

        let handlerBox = NonCopyableBox(consuming: completionHandler.take())
        _ = Messages.PushClientConnection.sendWithAsyncReplyRemoveAllPushSubscriptions(
            sender,
            .init { removed in
                var handler = handlerBox.take()
                handler(removed)
            }
        )
    }

    @cxx
    @implementation
    func removePushSubscriptionsForOrigin(
        _ origin: WebCore.SecurityOriginData,
        _ completionHandler: UnsignedHandlerArgument
    ) {
        guard let sender = pushSender() else {
            var handler = completionHandler.take()
            handler(0)
            return
        }

        let handlerBox = NonCopyableBox(consuming: completionHandler.take())
        _ = Messages.PushClientConnection.sendWithAsyncReplyRemovePushSubscriptionsForOrigin(
            sender,
            origin,
            .init { removed in
                var handler = handlerBox.take()
                handler(removed)
            }
        )
    }

    @cxx
    @implementation
    func getAllPushSubscriptionOrigins(_ completionHandler: OriginsHandlerArgument) {
        guard let sender = pushSender() else {
            var handler = completionHandler.take()
            handler(consuming: .init())
            return
        }

        _ = Messages.PushClientConnection.sendWithAsyncReplyGetAllPushSubscriptionOrigins(
            sender,
            completionHandler.take()
        )
    }

    @cxx
    @implementation
    func getAppBadgeForTesting(_ completionHandler: OptionalUInt64HandlerArgument) {
        guard let sender = pushSender() else {
            var handler = completionHandler.take()
            handler(OptionalUInt64())
            return
        }

        let handlerBox = NonCopyableBox(consuming: completionHandler.take())
        _ = Messages.PushClientConnection.sendWithAsyncReplyGetAppBadgeForTesting(
            sender,
            .init { badge in
                var handler = handlerBox.take()
                handler(badge)
            }
        )
    }

    @cxx
    @implementation
    func setServiceWorkerIsBeingInspected(_ scopeURL: WTF.URL, _ isInspected: Bool) {
        guard let sender = pushSender() else {
            return
        }

        _ = Messages.PushClientConnection.sendWithAsyncReplySetServiceWorkerIsBeingInspected(
            sender,
            scopeURL,
            isInspected,
            WTF.VoidCompletionHandler {}
        )
    }

    @cxx
    @implementation
    func getPermissionStateImpl(
        _ origin: WebCore.SecurityOriginData,
        _ completionHandler: WebKit.PushPermissionStateHandlerArgument
    ) {
        guard let sender = pushSender() else {
            var handler = completionHandler.take()
            handler(.Denied)
            return
        }

        _ = Messages.PushClientConnection.sendWithAsyncReplyGetPushPermissionState(
            sender,
            origin,
            completionHandler.take()
        )
    }

    @cxx
    @implementation
    func sharedPreferencesForWebProcess(
        _ connection: borrowing IPC.Connection
    ) -> WebKit.OptionalSharedPreferencesForWebProcess {
        guard let webProcessConnection = WebKit.NetworkProcess.singleton().webProcessConnection(connection) else {
            return WebKit.OptionalSharedPreferencesForWebProcess()
        }

        return webProcessConnection.sharedPreferencesForWebProcess()
    }
}
#endif

// MARK: - WebNotificationManager

private final class WebNotificationManagerState {
    #if ENABLE_NOTIFICATIONS
    var nonPersistentNotificationsContexts: [NotificationUUIDKey: WebCore.ScriptExecutionContextIdentifier] = [:]
    var permissionsMap: [String: Bool] = [:]
    #endif
}

@MainActor
private let webNotificationManagerStates = MainActorStateTable { WebNotificationManagerState() }

@MainActor
extension WebKit.WebNotificationManager {
    private var state: WebNotificationManagerState {
        webNotificationManagerStates.withState(for: swiftKey()) { $0 }
    }

    @cxx
    @implementation
    func destroyState() {
        webNotificationManagerStates.remove(for: swiftKey())
    }

    #if ENABLE_NOTIFICATIONS
    private static func notificationTarget(
        for pageIdentifier: WebCore.PageIdentifier?
    ) -> (connection: IPC.Connection, destinationID: UInt64) {
        #if ENABLE_WEB_PUSH_NOTIFICATIONS
        if WebCore.DeprecatedGlobalSettings.builtInNotificationsEnabled() {
            let process = WebKit.WebProcess.singleton()
            return (
                Self.networkProcessIPCConnection().get(),
                process.sessionID().toUInt64()
            )
        }
        #endif

        // Pageless notification messages are, by default, on behalf of a service worker.
        // So use the service worker connection's page identifier.
        let resolvedPageID = pageIdentifier ?? WebCore.SWContextManager.singleton().connection()?.pageIdentifier()
        assert(resolvedPageID != nil)
        // swift-format-ignore: NeverForceUnwrap
        let parentConnection = WebKit.WebProcess.singleton().parentProcessConnection()!
        // swift-format-ignore: NeverForceUnwrap
        return (parentConnection, resolvedPageID!.toUInt64())
    }
    #endif

    @cxx
    @implementation
    func didUpdateNotificationDecision(_ originString: WTF.String, _ allowed: Bool) {
        #if ENABLE_NOTIFICATIONS
        if !originString.isEmpty() {
            state.permissionsMap[originString.description] = allowed
        }
        #endif
    }

    @MainActor
    func didUpdateNotificationDecision(
        connection: IPC.Connection,
        originString: String?,
        allowed: Bool
    ) {
        #if ENABLE_NOTIFICATIONS
        if let originString, !originString.isEmpty {
            state.permissionsMap[originString] = allowed
        }
        #endif
    }

    @MainActor
    func didRemoveNotificationDecisions(
        connection: IPC.Connection,
        originStrings: [String?]
    ) {
        #if ENABLE_NOTIFICATIONS
        let state = self.state
        for originString in originStrings {
            if let originString, !originString.isEmpty {
                state.permissionsMap.removeValue(forKey: originString)
            }
        }
        #endif
    }

    @cxx
    @implementation
    func policyForOrigin(
        _ originString: WTF.String,
        _ page: WebKit.WebPage?
    ) -> WebCore.NotificationPermission {
        let pageIdentifier = page?.identifier()
        #if ENABLE_WEB_PUSH_NOTIFICATIONS && ENABLE_NOTIFICATIONS
        if WebCore.DeprecatedGlobalSettings.builtInNotificationsEnabled() {
            let process = WebKit.WebProcess.singleton()
            let connection = Self.networkProcessIPCConnection().get()
            let origin = Self.originFromURLString(originString)
            let result = Self.sendGetPermissionStateSync(connection, process.sessionID().toUInt64(), origin)
            if !result.succeeded {
                WebKit.LogChannel.Notifications().releaseLog
                    .error(
                        "Could not look up notification permission for origin \(originString.description, privacy: .sensitive): \(result.error)"
                    )
            }

            switch result.permission {
            case .Denied:
                return .Denied
            case .Granted:
                return .Granted
            case .Prompt:
                return .Default
            @unknown default:
                fatalError("Unexpected PushPermissionState")
            }
        }
        #endif

        #if ENABLE_NOTIFICATIONS
        if originString.isEmpty() {
            return .Default
        }

        if let allowed = state.permissionsMap[originString.description] {
            if allowed, let pageID = pageIdentifier {
                let target = Self.notificationTarget(for: pageID)
                NotificationManagerMessageHandlerMessages.pageWasNotifiedOfNotificationPermission(
                    on: target.connection,
                    to: target.destinationID
                )
            }
            return allowed ? .Granted : .Denied
        }
        #endif

        return .Default
    }

    @cxx
    @implementation
    func removeAllPermissionsForTesting() {
        #if ENABLE_NOTIFICATIONS
        state.permissionsMap.removeAll()
        #endif
    }

    @cxx
    @implementation
    func show(
        _ notification: WebCore.NotificationData,
        _ resources: WebKit.NetworkNotificationManager.RefPtrNotificationResources,
        _ page: WebKit.WebPage?,
        _ callback: WebKit.VoidCallbackArgument
    ) -> Bool {
        #if ENABLE_NOTIFICATIONS
        let notificationID = notification.notificationID
        WebKit.LogChannel.Notifications().debugLog
            .log(
                "WebProcess \(getpid()) going to show notification \(notificationID.toString().description)"
            )

        assert(WTF.RunLoop.isMain())
        if !Self.pageNotificationsEnabled(page) {
            var handler = callback.take()
            handler()
            return false
        }

        let target = Self.notificationTarget(for: page?.identifier())
        guard
            Messages.NotificationManagerMessageHandler.sendWithAsyncReplyShowNotification(
                target.connection,
                target.destinationID,
                notification,
                resources.get(),
                callback.take()
            )
        else {
            return false
        }

        if !notification.isPersistent() {
            let key = NotificationUUIDKey(notificationID)
            assert(state.nonPersistentNotificationsContexts[key] == nil)
            guard let contextIdentifier = Optional(fromCxx: notification.contextIdentifier) else {
                fatalError("Non-persistent notification missing contextIdentifier")
            }
            state.nonPersistentNotificationsContexts[key] = contextIdentifier
        }
        return true
        #else
        return false
        #endif
    }

    @cxx
    @implementation
    func cancel(
        _ notification: WebCore.NotificationData,
        _ page: WebKit.WebPage?
    ) {
        assert(WTF.RunLoop.isMain())

        #if ENABLE_NOTIFICATIONS
        let identifier = notification.notificationID
        assert(
            notification.isPersistent()
                || state.nonPersistentNotificationsContexts[NotificationUUIDKey(identifier)] != nil
        )

        let origin = Self.originFromURLString(notification.originString)
        let target = Self.notificationTarget(for: page?.identifier())
        Messages.NotificationManagerMessageHandler.sendCancelNotification(target.connection, target.destinationID, origin, identifier)
        #endif
    }

    @cxx
    @implementation
    func requestPermission(
        _ origin: WebCore.SecurityOriginData,
        _ page: WebKit.WebPage?,
        _ callback: WebKit.BoolCallbackArgument
    ) {
        assert(WTF.RunLoop.isMain())

        #if ENABLE_NOTIFICATIONS
        let target = Self.notificationTarget(for: page?.identifier())
        _ = Messages.NotificationManagerMessageHandler.sendWithAsyncReplyRequestPermission(
            target.connection,
            target.destinationID,
            origin,
            callback.take()
        )
        #else
        var handler = callback.take()
        handler(false)
        #endif
    }

    @cxx
    @implementation
    func didDestroyNotification(
        _ notification: WebCore.NotificationData,
        _ page: WebKit.WebPage?
    ) {
        assert(WTF.RunLoop.isMain())

        #if ENABLE_NOTIFICATIONS
        let identifier = notification.notificationID
        if !notification.isPersistent() {
            state.nonPersistentNotificationsContexts.removeValue(forKey: NotificationUUIDKey(identifier))
        }

        let target = Self.notificationTarget(for: page?.identifier())
        NotificationManagerMessageHandlerMessages.didDestroyNotification(
            on: target.connection,
            to: target.destinationID,
            notificationID: UUIDHalves(identifier)
        )
        #endif
    }

    @MainActor
    func didShowNotification(connection: IPC.Connection, notificationID: UUIDHalves) {
        assert(WTF.RunLoop.isMain())
        guard let uuid = notificationID.uuid else {
            return
        }

        WebKit.LogChannel.Notifications().debugLog
            .log(
                "WebProcess \(getpid()) DID SHOW notification \(uuid.toString().description)"
            )

        #if ENABLE_NOTIFICATIONS
        guard let contextIdentifier = state.nonPersistentNotificationsContexts[NotificationUUIDKey(uuid)] else {
            return
        }

        Self.dispatchNotificationEvent(contextIdentifier, uuid, .Show)
        #endif
    }

    @MainActor
    func didClickNotification(connection: IPC.Connection, notificationID: UUIDHalves) {
        assert(WTF.RunLoop.isMain())
        guard let uuid = notificationID.uuid else {
            return
        }

        WebKit.LogChannel.Notifications().debugLog
            .log(
                "WebProcess \(getpid()) DID CLICK notification \(uuid.toString().description)"
            )

        #if ENABLE_NOTIFICATIONS
        guard let contextIdentifier = state.nonPersistentNotificationsContexts[NotificationUUIDKey(uuid)] else {
            return
        }

        WebKit.LogChannel.Notifications().debugLog
            .log(
                "WebProcess \(getpid()) handling click event for notification \(uuid.toString().description)"
            )

        Self.dispatchNotificationEvent(contextIdentifier, uuid, .Click)
        #endif
    }

    @MainActor
    func didCloseNotifications(connection: IPC.Connection, notificationIDs: [UUIDHalves]) {
        assert(WTF.RunLoop.isMain())

        #if ENABLE_NOTIFICATIONS
        let state = self.state
        for notificationID in notificationIDs {
            guard let uuid = notificationID.uuid,
                let contextIdentifier = state.nonPersistentNotificationsContexts[NotificationUUIDKey(uuid)]
            else {
                continue
            }

            Self.dispatchNotificationEvent(contextIdentifier, uuid, .Close)
        }
        #endif
    }
}

// MARK: - NotificationPermissionRequestManager

#if ENABLE_NOTIFICATIONS
private final class NotificationPermissionReply {
    private var handler: WebKit.NotificationPermissionRequestManager.PermissionHandler?

    init(_ handler: consuming WebKit.NotificationPermissionRequestManager.PermissionHandler) {
        self.handler = Optional(consume handler)
    }

    func complete(_ permission: WebCore.NotificationPermission) {
        guard var handler = handler.take() else {
            return
        }
        handler(permission)
    }
}
#endif

private final class NotificationPermissionRequestManagerState {
    #if ENABLE_NOTIFICATIONS
    var requestsPerOrigin: [SecurityOriginKey: [NotificationPermissionReply]] = [:]
    #endif
}

@MainActor
private let notificationPermissionRequestManagerStates = MainActorStateTable { NotificationPermissionRequestManagerState() }

@MainActor
extension WebKit.NotificationPermissionRequestManager {
    private var state: NotificationPermissionRequestManagerState {
        notificationPermissionRequestManagerStates.withState(for: swiftKey()) { $0 }
    }

    @cxx
    @implementation
    func destroyState() {
        #if ENABLE_NOTIFICATIONS
        let pendingRequests = state.requestsPerOrigin
        state.requestsPerOrigin.removeAll()
        #endif
        notificationPermissionRequestManagerStates.remove(for: swiftKey())
        #if ENABLE_NOTIFICATIONS
        for handlers in pendingRequests.values {
            for handler in handlers {
                handler.complete(.Denied)
            }
        }
        #endif
    }

    #if ENABLE_NOTIFICATIONS
    @cxx
    @implementation
    func startRequest(
        _ securityOrigin: WebCore.SecurityOriginData,
        _ permissionHandler: PermissionHandlerArgument
    ) {
        let key = SecurityOriginKey(securityOrigin)
        let reply = NotificationPermissionReply(permissionHandler.take())
        let isNewEntry = state.requestsPerOrigin[key] == nil
        state.requestsPerOrigin[key, default: []].append(reply)
        guard isNewEntry else {
            return
        }

        guard let pageID = Optional(fromCxx: m_pageIdentifier) else {
            return
        }

        let originString = securityOrigin.toString()
        if let parentConnection = WebKit.WebProcess.singleton().parentProcessConnection() {
            Self.sendRequestNotificationPermission(
                parentConnection,
                pageID.toUInt64(),
                originString,
                consuming: WTF.BoolCompletionHandler { [self] allowed in
                    WebKit.WebNotificationManager.singletonRef().get()
                        .didUpdateNotificationDecision(
                            originString,
                            allowed
                        )

                    let handlers = self.state.requestsPerOrigin.removeValue(forKey: key) ?? []
                    let permission: WebCore.NotificationPermission = allowed ? .Granted : .Denied
                    for handler in handlers {
                        handler.complete(permission)
                    }
                }
            )
        }
    }
    #endif

    @cxx
    @implementation
    func setPermissionLevelForTesting(_ originString: WTF.String, _ allowed: Bool) {
        #if ENABLE_NOTIFICATIONS
        WebKit.WebNotificationManager.singletonRef().get().didUpdateNotificationDecision(originString, allowed)
        #endif
    }

    @cxx
    @implementation
    func removeAllPermissionsForTesting() {
        #if ENABLE_NOTIFICATIONS
        WebKit.WebNotificationManager.singletonRef().get().removeAllPermissionsForTesting()
        #endif
    }
}
