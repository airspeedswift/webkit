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

#if PLATFORM(COCOA)

#include "AuthenticationManager.h"
#include "DefaultWebBrowserChecks.h"
#include "Download.h"
#include "DownloadManager.h"
#include "NetworkDataTaskCocoa.h"
#include "NetworkProcess.h"
#include "NetworkRTCUtilitiesCocoa.h"
#include "NetworkSessionCocoa.h"
#include "NetworkTransportSession.h"
#include "NetworkTransportStream.h"
#include "PrivateRelayed.h"
#include "WebPrivacyHelpers.h"
#include "WebSocketTaskCocoa.h"
#include <WebCore/ClientOrigin.h>
#include <WebCore/FrameLoaderTypes.h>
#include <WebCore/HTTPStatusCodes.h>
#include <WebCore/NetworkLoadMetrics.h>
#include <WebCore/WebTransportHash.h>
#include <WebCore/WebTransportReceiveStreamStats.h>
#include <WebCore/WebTransportSendStreamStats.h>
#include <pal/spi/cf/CFNetworkSPI.h>
#include <wtf/BlockPtr.h>
#include <wtf/SystemTracing.h>
#include <wtf/ThreadSafeWeakPtr.h>

namespace WebKit {

// FIXME: Swift cannot name a template instantiation; remove these aliases when it can.
using NetworkDataTaskCocoaWeakPtr = ThreadSafeWeakPtr<NetworkDataTaskCocoa>;
using WebSocketTaskWeakPtr = ThreadSafeWeakPtr<WebSocketTask>;
using WebSocketTaskRefPtr = RefPtr<WebSocketTask>;
using AdvancedPrivacyProtectionsOptionSet = OptionSet<WebCore::AdvancedPrivacyProtections>;
using OptionalNavigatingToAppBoundDomain = std::optional<NavigatingToAppBoundDomain>;
using SecurityOriginDataVector = Vector<WebCore::SecurityOriginData>;
using StringVector = Vector<String>;
using WebTransportHashVector = Vector<WebCore::WebTransportHash>;
using StringPairVector = Vector<KeyValuePair<String, String>>;
using OptionalWebTransportStreamErrorCode = std::optional<WebCore::WebTransportStreamErrorCode>;

// FIXME: Swift cannot construct a ThreadSafeWeakPtr: its control block lookup does not instantiate.
inline WebSocketTaskWeakPtr webSocketTaskWeakPtr(WebSocketTask& task) { return ThreadSafeWeakPtr<WebSocketTask> { task }; }
inline NetworkDataTaskCocoaWeakPtr networkDataTaskCocoaWeakPtr(NetworkDataTaskCocoa& task) { return ThreadSafeWeakPtr<NetworkDataTaskCocoa> { task }; }

// Defined in NetworkSessionCocoa.mm, which moves the Objective-C task into the RetainPtr WebSocketTask takes.
RefPtr<WebSocketTask> networkSessionCocoaMakeWebSocketTask(NetworkSocketChannel&, WebPageProxyIdentifier, std::optional<WebCore::FrameIdentifier>, std::optional<WebCore::PageIdentifier>, const WebCore::ResourceRequest&, const WebCore::ClientOrigin&, NSURLSessionWebSocketTask *, WebCore::StoredCredentialsPolicy, WebCore::IsInitiatedByWorker);

// Sets the request's _allowOnlyPartitionedCookies under CFN_COOKIE_ACCEPTS_POLICY_PARTITION when the request responds to its setter; defined in NetworkSessionCocoa.mm.
// FIXME: Move into WebSocketTask.swift, which can test CFN_COOKIE_ACCEPTS_POLICY_PARTITION and sees the setter (CFNetworkSPI.h).
void networkSessionCocoaSetAllowOnlyPartitionedCookies(NSMutableURLRequest *, bool);

// FIXME: Swift cannot downcast a C++ reference type.
inline NetworkSessionCocoa* networkSessionCocoa(NetworkDataTaskCocoa& task) { return downcast<NetworkSessionCocoa>(task.networkSession()); }
// Main thread only, which Swift does not check. Do not send the result.
inline NetworkSessionCocoa* networkSessionCocoaForSessionID(PAL::SessionID sessionID) { return downcast<NetworkSessionCocoa>(NetworkProcess::singleton().networkSession(sessionID)); }
// FIXME: Swift does not import the members NetworkProcess inherits from AuxiliaryProcess. Main thread only.
inline IPC::Connection* networkProcessParentConnection() SWIFT_RETURNS_UNRETAINED { return NetworkProcess::singleton().parentProcessConnection(); }

// FIXME: Swift does not import a named member function that returns a reference.
inline Download* downloadFor(DownloadID downloadID) { return NetworkProcess::singleton().downloadManager().download(downloadID); }
// FIXME: Swift imports download.manager() only as an unsafe expression; this reads the session in C++.
inline NetworkSessionCocoa* networkSessionCocoaOfDownload(const Download& download) { return downcast<NetworkSessionCocoa>(protect(download.manager()->client())->networkSession(download.sessionID())); }

// FIXME: Swift does not import isParentProcessAFullWebBrowser(AuxiliaryProcess&): AuxiliaryProcess does not import.
inline bool isParentProcessAFullWebBrowserForNetworkProcess() { return isParentProcessAFullWebBrowser(NetworkProcess::singleton()); }

// FIXME: Swift cannot build a HashSet or the std::optional of one; this materializer (nullopt when hasDomains is false) goes when it can. Defined in NetworkProcessCocoa.mm.
SWIFT_MAIN_ACTOR void setHostedDomainsOfConnection(NetworkConnectionToWebProcess&, bool hasDomains, Vector<WebCore::RegistrableDomain>&&);

// What the session delegate's task callbacks (WKNetworkSessionDelegate+Task.swift) call, all on the main thread. The ones
// taking or returning an Objective-C object are defined in NetworkSessionCocoa.mm, since an inline function must not handle one.

// FIXME: Swift cannot assign through a member function that returns a reference: it writes the task's metrics as a copy.
inline void setNetworkLoadMetricsOfTask(NetworkDataTaskCocoa& task, WebCore::NetworkLoadMetrics&& metrics) { task.networkLoadMetrics() = WTF::move(metrics); }
// FIXME: With ENABLE_SWIFT_BASE_CLASS_ANNOTATIONS off, neither the members NetworkDataTaskCocoa inherits nor the RefCounted AdditionalNetworkLoadMetricsForWebInspector are imported.
inline void didReceiveInformationalResponseOfTask(NetworkDataTaskCocoa& task, WebCore::ResourceResponse&& response) { task.didReceiveInformationalResponse(WTF::move(response)); }
inline void setAdditionalNetworkLoadMetrics(WebCore::NetworkLoadMetrics& metrics, WebCore::NetworkLoadPriority priority, String remoteAddress, String connectionIdentifier, String tlsProtocol, String tlsCipher, WebCore::HTTPHeaderMap requestHeaders, uint64_t requestHeaderBytesSent, uint64_t responseHeaderBytesReceived, uint64_t requestBodyBytesSent, bool isProxyConnection)
{
    metrics.additionalNetworkLoadMetricsForWebInspector = WebCore::AdditionalNetworkLoadMetricsForWebInspector::create(WTF::move(priority), WTF::move(remoteAddress), WTF::move(connectionIdentifier), WTF::move(tlsProtocol), WTF::move(tlsCipher), WTF::move(requestHeaders), requestHeaderBytesSent, responseHeaderBytesReceived, requestBodyBytesSent, isProxyConnection);
}

#if defined(__OBJC__)
NS_HEADER_AUDIT_BEGIN(nullability, sendability)

bool isFailedUnreachablePrivacyStance(nw_connection_privacy_stance_t);
NSDictionary * _Nullable resolutionReportOfError(NSError *);

// NSObject * where Swift would bridge a Foundation value type (NSData to Data, NSURLRequest to URLRequest): the object stays what CFNetwork made.
void delegateDidReceiveData(NetworkDataTaskCocoa&, NSObject *data);
NSInputStream * _Nullable delegateHTTPBodyStream(NetworkDataTaskCocoa&);
// Swift imports downloadTaskWithResumeData: as taking and giving nonnull objects, which CFNetwork does not promise.
// The resume data is an NSData passed as an NSObject, so that Swift does not bridge it.
NSURLSessionDownloadTask * _Nullable downloadTaskWithResumeData(NSURLSession *, NSObject * _Nullable resumeData);
void delegateAdjustMIMEType(NetworkDataTaskCocoa&, NSURLResponse *, bool isNoSniff);
void delegateNeedsCompressionDictionary(NetworkDataTaskCocoa&, CFDataRef sha256, void (^)(CFDataRef _Nullable));
NSObject *requestAllowingOnlyPartitionedCookies(NSObject *request);
#if HAVE(WEBTRANSPORT)
// The server-trust block is an NSObject here because C++ cannot name a block type in a Swift function's signature.
void networkTransportSetVerifyBlock(sec_protocol_options_t, NSObject *verifyBlock);
#endif
void delegateWillPerformRedirection(NetworkDataTaskCocoa&, NSHTTPURLResponse *, NSObject *request, void (^)(NSObject * _Nullable, bool allowOnlyPartitionedCookies));
void delegateWillPerformRedirection(WebSocketTask&, NSHTTPURLResponse *, NSObject *request, void (^)(NSObject * _Nullable));
void delegateWillPerformSchemeUpgrade(NetworkDataTaskCocoa&, NSURLSessionTask *, NSObject *request, void (^)(NSObject * _Nullable));

// What WKURLSessionTaskDelegate.swift calls, on the main thread; defined in NetworkSessionCocoa.mm.
// FIXME: Swift cannot call a function-like macro, and WTF's signpost gate (SystemTracing.h) is one; remove when
// WTF gives it a function form. The delegate's signposts test it as the macros do.
inline bool wtfSignpostsEnabled() { return WTFSignpostsEnabled(); }
// FIXME: Emitted through the C++ macro, so the event keeps the macro's stored `%zu` format. The
// delegate is the signpost pointer.
void emitDataTaskReceivedBytesSignpost(NSObject *delegate, size_t);
// FIXME: A CompletionHandler made from a Swift closure takes one argument; remove when it takes two.
void sendDataTaskChallengeToUIProcess(IPC::Connection&, DataTaskIdentifier, NSURLAuthenticationChallenge *, void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential * _Nullable));

