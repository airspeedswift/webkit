/*
 * Copyright (C) 2021-2025 Apple Inc. All rights reserved.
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

#include "Connection.h"
#include "Download.h"
#include "FormDataReference.h"
#include "NetworkDataTask.h"
#include "NetworkProcess.h"
#include "ServiceWorkerDownloadTaskMessages.h"
#include "WebErrors.h"
#include <WebCore/FetchIdentifier.h>
#include <wtf/CompletionHandler.h>
#include <wtf/FileHandle.h>
#include <wtf/FunctionDispatcher.h>
#include <wtf/NeverDestroyed.h>
#include <wtf/RunLoop.h>
#include <wtf/TZoneMallocInlines.h> // NOLINT
#include <wtf/WorkQueue.h>

namespace IPC {
class FormDataReference;
class SharedBufferReference;
}

namespace WebKit {

class NetworkLoad;
class NetworkProcess;
class SandboxExtension;
class WebSWServerToContextConnection;

class SWIFT_PRIVATE_FILEID("WebKit/ServiceWorkerFetchTask.swift") ServiceWorkerDownloadTask : public NetworkDataTask, private FunctionDispatcher, private IPC::MessageReceiver {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(ServiceWorkerDownloadTask);
public:
    template<typename Connection = WebSWServerToContextConnection>
    static Ref<ServiceWorkerDownloadTask> create(NetworkSession& session, NetworkDataTaskClient& client, Connection& connection, WebCore::ServiceWorkerIdentifier serviceWorkerIdentifier, WebCore::SWServerConnectionIdentifier serverConnectionIdentifier, WebCore::FetchIdentifier fetchIdentifier, const WebCore::ResourceRequest& request, const WebCore::ResourceResponse& response, DownloadID downloadID)
    {
        Ref task = adoptRef(*new ServiceWorkerDownloadTask(session, client, connection, serviceWorkerIdentifier, serverConnectionIdentifier, fetchIdentifier, request, response, downloadID));
        task->startListeningForIPC();
        return task;
    }
    ~ServiceWorkerDownloadTask() { ASSERT(!m_serviceWorkerConnection); }

    SWIFT_UNSAFE void ref() const final { NetworkDataTask::ref(); }
    SWIFT_UNSAFE void deref() const final { NetworkDataTask::deref(); }

    WebCore::FetchIdentifier fetchIdentifier() const { return m_fetchIdentifier; }
    ThreadSafeWeakPtr<ServiceWorkerDownloadTask> weakPtrForSwift() { return *this; }
    void contextClosed() { cancel(); }
    void start();
    void stop() { cancel(); }

    NODELETE std::optional<SharedPreferencesForWebProcess> sharedPreferencesForWebProcess(const IPC::Connection&) const { return m_sharedPreferences; }

private:
    template<typename Connection>
    ServiceWorkerDownloadTask(NetworkSession& session, NetworkDataTaskClient& client, Connection& serviceWorkerConnection, WebCore::ServiceWorkerIdentifier serviceWorkerIdentifier, WebCore::SWServerConnectionIdentifier serverConnectionIdentifier, WebCore::FetchIdentifier fetchIdentifier, const WebCore::ResourceRequest& request, const WebCore::ResourceResponse& response, DownloadID downloadID)
        : NetworkDataTask(session, client, request, WebCore::StoredCredentialsPolicy::DoNotUse, false, false, false)
        , m_serviceWorkerConnection(serviceWorkerConnection)
        , m_serviceWorkerIdentifier(serviceWorkerIdentifier)
        , m_serverConnectionIdentifier(serverConnectionIdentifier)
        , m_fetchIdentifier(fetchIdentifier)
        , m_downloadID(downloadID)
        , m_sharedPreferences(serviceWorkerConnection.sharedPreferencesForWebProcess())
    {
        if (auto expectedContentLength = response.expectedContentLength(); expectedContentLength != -1)
            m_expectedContentLength = expectedContentLength;
        serviceWorkerConnection.registerDownload(*this);
    }

    static WorkQueue& downloadTaskQueue()
    {
        static NeverDestroyed<Ref<WorkQueue>> queue(WorkQueue::create("Shared ServiceWorkerDownloadTask Queue"_s));
        return queue.get();
    }

    void startListeningForIPC();

    // IPC Message
    void didReceiveData(IPC::SharedBufferReference);
    void didReceiveFormData(IPC::FormDataReference);
    void didFinish();
    void didFail(WebCore::ResourceError);

    // IPC::MessageReceiver (key function for -fno-rtti vtable emission in C++).
    void didReceiveMessage(IPC::Connection&, IPC::Decoder&) final;

    // NetworkDataTask
    void cancel() final;
    void resume() final;
    void invalidateAndCancel() final { cancel(); }
    State state() const final { return m_state; }
    void setPendingDownloadLocation(const String& filename, SandboxExtension::Handle&& sandboxExtensionHandle, bool allowOverwrite) final
    {
        if (networkSession()) {
            NetworkDataTask::setPendingDownloadLocation(filename, { }, allowOverwrite);
            ASSERT(!m_sandboxExtension);
            m_sandboxExtension = SandboxExtension::create(WTF::move(sandboxExtensionHandle));
            if (RefPtr sandboxExtension = m_sandboxExtension)
                sandboxExtension->consume();
        }
        swiftSetPendingDownloadLocation(filename, allowOverwrite);
    }

    // FunctionDispatcher
    void dispatch(Function<void()>&& function) final
    {
        downloadTaskQueue().dispatch([protectedThis = Ref { *this }, function = WTF::move(function)] { function(); });
    }

    void swiftSetPendingDownloadLocation(String, bool allowOverwrite);
    void close();
    void notifyClientDidCompleteWithError(const WebCore::ResourceError& error)
    {
        if (auto* client = m_client.get())
            client->didCompleteWithError(error);
    }
    void createAndRegisterDownload(NetworkSession& session)
    {
        auto& manager = NetworkProcess::singleton().downloadManager();
        Ref download = Download::create(manager, m_downloadID, *this, session);
        manager.dataTaskBecameDownloadTask(m_downloadID, download.copyRef());
        download->didCreateDestination(m_pendingDownloadLocation);
    }
    static Download* downloadForID(DownloadID downloadID) { return NetworkProcess::singleton().downloadManager().download(downloadID); }
    static void failDownload(Download& download, const WebCore::ResourceError& error) { download.didFail(error, { }); }
    WebCore::ResourceError cancelledErrorForFirstRequest() const { return cancelledError(firstRequest()); }
    std::optional<uint64_t> writeToDownloadFile(const WebCore::SharedBuffer& buffer)
    {
        return m_downloadFile.write(buffer.span());
    }

    void dispatchTask(bool toMainRunLoop, CompletionHandler<void()> task)
    {
        auto work = [protectedThis = Ref { *this }, impl = std::unique_ptr<CompletionHandler<void()>::Impl>(task.leak())] { impl ? impl->call() : void(); };
        toMainRunLoop ? callOnMainRunLoop(WTF::move(work)) : downloadTaskQueue().dispatch(WTF::move(work));
    }
    void setMessageReceiver(IPC::Connection& connection, bool add)
    {
        if (add)
            connection.addMessageReceiver(*this, *this, Messages::ServiceWorkerDownloadTask::messageReceiverName(), fetchIdentifier().toUInt64());
        else
            connection.removeMessageReceiver(Messages::ServiceWorkerDownloadTask::messageReceiverName(), fetchIdentifier().toUInt64());
    }
    void finishDownloadWithSandboxExtension(Download* download)
    {
#if !HAVE(MODERN_DOWNLOADPROGRESS)
        if (RefPtr sandboxExtension = std::exchange(m_sandboxExtension, nullptr))
            sandboxExtension->revoke();
#endif
        if (download) {
#if HAVE(MODERN_DOWNLOADPROGRESS)
            if (RefPtr sandboxExtension = std::exchange(m_sandboxExtension, nullptr))
                download->setSandboxExtension(WTF::move(sandboxExtension));
#endif
            download->didFinish();
        }
    }

    WeakPtr<WebSWServerToContextConnection> m_serviceWorkerConnection;
    WebCore::ServiceWorkerIdentifier m_serviceWorkerIdentifier;
    WebCore::SWServerConnectionIdentifier m_serverConnectionIdentifier;
    WebCore::FetchIdentifier m_fetchIdentifier;
    DownloadID m_downloadID;
    RefPtr<SandboxExtension> m_sandboxExtension;
    FileSystem::FileHandle m_downloadFile;
    uint64_t m_downloadBytesWritten { 0 };
    std::optional<uint64_t> m_expectedContentLength;
    State m_state { State::Suspended };
    std::optional<SharedPreferencesForWebProcess> m_sharedPreferences;
};

}
