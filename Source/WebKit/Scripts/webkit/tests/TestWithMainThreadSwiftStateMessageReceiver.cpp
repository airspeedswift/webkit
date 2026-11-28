/*
 * Copyright (C) 2021-2023 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1.  Redistributions of source code must retain the above copyright
 *     notice, this list of conditions and the following disclaimer.
 * 2.  Redistributions in binary form must reproduce the above copyright
 *     notice, this list of conditions and the following disclaimer in the
 *     documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS'' AND
 * ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
 * WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS BE LIABLE FOR
 * ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
 * DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
 * SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
 * CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
 * OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

#include "config.h"
#include "TestWithMainThreadSwiftState.h"

#include "Shared/WebKit-Swift.h" // NOLINT
#include "ArgumentCoders.h" // NOLINT
#include "Decoder.h" // NOLINT
#include "HandleMessage.h" // NOLINT
#include "TestWithMainThreadSwiftStateMessages.h" // NOLINT
#include <wtf/text/WTFString.h> // NOLINT

#if ENABLE(IPC_TESTING_API)
#include "JSIPCBinding.h"
#endif

namespace WebKit {

// The Swift dispatch of the messages that go to the receiver's Swift state, which keeps the state. It is made for the
// first of them, on the queue they are dispatched on, and kept until the receiver goes.
static TestWithMainThreadSwiftStateStateDispatch& testWithMainThreadSwiftStateStateDispatch(IPC::SwiftStateDispatch& dispatch, TestWithMainThreadSwiftState& receiver)
{
    if (!dispatch) [[unlikely]]
        dispatch.set(TestWithMainThreadSwiftStateStateDispatch::create(&receiver));
    return dispatch.get<TestWithMainThreadSwiftStateStateDispatch>();
}

void TestWithMainThreadSwiftState::didReceiveMessage(IPC::Connection& connection, IPC::Decoder& decoder)
{
    if (decoder.messageName() == Messages::TestWithMainThreadSwiftState::SendString::name()) {
        IPC::handleSwiftMessage<Messages::TestWithMainThreadSwiftState::SendString>(connection, decoder, &testWithMainThreadSwiftStateStateDispatch(m_swiftStateDispatch, *this), &WebKit::TestWithMainThreadSwiftStateStateDispatch::dispatchSendString);
        return;
    }
    if (decoder.messageName() == Messages::TestWithMainThreadSwiftState::SendStringAsync::name()) {
        IPC::handleSwiftMessageAsync<Messages::TestWithMainThreadSwiftState::SendStringAsync>(connection, decoder, &testWithMainThreadSwiftStateStateDispatch(m_swiftStateDispatch, *this), &WebKit::TestWithMainThreadSwiftStateStateDispatch::dispatchSendStringAsync);
        return;
    }
    if (decoder.messageName() == Messages::TestWithMainThreadSwiftState::SendDirect::name()) {
        IPC::handleSwiftMessage<Messages::TestWithMainThreadSwiftState::SendDirect>(connection, decoder, &testWithMainThreadSwiftStateStateDispatch(m_swiftStateDispatch, *this), &WebKit::TestWithMainThreadSwiftStateStateDispatch::dispatchSendDirect);
        return;
    }
    if (decoder.messageName() == Messages::TestWithMainThreadSwiftState::SendToReceiver::name()) {
        IPC::handleSwiftMessage<Messages::TestWithMainThreadSwiftState::SendToReceiver>(connection, decoder, this, &SwiftDispatch::TestWithMainThreadSwiftState::dispatchSendToReceiver);
        return;
    }
    if (decoder.messageName() == Messages::TestWithMainThreadSwiftState::SendCxxString::name()) {
        IPC::handleMessage<Messages::TestWithMainThreadSwiftState::SendCxxString>(connection, decoder, this, &TestWithMainThreadSwiftState::sendCxxString);
        return;
    }
    UNUSED_PARAM(connection);
    RELEASE_LOG_ERROR(IPC, "Unhandled message %s to %" PRIu64, IPC::description(decoder.messageName()).characters(), decoder.destinationID());
    decoder.markInvalid();
}

void TestWithMainThreadSwiftState::didReceiveSyncMessage(IPC::Connection& connection, IPC::Decoder& decoder, UniqueRef<IPC::Encoder>& replyEncoder)
{
    if (decoder.messageName() == Messages::TestWithMainThreadSwiftState::SendStringSync::name()) {
        IPC::handleSwiftMessageSynchronous<Messages::TestWithMainThreadSwiftState::SendStringSync>(connection, decoder, replyEncoder, &testWithMainThreadSwiftStateStateDispatch(m_swiftStateDispatch, *this), &WebKit::TestWithMainThreadSwiftStateStateDispatch::dispatchSendStringSync);
        return;
    }
    UNUSED_PARAM(connection);
    UNUSED_PARAM(replyEncoder);
    RELEASE_LOG_ERROR(IPC, "Unhandled synchronous message %s to %" PRIu64, description(decoder.messageName()).characters(), decoder.destinationID());
    decoder.markInvalid();
}

} // namespace WebKit

#if ENABLE(IPC_TESTING_API)

namespace IPC {

template<> std::optional<JSC::JSValue> jsValueForDecodedMessage<MessageName::TestWithMainThreadSwiftState_SendString>(JSC::JSGlobalObject* globalObject, Decoder& decoder)
{
    return jsValueForDecodedArguments<Messages::TestWithMainThreadSwiftState::SendString::Arguments>(globalObject, decoder);
}
template<> std::optional<JSC::JSValue> jsValueForDecodedMessage<MessageName::TestWithMainThreadSwiftState_SendStringSync>(JSC::JSGlobalObject* globalObject, Decoder& decoder)
{
    return jsValueForDecodedArguments<Messages::TestWithMainThreadSwiftState::SendStringSync::Arguments>(globalObject, decoder);
}
template<> std::optional<JSC::JSValue> jsValueForDecodedMessageReply<MessageName::TestWithMainThreadSwiftState_SendStringSync>(JSC::JSGlobalObject* globalObject, Decoder& decoder)
{
    return jsValueForDecodedArguments<Messages::TestWithMainThreadSwiftState::SendStringSync::ReplyArguments>(globalObject, decoder);
}
template<> std::optional<JSC::JSValue> jsValueForDecodedMessage<MessageName::TestWithMainThreadSwiftState_SendStringAsync>(JSC::JSGlobalObject* globalObject, Decoder& decoder)
{
    return jsValueForDecodedArguments<Messages::TestWithMainThreadSwiftState::SendStringAsync::Arguments>(globalObject, decoder);
}
template<> std::optional<JSC::JSValue> jsValueForDecodedMessageReply<MessageName::TestWithMainThreadSwiftState_SendStringAsync>(JSC::JSGlobalObject* globalObject, Decoder& decoder)
{
    return jsValueForDecodedArguments<Messages::TestWithMainThreadSwiftState::SendStringAsync::ReplyArguments>(globalObject, decoder);
}
template<> std::optional<JSC::JSValue> jsValueForDecodedMessage<MessageName::TestWithMainThreadSwiftState_SendDirect>(JSC::JSGlobalObject* globalObject, Decoder& decoder)
{
    return jsValueForDecodedArguments<Messages::TestWithMainThreadSwiftState::SendDirect::Arguments>(globalObject, decoder);
}
template<> std::optional<JSC::JSValue> jsValueForDecodedMessage<MessageName::TestWithMainThreadSwiftState_SendToReceiver>(JSC::JSGlobalObject* globalObject, Decoder& decoder)
{
    return jsValueForDecodedArguments<Messages::TestWithMainThreadSwiftState::SendToReceiver::Arguments>(globalObject, decoder);
}
template<> std::optional<JSC::JSValue> jsValueForDecodedMessage<MessageName::TestWithMainThreadSwiftState_SendCxxString>(JSC::JSGlobalObject* globalObject, Decoder& decoder)
{
    return jsValueForDecodedArguments<Messages::TestWithMainThreadSwiftState::SendCxxString::Arguments>(globalObject, decoder);
}
template<> std::optional<JSC::JSValue> jsValueForDecodedMessage<MessageName::TestWithMainThreadSwiftState_SendStringAsyncReply>(JSC::JSGlobalObject* globalObject, Decoder& decoder)
{
    return jsValueForDecodedArguments<Messages::TestWithMainThreadSwiftState::SendStringAsyncReply::Arguments>(globalObject, decoder);
}

}

#endif