NS_HEADER_AUDIT_END(nullability, sendability)
#endif // defined(__OBJC__)

// The delegate's challenge, download and TLS callbacks.
//
// Everything below is main thread only: the delegate's callbacks run on the main queue,
// which Swift does not check. No declaration here returns a class that Swift implements.

// FIXME: Swift builds a CompletionHandler only from a closure of one argument; ChallengeCompletionHandler has two.
struct ChallengeResponse {
    AuthenticationChallengeDisposition disposition;
    WebCore::Credential credential;
};
using ChallengeResponseCompletionHandler = CompletionHandler<void(ChallengeResponse)>;
inline ChallengeCompletionHandler challengeCompletionHandler(ChallengeResponseCompletionHandler&& completionHandler)
{
    return [completionHandler = WTF::move(completionHandler)](AuthenticationChallengeDisposition disposition, const WebCore::Credential& credential) mutable {
        completionHandler({ disposition, credential });
    };
}

// FIXME: Swift imports a member function that returns a reference (task.partition()) as an unsafe pointer; these copy in C++.
inline URL urlFromString(const String& string) { return URL { string }; }
inline String partitionOfTask(NetworkDataTaskCocoa& task) { return task.partition(); }
// FIXME: With ENABLE_SWIFT_BASE_CLASS_ANNOTATIONS off, the members NetworkDataTaskCocoa inherits are not imported.
inline bool isTopLevelNavigationTask(const NetworkDataTaskCocoa& task) { return task.isTopLevelNavigation(); }
inline std::optional<DownloadID> pendingDownloadIDOfTask(const NetworkDataTaskCocoa& task) { return task.pendingDownloadID(); }
inline bool shouldCaptureExtraNetworkLoadMetricsOfTask(const NetworkDataTaskCocoa& task) { return task.shouldCaptureExtraNetworkLoadMetrics(); }
inline NetworkSession* networkSessionOfTask(NetworkDataTaskCocoa& task) { return task.networkSession(); }
inline bool isPasswordBased(const WebCore::AuthenticationChallenge& challenge) { return challenge.protectionSpace().isPasswordBased(); }
// The URL a 401 challenge's failure response has, or the empty URL.
inline URL urlToStoreCredentialFor(const WebCore::AuthenticationChallenge& challenge)
{
    if (challenge.failureResponse().httpStatusCode() == httpStatus401Unauthorized)
        return challenge.failureResponse().url();
    return { };
}
inline WebCore::Credential nonPersistentCredential(const WebCore::Credential& credential) { return { credential.user(), credential.password(), WebCore::CredentialPersistence::None }; }
// False if the session has no storage session.
inline bool storeCredential(PAL::SessionID sessionID, const String& partition, const WebCore::Credential& credential, const WebCore::AuthenticationChallenge& challenge, const URL& urlToStore)
{
    CheckedPtr storageSession = NetworkProcess::singleton().storageSession(sessionID);
    if (!storageSession)
        return false;
    storageSession->credentialStorage().set(partition, credential, challenge.protectionSpace(), urlToStore);
    return true;
}
// Retained once; Swift owns it.
inline CF_RETURNS_RETAINED CFDataRef sourceApplicationAuditDataForNetworkProcess() { return NetworkProcess::singleton().sourceApplicationAuditData().leakRef(); }

