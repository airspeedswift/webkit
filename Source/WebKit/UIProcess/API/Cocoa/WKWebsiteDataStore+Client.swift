// Copyright (C) 2014-2019 Apple Inc. All rights reserved.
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

import Foundation
import WebKit_Internal
import wtf

// The bodies of the C++ WebsiteDataStoreClientCocoa's members (WebsiteDataStoreClientCocoa.h): each override there is one
// call into this file, which messages the delegate through the client's WKWebsiteDataStoreClientHolder.
//
// As in the holder, every member is nonisolated and runs on its C++ caller's thread.

// FIXME: The importer reads the header's forward-declared holder class as a type of its own, not this module's class.
private nonisolated func clientHolder(_ holder: CFTypeRef?) -> WKWebsiteDataStoreClientHolder? {
    holder as? WKWebsiteDataStoreClientHolder
}

extension WebKit.WebsiteDataStoreClientCocoa {
    @cxx
    @implementation
    static func memoryFootprintExceeded(
        _ holder: CFTypeRef!,
        _ footprint: Int,
        _ domain: WTF.String,
        _ pageCount: UInt32,
        _ processLifetime: Double,
        _ inForeground: Bool,
        _ wasPrivateRelayed: Bool,
        _ canSuspend: Bool
    ) {
        clientHolder(holder)?
            .didExceedMemoryFootprintThreshold(
                domain: stringKeepingUnpairedSurrogates(domain),
                footprint: footprint,
                pageCount: Int(pageCount),
                processLifetime: processLifetime,
                inForeground: inForeground,
                wasPrivateRelayed: wasPrivateRelayed,
                canSuspend: canSuspend
            )
    }

    @cxx
    @implementation
    static func serviceWorkerConsoleMessageReported(_ holder: CFTypeRef!, _ message: WTF.String) {
        clientHolder(holder)?.reportServiceWorkerConsoleMessage(stringKeepingUnpairedSurrogates(message))
    }

    @cxx
    @implementation
    static func backgroundFetchChanged(_ holder: CFTypeRef!, _ identifier: WTF.String, _ change: WebKit.BackgroundFetchChange) {
        let wkChange: WKBackgroundFetchChange =
            switch change {
            case .Addition: .addition
            case .Removal: .removal
            case .Update: .update
            @unknown default: .update
            }
        clientHolder(holder)?.notifyBackgroundFetchChange(identifier: stringKeepingUnpairedSurrogates(identifier), change: wkChange)
    }

    @cxx
    @implementation
    static func dataEvictedForDomains(_ holder: CFTypeRef!, _ domains: WebKit.RegistrableDomainVector) {
        // FIXME: Map the domains when WTF::Vector imports as a Swift collection (it has no CxxRandomAccessCollection conformance).
        var names: [String] = []
        for index in 0..<domains.size() {
            names.append(stringKeepingUnpairedSurrogates(WebKit.WebsiteDataStoreClientCocoa.domainString(domains[index])))
        }
        clientHolder(holder)?.didEvictDataForDomains(names)
    }

    @cxx
    @implementation
    static func notificationActionURLNavigated(_ holder: CFTypeRef!, _ url: WTF.URL) {
        clientHolder(holder)?.navigateToNotificationActionURL(url.createNSURL().get() as Foundation.URL?)
    }

    @cxx
    @implementation
    static func privateTokenUsageAllowedForTesting(_ holder: CFTypeRef!, _ wasAllowed: Bool, _ resourceURL: WTF.URL) {
        clientHolder(holder)?
            .didAllowPrivateTokenUsageByThirdPartyForTesting(wasAllowed, resourceURL: resourceURL.createNSURL().get() as Foundation.URL?)
    }

    @cxx
    @implementation
    static func delegateGetsDisplayedNotifications(_ holder: CFTypeRef!) -> Bool {
        clientHolder(holder)?.hasGetDisplayedNotifications ?? false
    }

    @cxx
    @implementation
    static func appBadgeUpdated(_ holder: CFTypeRef!, _ origin: WebCore.SecurityOriginData, _ hasBadge: Bool, _ badge: UInt64) {
        clientHolder(holder)?
            .workerUpdatedAppBadge(
                origin: wrapperOf(API.SecurityOrigin.create(origin).get()),
                badge: hasBadge ? NSNumber(value: badge) : nil
            )
    }

