// Copyright (C) 2020-2023 Apple Inc. All rights reserved.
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

import WebKit_Platform_IPC

extension IPC.StreamServerConnection {
    private var receiversKey: UInt {
        UInt(identityForSwift())
    }

    @cxx
    @implementation
    func isCurrentWorkQueue() -> Bool {
        queueIsCurrent()
    }

    // Safety: the queue pointer is read and used within this call, while self holds the queue.
    private func queueIsCurrent() -> Bool {
        guard let queue = workQueue() else {
            return false
        }
        return queue.isCurrent()
    }

    @cxx
    @implementation
    func didReceiveMessage(_ connection: IPC.Connection, _ decoder: IPC.Decoder) {
        // All messages go to message queue.
        assertionFailure()
    }

    @cxx
    @implementation
    func didClose(_ connection: IPC.Connection) {
        // Client is expected to listen to didClose from the main connection.
    }

    @cxx
    @implementation
    func markCurrentlyDispatchedMessageAsInvalid(_ error: WTF.ASCIILiteral) {
        #if ASSERT_ENABLED
        assert(m_isDispatchingMessage)
        #endif
        m_didReceiveInvalidMessage = true
    }

    @cxx
    @implementation
    func markCurrentlyDispatchedMessageAsDeferred() {
        #if ASSERT_ENABLED
        assert(m_isDispatchingMessage)
        assert(m_canCurrentlyDispatchedMessageWait)
        #endif
        m_isCurrentlyDispatchedMessageDeferred = m_canCurrentlyDispatchedMessageWait
    }

    @cxx
    @implementation
    func startReceivingMessages(_ receiver: IPC.StreamMessageReceiver, _ receiverName: IPC.ReceiverName, _ destinationID: UInt64) {
        let didStart = tryStartReceivingMessages(receiver, receiverName, destinationID)
        assert(didStart)
    }

    @cxx
    @implementation
    func stopReceivingMessages(_ receiverName: IPC.ReceiverName, _ destinationID: UInt64) {
        let didStop = tryStopReceivingMessages(receiverName, destinationID)
        assert(didStop)
    }

    @cxx
    @implementation
    func tryStartReceivingMessages(
        _ receiver: IPC.StreamMessageReceiver,
        _ receiverName: IPC.ReceiverName,
        _ destinationID: UInt64
    ) -> Bool {
        let connection = receiversKey
        let key = StreamServerReceiverKey(receiverName: receiverName.rawValue, destinationID: destinationID)
        return StreamServerReceiversLock.shared.withLock { connections -> Bool in
            connections[connection, default: StreamServerReceivers()].add(receiver, key)
        }
    }

    @cxx
    @implementation
    func tryStopReceivingMessages(_ receiverName: IPC.ReceiverName, _ destinationID: UInt64) -> Bool {
        let connection = receiversKey
        let key = StreamServerReceiverKey(receiverName: receiverName.rawValue, destinationID: destinationID)
        // Released after the lock: its destructor may unregister another receiver.
        var removed: IPC.StreamMessageReceiver?
        return StreamServerReceiversLock.shared.withLock { connections -> Bool in
            incrementReceiversGeneration()
            // FIXME: Mutate the receivers in place once a Dictionary _modify links under ThinLTO on Windows (undefined
            // "_TC" symbol). Until then they are taken out, so that they are not copied, and put back.
            guard var state = connections.removeValue(forKey: connection) else {
                return false
            }
            removed = state.receivers.removeValue(forKey: key)
            connections[connection] = state
            // Receivers can be unregistered after invalidate(), which has already let go of them.
            return removed != nil || state.didInvalidate
        }
    }

    @cxx
    @implementation
    func lookUpReceiver(_ receiverName: UInt8, _ destinationID: UInt64) -> IPC.StreamMessageReceiver? {
        let connection = receiversKey
        let key = StreamServerReceiverKey(receiverName: receiverName, destinationID: destinationID)
        return StreamServerReceiversLock.shared.withLock { connections -> IPC.StreamMessageReceiver? in
            connections[connection]?.receivers[key]
        }
    }

    @cxx
    @implementation
    func hasNoReceivers() -> Bool {
        let connection = receiversKey
        return StreamServerReceiversLock.shared.withLock { connections -> Bool in
            connections[connection]?.receivers.isEmpty ?? true
        }
    }

    @cxx
    @implementation
    func invalidateReceivers() {
        let connection = receiversKey
        // Let go of the receivers after the lock, since one that is destroyed may unregister itself.
        var receivers: [StreamServerReceiverKey: IPC.StreamMessageReceiver] = [:]
        StreamServerReceiversLock.shared.withLock { connections in
            connections[connection, default: StreamServerReceivers()].didInvalidate = true
            incrementReceiversGeneration()
            swap(&receivers, &connections[connection, default: StreamServerReceivers()].receivers)
        }
        receivers.removeAll()
    }

    @cxx
    @implementation
    func eraseReceivers() {
        let connection = receiversKey
        // Released after the lock.
        var erased: StreamServerReceivers?
        StreamServerReceiversLock.shared.withLock { connections in
            erased = connections.removeValue(forKey: connection)
        }
        _ = erased
    }
}

extension StreamServerReceivers {
    // With the lock held, for tryStartReceivingMessages.
    fileprivate mutating func add(_ receiver: IPC.StreamMessageReceiver, _ key: StreamServerReceiverKey) -> Bool {
        if didInvalidate {
            return true
        }
        if receivers[key] != nil {
            return false
        }
        receivers[key] = receiver
        return true
    }
}
