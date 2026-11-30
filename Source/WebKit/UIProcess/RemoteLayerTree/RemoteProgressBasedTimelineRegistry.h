/*
 * Copyright (C) 2025 Apple Inc. All rights reserved.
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

#if ENABLE(THREADED_ANIMATIONS)

#include "RemoteProgressBasedTimeline.h"
#include <WebCore/AcceleratedTimeline.h>
#include <wtf/CheckedRef.h>
#include <wtf/TZoneMalloc.h>

namespace WebKit {

class RemoteScrollingTree;

using RemoteProgressBasedTimelineSet = HashSet<Ref<RemoteProgressBasedTimeline>>;

// The main thread and the scrolling thread use the registry, under its owner's lock.
class SWIFT_PRIVATE_FILEID("WebKit/RemoteAnimationTimelines.swift") RemoteProgressBasedTimelineRegistry : public CanMakeThreadSafeCheckedPtr<RemoteProgressBasedTimelineRegistry> {
    WTF_MAKE_TZONE_ALLOCATED(RemoteProgressBasedTimelineRegistry);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(RemoteProgressBasedTimelineRegistry);
public:
    SWIFT_UNAVAILABLE_IN_SWIFT RemoteProgressBasedTimelineRegistry() = default;

    bool isEmpty() const { return m_timelines.isEmpty(); }
    void update(const RemoteScrollingTree&, WebCore::ProcessIdentifier, const WebCore::AcceleratedTimelinesUpdate&);
    void remove(WebCore::ProcessIdentifier);
    NODELETE RemoteProgressBasedTimeline* get(const TimelineID&) const;
    void updateTimelinesForNode(const WebCore::ScrollingTreeScrollingNode&);
    RemoteProgressBasedTimelineSet timelinesForScrollingNodeIDForTesting(WebCore::ScrollingNodeID) const;

private:
    HashMap<WebCore::ProcessIdentifier, HashMap<WebCore::ScrollingNodeID, HashSet<Ref<RemoteProgressBasedTimeline>>>> m_timelines;
} SWIFT_SHARED_REFERENCE(.incrementCheckedPtrCount, .decrementCheckedPtrCount) SWIFT_RETURNED_AS_UNRETAINED_BY_DEFAULT;

} // namespace WebKit

#endif // ENABLE(THREADED_ANIMATIONS)
