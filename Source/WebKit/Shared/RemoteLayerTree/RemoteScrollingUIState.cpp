/*
 * Copyright (C) 2020 Apple Inc. All rights reserved.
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

#import "config.h"
#import "RemoteScrollingUIState.h"

#import "ArgumentCoders.h"
#import "GeneratedSerializers.h"
#import <WebCore/ScrollingNodeID.h>
#import <wtf/text/TextStream.h>

namespace WebKit {

RemoteScrollingUIState::RemoteScrollingUIState(OptionSet<RemoteScrollingUIStateChanges> changes, HashSet<WebCore::ScrollingNodeID>&& nodesWithActiveScrollSnap, HashSet<WebCore::ScrollingNodeID>&& nodesWithActiveUserScrolls, HashSet<WebCore::ScrollingNodeID>&& nodesWithActiveRubberband)
    : m_changes(changes)
    , m_nodesWithActiveScrollSnap(WTF::move(nodesWithActiveScrollSnap))
    , m_nodesWithActiveUserScrolls(WTF::move(nodesWithActiveUserScrolls))
    , m_nodesWithActiveRubberband(WTF::move(nodesWithActiveRubberband))
{
}

void RemoteScrollingUIState::reset()
{
    clearChanges();
    m_nodesWithActiveScrollSnap.clear();
    m_nodesWithActiveUserScrolls.clear();
    m_nodesWithActiveRubberband.clear();
}

HashSet<WebCore::ScrollingNodeID>& RemoteScrollingUIState::nodes(RemoteScrollingUIStateChanges change)
{
    switch (change) {
    case RemoteScrollingUIStateChanges::ScrollSnapNodes:
        return m_nodesWithActiveScrollSnap;
    case RemoteScrollingUIStateChanges::UserScrollNodes:
        return m_nodesWithActiveUserScrolls;
    case RemoteScrollingUIStateChanges::RubberbandingNodes:
        return m_nodesWithActiveRubberband;
    }
    RELEASE_ASSERT_NOT_REACHED();
}

bool RemoteScrollingUIState::addNode(RemoteScrollingUIStateChanges change, WebCore::ScrollingNodeID nodeID)
{
    return nodes(change).add(nodeID).isNewEntry;
}

} // namespace WebKit