inline void didReceiveChallengeForWebSocketTask(PAL::SessionID sessionID, WebSocketTask& webSocketTask, const WebCore::AuthenticationChallenge& challenge, NegotiatedLegacyTLS negotiatedLegacyTLS, ChallengeResponseCompletionHandler&& completionHandler)
{
    protect(NetworkProcess::singleton().authenticationManager())->didReceiveAuthenticationChallenge(sessionID, webSocketTask.webPageProxyID(), !webSocketTask.topOrigin().isNull() ? &webSocketTask.topOrigin() : nullptr, challenge, negotiatedLegacyTLS, challengeCompletionHandler(WTF::move(completionHandler)));
}

// Hands the data task's download, made from the URL session's download task, to the download manager.
inline void dataTaskBecameDownloadTask(NetworkDataTaskCocoa& networkDataTask, DownloadID downloadID, NSURLSessionDownloadTask *downloadTask, NetworkSessionCocoa& session)
{
    CheckedRef downloadManager = protect(NetworkProcess::singleton())->downloadManager();
    Ref download = Download::create(downloadManager, downloadID, downloadTask, session, networkDataTask.suggestedFilename(), networkDataTask.advancedPrivacyProtections());
    networkDataTask.transferSandboxExtensionToDownload(download);
    ASSERT(FileSystem::fileExists(networkDataTask.pendingDownloadLocation()));
    download->didCreateDestination(networkDataTask.pendingDownloadLocation());
    downloadManager->dataTaskBecameDownloadTask(downloadID, WTF::move(download));
}