    @cxx
    @implementation
    static func storageSpaceRequested(
        _ holder: CFTypeRef!,
        _ topOrigin: WTF.URL,
        _ frameOrigin: WTF.URL,
        _ quota: UInt64,
        _ currentSize: UInt64,
        _ spaceRequired: UInt64,
        _ completionHandler: StorageSpaceHandlerArgument
    ) {
        let reply = StorageSpaceReply(completionHandler.take())
        guard let clientHolder = clientHolder(holder) else {
            reply.complete(nil)
            return
        }
        clientHolder.requestStorageSpace(
            topOrigin: topOrigin.createNSURL().get() as Foundation.URL?,
            frameOrigin: frameOrigin.createNSURL().get() as Foundation.URL?,
            quota: Int(truncatingIfNeeded: quota),
            currentSize: Int(truncatingIfNeeded: currentSize),
            spaceRequired: Int(truncatingIfNeeded: spaceRequired),
            duplicateCallRaises: duplicateCallRaises()
        ) { quota, answered in
            reply.complete(answered ? quota : nil)
        }
    }

    @cxx
    @implementation
    static func backgroundFetchPermissionRequested(
        _ holder: CFTypeRef!,
        _ topOrigin: WTF.URL,
        _ frameOrigin: WTF.URL,
        _ completionHandler: BoolHandlerArgument
    ) {
        let reply = BackgroundFetchPermissionReply(completionHandler.take())
        guard let clientHolder = clientHolder(holder) else {
            reply.complete(false)
            return
        }
        clientHolder.requestBackgroundFetchPermission(
            topOrigin: topOrigin.createNSURL().get() as Foundation.URL?,
            frameOrigin: frameOrigin.createNSURL().get() as Foundation.URL?,
            duplicateCallRaises: duplicateCallRaises()
        ) { isGranted in
            reply.complete(isGranted)
        }
    }

    @cxx
    @implementation
    static func delegateNotificationPermissions(_ holder: CFTypeRef!) -> NotificationPermissionMap {
        var result = NotificationPermissionMap()
        guard let permissions = clientHolder(holder)?.notificationPermissions() else {
            return result
        }
        for (key, value) in permissions {
            let originString = originStringForURLString(WTF.String(key as NSString?))
            if originString.isEmpty() {
                WebKit.LogChannel.Push().releaseLog
                    .log(
                        "[WKWebsiteDataStoreDelegate notificationPermissionsForWebsiteDataStore:] returned a URL string that could not be parsed into a security origin. Skipping."
                    )
                continue
            }
            setNotificationPermission(&result, originString, value.boolValue)
        }
        return result
    }

    @cxx
    @implementation
    static func notificationShown(_ holder: CFTypeRef!, _ notification: CFTypeRef!) -> Bool {
        guard let notification = notification as? _WKNotificationData else {
            return false
        }
        return clientHolder(holder)?.showNotification(notification) ?? false
    }

    @cxx
    @implementation
    static func authenticationChallengeReceived(
        _ holder: CFTypeRef!,
        _ challenge: WebKit.AuthenticationChallengeProxy,
        _ completionBox: AuthenticationChallengeHandlerBox
    ) {
        let completionHandler: @Sendable (WebKit.AuthenticationChallengeDisposition, URLCredential?) -> Void = { disposition, credential in
            let coreCredential = WebCore.Credential(credential)
            unsafe completionBox(disposition, coreCredential) // U5(the delegate's thread): the delegate's block runs there
        }
        guard let clientHolder = clientHolder(holder), let nsChallenge = challenge.wrapper() as? URLAuthenticationChallenge,
            clientHolder.didReceiveAuthenticationChallenge(
                nsChallenge,
                duplicateCallRaises: duplicateCallRaises(),
                { disposition, credential in
                    completionHandler(authenticationChallengeDisposition(disposition), credential)
                }
            )
        else {
            completionHandler(.PerformDefaultHandling, nil)
            return
        }
    }

    @cxx
    @implementation
    static func masterKeyRequested(_ holder: CFTypeRef!, _ completionBox: MasterKeyHandlerBox) {
        let completionHandler: @Sendable (Data?) -> Void = { result in
            let key = result.map { OptionalMasterKey(WTF.makeVector($0 as NSData)) } ?? OptionalMasterKey()
            unsafe completionBox(key) // U5(the delegate's thread): the delegate's block runs there
        }
        guard let clientHolder = clientHolder(holder),
            clientHolder.webCryptoMasterKey(duplicateCallRaises: duplicateCallRaises(), completionHandler)
        else {
            completionHandler(nil)
            return
        }
    }

