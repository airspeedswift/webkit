/*
 * Copyright (C) 2010-2020 Apple Inc. All rights reserved.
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
#include "LLVMProfiling.h"
#include "MessageReceiverMap.h"
#include "MessageSender.h"
#include "SandboxExtension.h"
#include <JavaScriptCore/LLVMProfiling.h>
#include <WebCore/LLVMProfiling.h>
#include <WebCore/ProcessIdentifier.h>
#include <WebCore/UserActivity.h>
#include <wtf/AbstractRefCounted.h>
#include <wtf/HashMap.h>
#include <wtf/RefCountable.h>
#include <wtf/RunLoop.h>
#include <wtf/RuntimeApplicationChecks.h>
#include <wtf/Threading.h>
#include <wtf/text/StringHash.h>
#include <wtf/text/WTFString.h>

#if ENABLE(LOGD_BLOCKING_IN_WEBCONTENT)
#include "LogStreamIdentifier.h"
#endif

#if PLATFORM(COCOA)
#include <wtf/RetainPtr.h>
#include <wtf/cocoa/RuntimeApplicationChecksCocoa.h>
#endif

OBJC_CLASS NSDictionary;

namespace IPC {
class SharedBufferReference;
#if ENABLE(LOGD_BLOCKING_IN_WEBCONTENT)
class Semaphore;
struct StreamServerConnectionHandle;
#endif
}

namespace WebKit {

class SandboxInitializationParameters;
struct AuxiliaryProcessInitializationParameters;
struct AuxiliaryProcessCreationParameters;

// FIXME: (rdar://170854276) Swift cannot spell a C++ class template instantiation, so it names this MoveOnlyArgument through an alias.
using AuxiliaryProcessInitializationParametersArgument = WTF::MoveOnlyArgument<AuxiliaryProcessInitializationParameters>;

class SWIFT_SHARED_REFERENCE(.ref, .deref) SWIFT_RETURNED_AS_UNRETAINED_BY_DEFAULT SWIFT_PRIVATE_FILEID("WebKit/AuxiliaryProcess.swift") AuxiliaryProcess : public IPC::Connection::Client, public IPC::MessageSender {
    WTF_MAKE_NONCOPYABLE(AuxiliaryProcess);
    WTF_DEPRECATED_MAKE_FAST_ALLOCATED(AuxiliaryProcess);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(AuxiliaryProcess);
public:
    // FIXME: rdar://165684636 means we have to declare these at this level of the type hierarchy.
    SWIFT_UNSAFE void ref() const override = 0;
    SWIFT_UNSAFE void deref() const override = 0;

    void initialize(AuxiliaryProcessInitializationParametersArgument);

    // disable and enable termination of the process. when disableTermination is called, the
    // process won't terminate unless a corresponding enableTermination call is made.
    NODELETE void disableTermination();
    void enableTermination();

    void addMessageReceiver(IPC::ReceiverName, IPC::MessageReceiver&);
    void addMessageReceiver(IPC::ReceiverName, uint64_t destinationID, IPC::MessageReceiver&);
    void removeMessageReceiver(IPC::ReceiverName, uint64_t destinationID);
    void removeMessageReceiver(IPC::ReceiverName);
    void removeMessageReceiver(IPC::MessageReceiver&);
    
    void addMessageReceiver(IPC::ReceiverName messageReceiverName, const ObjectIdentifierGenericBase& destinationID, IPC::MessageReceiver& receiver)
    {
        addMessageReceiver(messageReceiverName, destinationID.toUInt64(), receiver);
    }
    
    void removeMessageReceiver(IPC::ReceiverName messageReceiverName, const ObjectIdentifierGenericBase& destinationID)
    {
        removeMessageReceiver(messageReceiverName, destinationID.toUInt64());
    }

    void mainThreadPing(CompletionHandler<void()>&&);
    void setProcessSuppressionEnabled(bool);
    void enableIPCSendOnCallingThread();

#if PLATFORM(COCOA)
    void setApplicationIsDaemon();
    void launchServicesCheckIn();
    void setQOS(int latencyQOS, int throughputQOS);
#endif

    static void applySandboxProfileForDaemon(const String& profilePath, const String& userDirectorySuffix);

    IPC::Connection* parentProcessConnection() const LIFETIME_BOUND_EXCEPT_IN_SWIFT { return m_connection.get(); }

    IPC::MessageReceiverMap& messageReceiverMap() LIFETIME_BOUND { return m_messageReceiverMap; }

#if PLATFORM(COCOA)
    static bool isSystemWebKit();
#endif
    
#if PLATFORM(COCOA)
    bool parentProcessHasEntitlement(ASCIILiteral entitlement);
#endif

#if ENABLE(CFPREFS_DIRECT_MODE)
    virtual void preferenceDidUpdate(const String& domain, const String& key, const std::optional<String>& encodedValue);
#endif
    static void setNotifyOptions();

protected:
    explicit AuxiliaryProcess();
    virtual ~AuxiliaryProcess();

    virtual void initializeProcess(const AuxiliaryProcessInitializationParameters&);
    virtual void initializeProcessName(const AuxiliaryProcessInitializationParameters&);
    virtual void initializeSandbox(const AuxiliaryProcessInitializationParameters&, SandboxInitializationParameters&);
    virtual void initializeConnection(IPC::Connection*);

    // Should match the QoS this process gives its main thread, so that the IPC receive queue is
    // not demoted below the thread it delivers messages to.
    virtual Thread::QOS connectionReceiveQueueQOS() const { return Thread::QOS::UserInitiated; }

#if ENABLE(LOGD_BLOCKING_IN_WEBCONTENT)
    void initializeLogForwarding(bool isDebugLoggingEnabled);
#if ENABLE(STREAMING_IPC_IN_LOG_FORWARDING)
    virtual void sendCreateLogStreamToParent(IPC::Connection&, IPC::StreamServerConnectionHandle&&, LogStreamIdentifier, CompletionHandler<void()>&&) { ASSERT_NOT_REACHED(); }
#else
    virtual void sendCreateLogStreamToParent(IPC::Connection&, LogStreamIdentifier, CompletionHandler<void()>&&) { ASSERT_NOT_REACHED(); }
#endif
#endif

    virtual bool shouldTerminate() = 0;
    virtual void terminate();

    virtual void stopRunLoop();
#if PLATFORM(GTK) || PLATFORM(WPE)
    // For AuxiliaryProcess.swift's didClose: there the name stopRunLoop finds the Swift @implementation, which does not
    // dispatch to the GLib processes' overrides.
    void dispatchStopRunLoop() { stopRunLoop(); }
#endif
    virtual bool filterUnhandledMessage(IPC::Connection&, IPC::Decoder&);

#if USE(OS_STATE)
    void registerWithStateDumper(ASCIILiteral title);
    virtual RetainPtr<NSDictionary> additionalStateForDiagnosticReport() const { return { }; }
#endif // USE(OS_STATE)

    void didReceiveMessage(IPC::Connection&, IPC::Decoder&) override;
    void didReceiveSyncMessage(IPC::Connection&, IPC::Decoder&, UniqueRef<IPC::Encoder>&) override;
    bool dispatchMessage(IPC::Connection&, IPC::Decoder&);
    bool dispatchSyncMessage(IPC::Connection&, IPC::Decoder&, UniqueRef<IPC::Encoder>&);

#if OS(LINUX) && !OS(ANDROID)
    void didReceiveMemoryPressureEvent(bool isCritical);
#endif

#if ENABLE(CFPREFS_DIRECT_MODE)
    static RetainPtr<id> decodePreferenceValue(const std::optional<String>& encodedValue);
    static void setPreferenceValue(const String& domain, const String& key, id value);
    virtual void handlePreferenceChange(const String& domain, const String& key, id value);
    virtual void dispatchSimulatedNotificationsForPreferenceChange(const String& key) { }
    virtual void accessibilitySettingsDidChange() { }
#endif

    void applyProcessCreationParameters(AuxiliaryProcessCreationParameters&&);

#if PLATFORM(MAC)
    static void openDirectoryCacheInvalidated(SandboxExtension::Handle&&);
#endif

    void grantAccessToContainerTempDirectory(const SandboxExtension::Handle&);
    void populateMobileGestaltCache(std::optional<SandboxExtension::Handle>&& mobileGestaltExtensionHandle);

#if HAVE(AUDIO_COMPONENT_SERVER_REGISTRATIONS)
    void consumeAudioComponentRegistrations(const IPC::SharedBufferReference&);
#endif

    // IPC::Connection::Client.
    void didClose(IPC::Connection&) override;

#if PLATFORM(COCOA)
    void increaseFileDescriptorLimit();
    static const WTF::String& increaseContrastPreferenceKey();
#endif

private:
#if ENABLE(CFPREFS_DIRECT_MODE)
    void handleAXPreferenceChange(const String& domain, const String& key, id value);
#endif

    virtual bool shouldOverrideQuarantine() { return true; }

    // IPC::MessageSender
    IPC::Connection* messageSenderConnection() const override;
    uint64_t messageSenderDestinationID() const override;

    // IPC::Connection::Client.
    void didReceiveInvalidMessage(IPC::Connection&, IPC::MessageName, const Vector<uint32_t>& indicesOfObjectsFailingDecoding) final;

    void shutDown();
    // FIXME: Move to Swift when it can set m_connection, a const member that lazyInitialize() sets once; no radar tracks
    // that yet.
    void openClientConnection(AuxiliaryProcessInitializationParameters&);
    // FIXME: Move to Swift when its #if can read LOG_DISABLED and RELEASE_LOG_DISABLED, which guard the body; no radar
    // tracks that yet.
    static void initializeProcessLogChannels();
    // FIXME: Move to Swift when it imports SandboxInitializationParameters, which is neither copyable nor movable, as a
    // local; no radar tracks that yet.
    void initializeSandbox(const AuxiliaryProcessInitializationParameters&);

#if PLATFORM(MAC)
    static void disableDowngradeToLayoutManager();
#endif
    void platformInitialize(const AuxiliaryProcessInitializationParameters&);
    void platformStopRunLoop();

    // A termination counter; when the counter reaches zero, the process will be terminated.
    unsigned m_terminationCounter;

    bool m_isInShutDown { false };

    // FIXME: Remove SWIFT_UNSAFE from m_connection below when Swift refuses to assign it in an extension in the type's own file.
    SWIFT_UNSAFE const RefPtr<IPC::Connection> m_connection;
    IPC::MessageReceiverMap m_messageReceiverMap;

    UserActivity m_processSuppressionDisabled;
};

// Unsafe in Swift on every platform, since on Cocoa its connection identifier holds a Mach port and an XPC connection,
// so that AuxiliaryProcess.swift's initialize reads it the same way everywhere.
struct SWIFT_UNSAFE AuxiliaryProcessInitializationParameters {
    String uiProcessName;
    String clientIdentifier;
    String clientBundleIdentifier;
    std::optional<WebCore::ProcessIdentifier> processIdentifier;
    IPC::Connection::Identifier connectionIdentifier;
    HashMap<String, String> extraInitializationData;
    WTF::AuxiliaryProcessType processType;
};

// The identifier an optional that must hold one holds, for Swift. Swift's own way to read a std::optional,
// CxxOptional's value, fails for this type with the MSVC STL: there std::optional's operator* is a member of a base
// class, which Swift calls through a thunk it synthesizes, and WebKit's Swift cannot read the copy of that conformance
// that WebCore's Swift module holds ("broken by a context change").
inline WebCore::ProcessIdentifier processIdentifierValue(const std::optional<WebCore::ProcessIdentifier>& identifier)
{
    RELEASE_ASSERT(identifier);
    return *identifier;
}

#if PLATFORM(MAC) || PLATFORM(MACCATALYST)
// Where a valid cached sandbox's builtin and data are in its file. The sandbox SPI's profile struct holds raw pointers, which Swift cannot make safely.
struct CachedSandboxProfileLocation {
    size_t builtinOffset { 0 };
    size_t builtinSize { 0 };
    size_t dataOffset { 0 };
    size_t dataSize { 0 };
    bool haveBuiltin { false };
};
using OptionalCachedSandboxProfileLocation = std::optional<CachedSandboxProfileLocation>;
#endif

} // namespace WebKit

