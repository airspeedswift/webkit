//
// Copyright (C) 2021-2023 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1.  Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
// 2.  Redistributions in binary form must reproduce the above copyright
// notice, this list of conditions and the following disclaimer in the
// documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS'' AND
// ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
// WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS BE LIABLE FOR
// ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
// DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
// SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
// CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
// OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//

import WebKit_Internal

extension SwiftDispatch.TestWithMainThreadSwiftState {
    @cxx
    @implementation
    static func dispatchSendToReceiver(
        _ target: sending WebKit.TestWithMainThreadSwiftState,
        _ connection: sending IPC.Connection,
        _ decoder: IPC.SwiftDecoder
    ) -> Bool {
        var decoder = decoder
        let value: UInt32
        do {
            value = try UInt32.decode(from: &decoder)
        } catch {
            return false
        }
        MainActor.assumeIsolated {
            _ = Task.immediateOnMainActor {
                await SendToReceiverInvocation(
                    target: target,
                    connection: connection,
                    value: value
                )
                .run()
            }
        }
        return true
    }

    // FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
    @_expose(!Cxx)
    final class SendToReceiverInvocation {
        private let target: WebKit.TestWithMainThreadSwiftState
        private let connection: IPC.Connection
        private let value: UInt32

        init(
            target: WebKit.TestWithMainThreadSwiftState,
            connection: IPC.Connection,
            value: UInt32
        ) {
            self.target = target
            self.connection = connection
            self.value = value
        }

        @MainActor
        func run() async {
            do {
                try await mayThrowInvalidMessage(
                    target.sendToReceiver(
                        connection: connection,
                        value: value
                    )
                )
            } catch {
                markMessageInvalid(error, on: connection)
            }
        }
    }
}

// The dispatch of the receiver's messages that go to its Swift state, the target, which the receiver's generated C++
// keeps until the receiver goes, and calls with each of them on the queue it dispatches them on.
// The state goes to the main actor, where its handlers run, so it is Sendable, as a @MainActor class is.
@_expose(Cxx)
final class TestWithMainThreadSwiftStateStateDispatch: Sendable {
    private let target: TestWithMainThreadSwiftStateState

    private init(target: TestWithMainThreadSwiftStateState) {
        self.target = target
    }

    @used
    static func create(_ receiver: sending WebKit.TestWithMainThreadSwiftState) -> TestWithMainThreadSwiftStateStateDispatch {
        MainActor.assumeIsolated {
            TestWithMainThreadSwiftStateStateDispatch(target: receiver.state)
        }
    }

    @used
    func dispatchSendString(
        connection: sending IPC.Connection,
        decoder: inout IPC.SwiftDecoder
    ) -> Bool {
        let url: String?
        do {
            url = try IPCCoding.WTFString.decode(from: &decoder)
        } catch {
            return false
        }
        let target = self.target
        MainActor.assumeIsolated {
            _ = Task.immediateOnMainActor {
                await SendStringInvocation(
                    target: target,
                    connection: connection,
                    url: url
                )
                .run()
            }
        }
        return true
    }

    // FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
    @_expose(!Cxx)
    final class SendStringInvocation {
        private let target: TestWithMainThreadSwiftStateState
        private let connection: IPC.Connection
        private let url: String?

        init(
            target: TestWithMainThreadSwiftStateState,
            connection: IPC.Connection,
            url: String?
        ) {
            self.target = target
            self.connection = connection
            self.url = url
        }

        @MainActor
        func run() async {
            do {
                try await mayThrowInvalidMessage(
                    target.sendString(
                        connection: connection,
                        url: url
                    )
                )
            } catch {
                markMessageInvalid(error, on: connection)
            }
        }
    }

    @used
    func dispatchSendStringSync(
        connection: sending IPC.Connection,
        decoder: inout IPC.SwiftDecoder,
        replyEncoder: sending IPC.SwiftReplyEncoder
    ) -> Bool {
        let url: String?
        do {
            url = try IPCCoding.WTFString.decode(from: &decoder)
        } catch {
            return false
        }
        let target = self.target
        MainActor.assumeIsolated {
            _ = Task.immediateOnMainActor {
                await SendStringSyncInvocation(
                    target: target,
                    connection: connection,
                    url: url,
                    replyEncoder: replyEncoder
                )
                .run()
            }
        }
        return true
    }

    // FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
    @_expose(!Cxx)
    final class SendStringSyncInvocation {
        private let target: TestWithMainThreadSwiftStateState
        private let connection: IPC.Connection
        private let url: String?
        private let replyEncoder: IPC.SwiftReplyEncoder

        init(
            target: TestWithMainThreadSwiftStateState,
            connection: IPC.Connection,
            url: String?,
            replyEncoder: IPC.SwiftReplyEncoder
        ) {
            self.target = target
            self.connection = connection
            self.url = url
            self.replyEncoder = replyEncoder
        }

        @MainActor
        func run() async {
            do {
                let reply = try await mayThrowInvalidMessage(
                    target.sendStringSync(
                        connection: connection,
                        url: url
                    )
                )
                IPCCoding.WTFString.encode(reply.0, to: replyEncoder)
                UInt64.encode(reply.1, to: replyEncoder)
                replyEncoder.send()
            } catch {
                markMessageInvalid(error, on: connection)
                replyEncoder.cancel()
            }
        }
    }

    @used
    func dispatchSendStringAsync(
        connection: sending IPC.Connection,
        decoder: inout IPC.SwiftDecoder,
        replyEncoder: sending IPC.SwiftReplyEncoder
    ) -> Bool {
        let url: String?
        do {
            url = try IPCCoding.WTFString.decode(from: &decoder)
        } catch {
            return false
        }
        let target = self.target
        MainActor.assumeIsolated {
            _ = Task.immediateOnMainActor {
                await SendStringAsyncInvocation(
                    target: target,
                    connection: connection,
                    url: url,
                    replyEncoder: replyEncoder
                )
                .run()
            }
        }
        return true
    }

    // FIXME: Make this private once a private type links under ThinLTO on Windows ("Invalid weak external").
    @_expose(!Cxx)
    final class SendStringAsyncInvocation {
        private let target: TestWithMainThreadSwiftStateState
        private let connection: IPC.Connection
        private let url: String?
        private let replyEncoder: IPC.SwiftReplyEncoder

        init(
            target: TestWithMainThreadSwiftStateState,
            connection: IPC.Connection,
            url: String?,
            replyEncoder: IPC.SwiftReplyEncoder
        ) {
            self.target = target
            self.connection = connection
            self.url = url
            self.replyEncoder = replyEncoder
        }

        @MainActor
        func run() async {
            do {
                let reply = try await mayThrowInvalidMessage(
                    target.sendStringAsync(
                        connection: connection,
                        url: url
                    )
                )
                IPCCoding.WTFString.encode(reply, to: replyEncoder)
                replyEncoder.send()
            } catch {
                markMessageInvalid(error, on: connection)
                replyEncoder.cancel()
            }
        }
    }

    @used
    func dispatchSendDirect(
        connection: sending IPC.Connection,
        decoder: inout IPC.SwiftDecoder
    ) -> Bool {
        let value: UInt32
        do {
            value = try UInt32.decode(from: &decoder)
        } catch {
            return false
        }
        MainActor.assumeIsolated {
            do throws(InvalidMessage) {
                try mayThrowInvalidMessage(
                    target.sendDirect(
                        connection: connection,
                        value: value
                    )
                )
            } catch {
                markMessageInvalid(error, on: connection)
            }
        }
        return true
    }
}
