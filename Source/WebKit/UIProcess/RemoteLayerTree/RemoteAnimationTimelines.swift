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

#if ENABLE_THREADED_ANIMATIONS
extension WebKit.RemoteMonotonicTimelineRegistry {
    @cxx
    @implementation
    func remove(_ processIdentifier: WebCore.ProcessIdentifier) {
        _ = m_timelines.remove(processIdentifier)
    }

    @cxx
    @implementation
    func timelinesForProcessForTesting(_ processIdentifier: WebCore.ProcessIdentifier) -> WebKit.RemoteMonotonicTimelineSet {
        m_timelines.get(processIdentifier)
    }
}

extension WebKit.RemoteProgressBasedTimelineRegistry {
    @cxx
    @implementation
    func remove(_ processIdentifier: WebCore.ProcessIdentifier) {
        _ = m_timelines.remove(processIdentifier)
    }

    @cxx
    @implementation
    func timelinesForScrollingNodeIDForTesting(_ scrollingNodeID: WebCore.ScrollingNodeID) -> WebKit.RemoteProgressBasedTimelineSet {
        m_timelines.get(scrollingNodeID.processIdentifier()).get(scrollingNodeID)
    }
}

extension WebKit.RemoteMonotonicTimeline {
    @cxx
    @implementation
    func updateCurrentTime(_ monotonicTime: WTF.MonotonicTime) {
        setCurrentTime(WebCore.WebAnimationTime(monotonicTime.secondsSinceEpoch() - m_originTime))
    }
}

extension WebKit.RemoteProgressBasedTimeline {
    @cxx
    @implementation
    func updateCurrentTime() {
        let range = m_resolutionData.rangeEnd - m_resolutionData.rangeStart
        assert(range != 0)

        let distance =
            m_resolutionData.isReversed
            ? m_resolutionData.rangeEnd - m_resolutionData.scrollOffset : m_resolutionData.scrollOffset - m_resolutionData.rangeStart
        let progress = distance / range
        setCurrentTime(WebCore.WebAnimationTime.fromPercentage(Double(progress * 100)))
    }
}
#endif