    @cxx
    @implementation
    static func displayedNotificationsRequested(
        _ holder: CFTypeRef!,
        _ origin: WebCore.SecurityOriginData,
        _ completionBox: NotificationDataVectorHandlerBox
    ) {
        let completionHandler: @Sendable ([[AnyHashable: Any]]) -> Void = { notifications in
            var notificationDatas = NotificationDataVector()
            for notificationDictionary in notifications {
                guard let notification = Optional(fromCxx: WebCore.NotificationData.fromDictionary(notificationDictionary)) else {
                    fatalError("getDisplayedNotificationsForWorkerOrigin: Invalid notification dictionary passed back to WebKit")
                }
                notificationDatas.append(consuming: notification)
            }
            unsafe completionBox(notificationDatas) // U5(the delegate's thread): the delegate's block runs there
        }
        guard let clientHolder = clientHolder(holder),
            clientHolder.getDisplayedNotifications(origin: wrapperOf(API.SecurityOrigin.create(origin).get()), completionHandler)
        else {
            completionHandler([])
            return
        }
    }

    @cxx
    @implementation
    static func openWindowRequested(
        _ holder: CFTypeRef!,
        _ url: WTF.URL,
        _ origin: WebCore.SecurityOriginData,
        _ completionBox: WebPageProxyHandlerBox
    ) {
        let completionHandler: @Sendable (WKWebView?) -> Void = { newWebView in
            // The page is main-thread state, and the callback that receives it reads it at once, so both run on the main
            // thread: a reply there is handled inline, and one from another thread is moved to it first.
            let reply: @MainActor @Sendable () -> Void = {
                unsafe completionBox(newWebView?._protectedPage().get()) // U5(main thread): the reply is run only there
            }
            guard Thread.isMainThread else {
                DispatchQueue.main.async { MainActor.assumeIsolated(reply) }
                return
            }
            MainActor.assumeIsolated(reply)
        }
        guard let clientHolder = clientHolder(holder),
            clientHolder.openWindow(
                url.createNSURL().get() as Foundation.URL?,
                fromServiceWorkerOrigin: wrapperOf(API.SecurityOrigin.create(origin).get()),
                duplicateCallRaises: duplicateCallRaises(),
                completionHandler
            )
        else {
            completionHandler(nil)
            return
        }
    }
}

// As CompletionHandlerCallChecker: a block called more than once raises only for clients linked on or after the behavior.
private nonisolated func duplicateCallRaises() -> Bool {
    WTF.linkedOnOrAfterSDKWithBehavior(WTF.SDKAlignedBehavior.ExceptionsForDuplicateCompletionHandlerCalls)
}

// FIXME: Call WebKit::toAuthenticationChallengeDisposition (AuthenticationChallengeDispositionCocoa.mm) when Swift can.
// The delegate's block raises for any other disposition before it calls this.
private nonisolated func authenticationChallengeDisposition(
    _ disposition: URLSession.AuthChallengeDisposition
) -> WebKit.AuthenticationChallengeDisposition {
    switch disposition {
    case .useCredential: .UseCredential
    case .performDefaultHandling: .PerformDefaultHandling
    case .cancelAuthenticationChallenge: .Cancel
    case .rejectProtectionSpace: .RejectProtectionSpaceAndContinue
    @unknown default: preconditionFailure("Invalid NSURLSessionAuthChallengeDisposition (\(disposition.rawValue))")
    }
}

// A wrapper of another class is a bug that stops the process, as checked_objc_cast does.
private nonisolated func wrapperOf(_ origin: API.SecurityOrigin) -> WKSecurityOrigin {
    guard let wrapper = origin.wrapper() as? WKSecurityOrigin else {
        preconditionFailure("The security origin's wrapper is not a WKSecurityOrigin")
    }
    return wrapper
}

// The handler is completed once, from the delegate's block on the thread the delegate calls it, or here when there is no holder.
private final class StorageSpaceReply {
    private var completionHandler: WebKit.WebsiteDataStoreClientCocoa.StorageSpaceHandler?

    init(_ completionHandler: consuming WebKit.WebsiteDataStoreClientCocoa.StorageSpaceHandler) {
        self.completionHandler = Optional(consume completionHandler)
    }

    func complete(_ quota: UInt64?) {
        guard var completionHandler = completionHandler.take() else {
            return
        }
        completionHandler(quota.map { WebKit.OptionalUInt64($0) } ?? WebKit.OptionalUInt64())
    }
}

private final class BackgroundFetchPermissionReply {
    private var completionHandler: WTF.BoolCompletionHandler?

    init(_ completionHandler: consuming WTF.BoolCompletionHandler) {
        self.completionHandler = Optional(consume completionHandler)
    }

    func complete(_ isGranted: Bool) {
        guard var completionHandler = completionHandler.take() else {
            return
        }
        completionHandler(isGranted)
    }
}