#if defined(__OBJC__)
NS_HEADER_AUDIT_BEGIN(nullability, sendability)

// Only Swift's importer instantiates the inline bodies in this block (TrustEvaluation, evaluateServerTrust, challengeOf),
// and it compiles them under ARC, where the .mm files are compiled without it. BlockPtr and RetainPtr
// compile to different bodies in the two modes, each pairing keeping one +1, so a copy shared between the modes would
// still be correct today, but nothing checks it. No .mm file may name any of them: a function handling these objects for
// a .mm goes out of line in NetworkSessionCocoa.mm (declared in this block, as delegateHTTPBodyStream is).
// What the server trust evaluation hands back: the challenge, its result and the data task kept alive until then.
struct TrustEvaluation {
    RetainPtr<NSURLAuthenticationChallenge> challenge;
    OSStatus trustResult;
    RefPtr<NetworkDataTaskCocoa> task;
};
using TrustEvaluationCompletionHandler = CompletionHandler<void(TrustEvaluation)>;

// The server trust block's own capture, kept in C++: a Swift closure that must be `@Sendable` cannot hold the data task, which is
// main thread only, and a task whose last reference is this block completes the challenge with PerformDefaultHandling,
// not a cancel. The block runs on the main queue, and so does the handler, which is made there.
inline void evaluateServerTrust(NSURLAuthenticationChallenge *challenge, NetworkDataTaskCocoa * _Nullable task, TrustEvaluationCompletionHandler&& completionHandler)
{
    auto decisionHandler = makeBlockPtr([completionHandler = WTF::move(completionHandler), task = RefPtr { task }](NSURLAuthenticationChallenge *challenge, OSStatus trustResult) mutable {
        completionHandler({ retainPtr(challenge), trustResult, WTF::move(task) });
    });
    [NSURLSession _strictTrustEvaluate:challenge queue:retainPtr([NSOperationQueue mainQueue].underlyingQueue).get() completionHandler:decisionHandler.get()];
}
inline NSURLAuthenticationChallenge *challengeOf(const TrustEvaluation& evaluation) { return evaluation.challenge.get(); }

NS_HEADER_AUDIT_END(nullability, sendability)
#endif // defined(__OBJC__)

} // namespace WebKit

#endif // PLATFORM(COCOA)
