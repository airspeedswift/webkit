/*
 * Copyright (C) 2019 Apple Inc. All rights reserved.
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

#include <WebCore/Timer.h>
#include <wtf/CanMakeWeakPtr.h>
#include <wtf/Deque.h>
#include <wtf/RawPointer.h>
#include <wtf/StringPrintStream.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/WeakRef.h>

namespace WebKit {

class Download;

// FIXME: The Swift file is named by the class and the class is not Sendable to Swift; remove these annotations when the C++ type is imported without them.
class SWIFT_PRIVATE_FILEID("WebKit/DownloadMonitor.swift") SWIFT_NONSENDABLE DownloadMonitor : public CanMakeWeakPtr<DownloadMonitor> {
    WTF_MAKE_TZONE_ALLOCATED(DownloadMonitor);
    WTF_MAKE_NONCOPYABLE(DownloadMonitor);
public:
    DownloadMonitor(Download&);
    
    void applicationDidEnterBackground();
    void applicationWillEnterForeground();
    void downloadReceivedBytes(uint64_t);
    void timerFired();

    NODELETE SWIFT_UNSAFE void ref() const;
    SWIFT_UNSAFE void deref() const;

private:
    String logIdentifier() const { return WTF::toString(RawPointer(this)); } // RELEASE_LOG's "%p" of this.
    WeakRef<Download> m_download;

    // FIXME: Swift cannot reach the WebCore::Timer member nor build cancel's span handler; remove these shells when it can.
    void startTimer(Seconds delay) { m_timer.startOneShot(delay); }
    void stopTimer() { m_timer.stop(); }
    bool isTimerActive() const { return m_timer.isActive(); }
    void cancelDownload();

    NODELETE double measuredThroughputRate() const;
    NODELETE uint32_t testSpeedMultiplier() const;
    
    struct Timestamp {
        MonotonicTime time;
        uint64_t bytesReceived;
    };
    static constexpr size_t timestampCapacity = 10;
    Deque<Timestamp, timestampCapacity> m_timestamps;
    // FIXME: Swift may not mutate a member of this reference type directly; these write m_timestamps through the owner. Remove them when it may.
    void removeOldestTimestamp() { m_timestamps.removeFirst(); }
    void appendTimestamp(Timestamp timestamp) { m_timestamps.append(timestamp); }
    WebCore::Timer m_timer { *this, &DownloadMonitor::timerFired };
    size_t m_interval { 0 };
    // FIXME: Swift needs a shared-reference annotation to implement the members; its count is the Download's that owns the monitor.
} SWIFT_SHARED_REFERENCE(.ref, .deref) SWIFT_RETURNED_AS_UNRETAINED_BY_DEFAULT;

} // namespace WebKit
