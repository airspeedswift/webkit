// Copyright (C) 2019-2026 Apple Inc. All rights reserved.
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

/// Each throughput interval: when it starts, in seconds after the download entered the background, and the throughput
/// in bytes per second a download must keep up by its end.
private let throughputIntervals: [(time: Double, bytesPerSecond: UInt64)] = [
    (60, 1 * 1024),
    (300, 2 * 1024),
    (600, 4 * 1024),
    (900, 8 * 1024),
    (1200, 16 * 1024),
    (1500, 32 * 1024),
    (1800, 64 * 1024),
    (2700, 96 * 1024),
    (3600, 128 * 1024),
]

// FIXME: Read DownloadMonitor::timestampCapacity instead of this copy if Swift imports it.
/// How many timestamps the monitor keeps.
///
/// This is `DownloadMonitor.h`'s `timestampCapacity`, the deque's inline capacity.
private let timestampCapacity = 10

private func timeUntilNextInterval(_ currentInterval: Int) -> Double {
    throughputIntervals[currentInterval + 1].time - throughputIntervals[currentInterval].time
}

extension WebKit.DownloadMonitor {
    // The release log's prefix: "%p - DownloadMonitor::".
    private var logPrefix: Swift.String {
        "\(logIdentifier().description) - DownloadMonitor::"
    }

    private var downloadIdentifier: UInt64 {
        m_download.get().downloadID().toUInt64()
    }

    /// The bytes per second received between the oldest and the newest timestamp, or 0 when nothing was received or
    /// the timestamps are at one time.
    ///
    /// The oldest and newest times are the deque's first and last elements, read in the walk that sums the bytes.
    @cxx
    @implementation
    func measuredThroughputRate() -> Double {
        var bytes: UInt64 = 0
        var firstTime: Double?
        var lastTime: Double = 0
        for timestamp in m_timestamps {
            // Wraps at 2^64.
            bytes &+= timestamp.bytesReceived
            let time = timestamp.time.secondsSinceEpoch().seconds()
            if firstTime == nil {
                firstTime = time
            }
            lastTime = time
        }
        if bytes == 0 {
            return 0
        }
        assert(!m_timestamps.isEmpty())
        let seconds = lastTime - (firstTime ?? lastTime)
        if seconds == 0 {
            return 0
        }
        return Double(bytes) / seconds
    }

    /// Records the bytes received now, dropping the oldest timestamp once the capacity is reached.
    @cxx
    @implementation
    func downloadReceivedBytes(_ bytesReceived: UInt64) {
        if m_timestamps.size() > timestampCapacity - 1 {
            assert(m_timestamps.size() == timestampCapacity)
            removeOldestTimestamp()
        }
        var timestamp = WebKit.DownloadMonitor.Timestamp()
        timestamp.time = WTF.MonotonicTime.now()
        timestamp.bytesReceived = bytesReceived
        appendTimestamp(timestamp)
    }

    @cxx
    @implementation
    func applicationWillEnterForeground() {
        let prefix = logPrefix
        let identifier = downloadIdentifier
        WebKit.LogChannel.Network().releaseLog
            .log("\(prefix, privacy: .public)applicationWillEnterForeground (id = \(identifier))")
        stopTimer()
        m_interval = 0
    }

    /// Starts the first interval's timer, shortened by the download's test speed multiplier.
    @cxx
    @implementation
    func applicationDidEnterBackground() {
        let prefix = logPrefix
        let identifier = downloadIdentifier
        WebKit.LogChannel.Network().releaseLog
            .log("\(prefix, privacy: .public)applicationDidEnterBackground (id = \(identifier))")
        assert(!isTimerActive())
        assert(m_interval == 0)
        startTimer(WTF.Seconds(throughputIntervals[0].time / Double(testSpeedMultiplier())))
    }

    @cxx
    @implementation
    func testSpeedMultiplier() -> UInt32 {
        m_download.get().testSpeedMultiplier()
    }

    /// Cancels the download if its throughput is under the current interval's, else starts the next interval's timer,
    /// until the last interval has passed.
    @cxx
    @implementation
    func timerFired() {
        downloadReceivedBytes(0)

        let prefix = logPrefix
        let identifier = downloadIdentifier
        if measuredThroughputRate() < Double(throughputIntervals[m_interval].bytesPerSecond) {
            WebKit.LogChannel.Network().releaseLog
                .log("\(prefix, privacy: .public)timerFired: cancelling download (id = \(identifier))")
            cancelDownload()
        } else if m_interval &+ 1 < throughputIntervals.count {
            WebKit.LogChannel.Network().releaseLog
                .log("\(prefix, privacy: .public)timerFired: sufficient throughput rate (id = \(identifier))")
            let interval = m_interval
            m_interval = interval &+ 1
            startTimer(WTF.Seconds(timeUntilNextInterval(interval) / Double(testSpeedMultiplier())))
        } else {
            WebKit.LogChannel.Network()
                .releaseLog
                .log(
                    "\(prefix, privacy: .public)timerFired: Download reached threshold to not be terminated (id = \(identifier))"
                )
        }
    }
}
