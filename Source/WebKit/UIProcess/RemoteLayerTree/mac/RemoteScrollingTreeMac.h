/*
 * Copyright (C) 2014 Apple Inc. All rights reserved.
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

#include "RemoteScrollingTree.h"

#if PLATFORM(MAC) && ENABLE(UI_SIDE_COMPOSITING)

#include "RemoteScrollingCoordinator.h"
#include <WebCore/PlatformWheelEvent.h>
#include <WebCore/ScrollingConstraints.h>
#include <WebCore/ScrollingLockedAccess.h>
#include <WebCore/ScrollingTree.h>
#include <WebCore/ScrollingTreeFrameScrollingNode.h>
#include <WebCore/ScrollingTreeFrameScrollingNodeMac.h>
#include <wtf/TZoneMalloc.h>

// An Objective-C header: WebKit-Swift.h brings this header into C++ files too.
#ifdef __OBJC__
#include <WebCore/WebCoreCALayerExtras.h>
#endif

namespace WebCore {
class PlatformMouseEvent;
struct LayerAndPoint;
};

namespace WebKit {

// For Swift, which cannot name a template specialization.
using RefScrollingTreeNode = Ref<WebCore::ScrollingTreeNode>;
using RefPtrScrollingTreeNode = RefPtr<WebCore::ScrollingTreeNode>;
using RemoteScrollingTreeMacLayersAtPoint = Vector<WebCore::LayerAndPoint, 16>;

class RemoteScrollingCoordinatorProxy;
class RemoteScrollingTreeMac;
class RemoteScrollingTreeMacTreeLock;

using RemoteScrollingTreeMacHandle = WebCore::MainRunLoopHandle<RemoteScrollingTreeMac>;
using OptionalFrameIdentifier = std::optional<WebCore::FrameIdentifier>;

class SWIFT_PRIVATE_FILEID("WebKit/RemoteScrollingTreeMac.swift") RemoteScrollingTreeMac final : public RemoteScrollingTree {
    WTF_MAKE_TZONE_ALLOCATED(RemoteScrollingTreeMac);
    friend class RemoteScrollingTreeMacTreeLock;
public:
    explicit RemoteScrollingTreeMac(RemoteScrollingCoordinatorProxy&);
    virtual ~RemoteScrollingTreeMac();

    void scrollingTreeNodeScrollbarVisibilityDidChange(WebCore::ScrollingNodeID, WebCore::ScrollbarOrientation, bool) override;
    void scrollingTreeNodeScrollbarMinimumThumbLengthDidChange(WebCore::ScrollingNodeID, WebCore::ScrollbarOrientation, int) override;

    void triggerMainFrameRubberBandSnapBack() override;
    void mainFrameRubberBandTargetOffsetDidChange() override;

    // For Swift, which cannot call ScrollingThread::dispatch(): runs block on the scrolling thread.
    static void dispatchToScrollingThread(void(^ __attribute__((swift_attr("@Sendable"))) _Nonnull block)(void));

private:
    void handleWheelEventPhase(WebCore::ScrollingNodeID, WebCore::PlatformWheelEventPhase) override;
    SWIFT_UNSAFE RefPtr<WebCore::ScrollingTreeNode> scrollingNodeForPoint(WebCore::FloatPoint) override;
    // For Swift's scrollingNodeForPoint(), which cannot pass the layer helpers' function objects. Called with the
    // layers held for hit testing: the layers at point (in the root's coordinates) that may scroll, frontmost first.
    SWIFT_UNSAFE RemoteScrollingTreeMacLayersAtPoint layersAtPointToCheckForScrolling(WebCore::FloatPoint, bool& hasAnyNonInteractiveScrollingLayers);
    bool isScrolledBy(WebCore::ScrollingNodeID, CALayer *hitLayer) const;
    bool isPointInScrollbar(WebCore::FloatPoint locationInViewCoordinates) override;
#if ENABLE(WHEEL_EVENT_REGIONS)
    SWIFT_UNSAFE OptionSet<WebCore::EventListenerRegionType> eventListenerRegionTypesForPoint(WebCore::FloatPoint) const override;
#endif

    SWIFT_UNSAFE void didCommitTree() override WTF_REQUIRES_LOCK(m_treeLock);

    void scrollingTreeNodeDidScroll(WebCore::ScrollingTreeScrollingNode&, WebCore::ScrollingLayerPositionAction) override;
    void scrollingTreeNodeDidStopAnimatedScroll(WebCore::ScrollingTreeScrollingNode&) override;
    void scrollingTreeNodeDidStopWheelEventScroll(WebCore::ScrollingTreeScrollingNode&) override;
    SWIFT_UNSAFE WebCore::RequestsScrollHandling scrollingTreeNodeRequestsScroll(WebCore::ScrollingNodeID, WebCore::RequestedScrollData) override WTF_REQUIRES_LOCK(m_treeLock);
    SWIFT_UNSAFE bool scrollingTreeNodeRequestsKeyboardScroll(WebCore::ScrollingNodeID, WebCore::RequestedKeyboardScrollData) override WTF_REQUIRES_LOCK(m_treeLock);
    void currentSnapPointIndicesDidChange(WebCore::ScrollingNodeID, std::optional<unsigned> horizontal, std::optional<unsigned> vertical) override;
    void reportExposedUnfilledArea(MonotonicTime, unsigned unfilledArea) override;
    void reportSynchronousScrollingReasonsChanged(MonotonicTime, OptionSet<WebCore::SynchronousScrollingReason>) override;
    void receivedWheelEventWithPhases(WebCore::PlatformWheelEventPhase, WebCore::PlatformWheelEventPhase momentumPhase) override;

    // "Default handling" here refers to sending the event to the web process for synchronous scrolling, and DOM event handling.
    // A C++ reference to a wheel event would make the Swift implementations unsafe; they take none or a copy.
    void willSendEventForDefaultHandling(const WebCore::PlatformWheelEvent&) override { willSendEventForDefaultHandling(); }
    void willSendEventForDefaultHandling();
    void waitForEventDefaultHandlingCompletion(const WebCore::PlatformWheelEvent& wheelEvent) override { waitForCopiedEventDefaultHandlingCompletion(WebCore::PlatformWheelEvent { wheelEvent }); }
    void waitForCopiedEventDefaultHandlingCompletion(WebCore::PlatformWheelEvent);
    void receivedEventAfterDefaultHandling(const WebCore::PlatformWheelEvent& wheelEvent, std::optional<WebCore::WheelScrollGestureState> gestureState) override { receivedCopiedEventAfterDefaultHandling(WebCore::PlatformWheelEvent { wheelEvent }, gestureState); }
    void receivedCopiedEventAfterDefaultHandling(WebCore::PlatformWheelEvent, std::optional<WebCore::WheelScrollGestureState>);

    WebCore::WheelEventHandlingResult handleWheelEventAfterDefaultHandling(const WebCore::PlatformWheelEvent& wheelEvent, std::optional<WebCore::FrameIdentifier> defaultHandlingFrameID, std::optional<WebCore::ScrollingNodeID> targetNodeID, std::optional<WebCore::WheelScrollGestureState> gestureState, bool wasHandled) override { return handleCopiedWheelEventAfterDefaultHandling(WebCore::PlatformWheelEvent { wheelEvent }, defaultHandlingFrameID, targetNodeID, gestureState, wasHandled); }
    // A Swift implementation of a member taking the event by reference is unsafe, so the override passes a copy.
    WebCore::WheelEventHandlingResult handleCopiedWheelEventAfterDefaultHandling(WebCore::PlatformWheelEvent, OptionalFrameIdentifier defaultHandlingFrameID, std::optional<WebCore::ScrollingNodeID>, std::optional<WebCore::WheelScrollGestureState>, bool wasHandled);

    void deferWheelEventTestCompletionForReason(WebCore::ScrollingNodeID, WebCore::WheelEventTestMonitor::DeferReason) override;
    void removeWheelEventTestCompletionDeferralForReason(WebCore::ScrollingNodeID, WebCore::WheelEventTestMonitor::DeferReason) override;

    void hasNodeWithAnimatedScrollChanged(bool) override;
    void setRubberBandingInProgressForNode(WebCore::ScrollingNodeID, bool) override;

    void displayDidRefresh(WebCore::PlatformDisplayID) override;

    // For the blocks this tree sends to the main run loop.
    SWIFT_MAIN_ACTOR SWIFT_RETURNS_UNRETAINED
        static RemoteScrollingCoordinatorProxy* scrollingCoordinatorProxyOnMainRunLoop(const RemoteScrollingTreeMacHandle& handle) { return handle.object().scrollingCoordinatorProxy(); }

    SWIFT_UNSAFE void lockLayersForHitTesting() final WTF_ACQUIRES_LOCK(m_layerHitTestMutex);
    SWIFT_UNSAFE void unlockLayersForHitTesting() final WTF_RELEASES_LOCK(m_layerHitTestMutex);

    // For Swift: takes m_treeLock and holds it until the returned object goes out of scope.
    SCROLLING_UNAVAILABLE_FROM_ASYNC inline RemoteScrollingTreeMacTreeLock lockTreeForWheelEvent();

    // For the blocks this tree sends to the scrolling thread.
    static RefPtr<RemoteScrollingTreeMac> treeOnScrollingThread(const RemoteScrollingTreeMacHandle& handle) { return &handle.object(); }

    // The caller holds m_treeLock: the commit for didCommitTree(), a scrolling node's request for the others.
    SWIFT_UNSAFE bool hasPendingScrollAnimations() const WTF_REQUIRES_LOCK(m_treeLock) { return !m_nodesWithPendingScrollAnimations.isEmpty() || !m_nodesWithPendingKeyboardScrollAnimations.isEmpty(); }
    SWIFT_UNSAFE void setPendingScrollAnimation(WebCore::ScrollingNodeID nodeID, WebCore::RequestedScrollData request) WTF_REQUIRES_LOCK(m_treeLock)
    {
        assertIsHeld(m_treeLock);
        m_nodesWithPendingScrollAnimations.set(nodeID, WTF::move(request));
    }
    SWIFT_UNSAFE void setPendingKeyboardScrollAnimation(WebCore::ScrollingNodeID nodeID, WebCore::RequestedKeyboardScrollData request) WTF_REQUIRES_LOCK(m_treeLock)
    {
        assertIsHeld(m_treeLock);
        m_nodesWithPendingKeyboardScrollAnimations.set(nodeID, WTF::move(request));
    }

    // ScrollingTree's and RemoteScrollingTree's protected members are visible only from their own Swift files, and
    // Swift's super binds to the first class that declares a member, not to a nearer override.
    void addPendingScrollUpdateFromSwift(WebCore::ScrollUpdate update) { addPendingScrollUpdate(WTF::move(update)); }
    // The locked access proves m_treeLock is held.
    void serviceScrollAnimationsFromSwift(const WebCore::ScrollingTreeLockedAccess&, MonotonicTime now) WTF_IGNORES_THREAD_SAFETY_ANALYSIS { serviceScrollAnimations(now); }
    SWIFT_MAIN_ACTOR static void clearNodesWithUserScrollInProgressInRemoteScrollingTreeFromSwift(const RemoteScrollingTreeMacHandle& handle) { handle.object().RemoteScrollingTree::clearNodesWithUserScrollInProgress(); }

    void scrollingTreeNodeWillStartScroll(WebCore::ScrollingNodeID) override;
    void scrollingTreeNodeDidEndScroll(WebCore::ScrollingNodeID) override;
    void clearNodesWithUserScrollInProgress() override;

    void scrollingTreeNodeDidBeginScrollSnapping(WebCore::ScrollingNodeID) override;
    void scrollingTreeNodeDidEndScrollSnapping(WebCore::ScrollingNodeID) override;

    void didAddPendingScrollUpdate() override;

    RefScrollingTreeNode createScrollingTreeNode(WebCore::ScrollingNodeType, WebCore::ScrollingNodeID) override;
    // For Swift, whose super call reaches ScrollingTree's pure virtual member instead of RemoteScrollingTree's.
    RefScrollingTreeNode createRemoteScrollingTreeNode(WebCore::ScrollingNodeType nodeType, WebCore::ScrollingNodeID nodeID) { return RemoteScrollingTree::createScrollingTreeNode(nodeType, nodeID); }

    SWIFT_UNAVAILABLE_IN_SWIFT HashMap<WebCore::ScrollingNodeID, WebCore::RequestedScrollData> m_nodesWithPendingScrollAnimations; // Guarded by m_treeLock but used via call chains that can't be annotated.
    SWIFT_UNAVAILABLE_IN_SWIFT HashMap<WebCore::ScrollingNodeID, WebCore::RequestedKeyboardScrollData> m_nodesWithPendingKeyboardScrollAnimations; // Guarded by m_treeLock but used via call chains that can't be annotated.

    SWIFT_UNAVAILABLE_IN_SWIFT mutable Lock m_layerHitTestMutex;

    SWIFT_UNAVAILABLE_IN_SWIFT Condition m_waitingForBeganEventCondition;
    SWIFT_UNAVAILABLE_IN_SWIFT bool m_receivedBeganEventFromMainThread WTF_GUARDED_BY_LOCK(m_treeLock) { false };
};

using RemoteScrollingTreeMacPendingScrollAnimations = Vector<KeyValuePair<WebCore::ScrollingNodeID, WebCore::RequestedScrollData>>;
using RemoteScrollingTreeMacPendingKeyboardScrollAnimations = Vector<KeyValuePair<WebCore::ScrollingNodeID, WebCore::RequestedKeyboardScrollData>>;

// Holds the tree's m_treeLock for its lifetime, for Swift (WebCore/ScrollingLockedAccess.h), as the C++ Locker did.
// It is not a ScrollingTreeLockedAccess: handleWheelEventWithNode() makes that access itself, and the tree allows one
// at a time. Each member is a call the C++ made under the lock.
class SCROLLING_LOCK_HOLDER_ATTRIBUTES RemoteScrollingTreeMacTreeLock {
    WTF_MAKE_NONCOPYABLE(RemoteScrollingTreeMacTreeLock);
    WTF_FORBID_HEAP_ALLOCATION;
public:
    // Swift imports a noncopyable class only with a move constructor; it traps.
    [[noreturn]] RemoteScrollingTreeMacTreeLock(RemoteScrollingTreeMacTreeLock&& other)
        : m_tree(other.m_tree)
    {
        RELEASE_ASSERT_NOT_REACHED();
    }
    RemoteScrollingTreeMacTreeLock& operator=(RemoteScrollingTreeMacTreeLock&&) = delete;
    RemoteScrollingTreeMacTreeLock() = delete;
    ~RemoteScrollingTreeMacTreeLock() WTF_IGNORES_THREAD_SAFETY_ANALYSIS { m_tree->m_treeLock.unlock(); }

    RefPtr<WebCore::ScrollingTreeFrameScrollingNode> hostedRootNodeForFrame(WebCore::FrameIdentifier frameID) const WTF_IGNORES_THREAD_SAFETY_ANALYSIS { return m_tree->hostedRootNodeForFrame(frameID); }
    RefPtr<WebCore::ScrollingTreeNode> nodeForID(WebCore::ScrollingNodeID nodeID) const { return m_tree->nodeForID(nodeID); }
    RefPtr<WebCore::ScrollingTreeNode> parentOfNode(const WebCore::ScrollingTreeNode& node) const { return node.parent(); }
    bool exchangeAllowLatching(bool allowLatching) const { return m_tree->m_allowLatching.exchange(allowLatching); }
    void setAllowLatching(bool allowLatching) const { m_tree->m_allowLatching = allowLatching; }
    WebCore::WheelEventHandlingResult handleWheelEventWithNode(const WebCore::PlatformWheelEvent& wheelEvent, bool isNonBlocking, WebCore::ScrollingTreeNode* node, WebCore::EventTargeting targeting) const
    {
        OptionSet<WebCore::WheelEventProcessingSteps> processingSteps;
        if (isNonBlocking)
            processingSteps = { WebCore::WheelEventProcessingSteps::AsyncScrolling, WebCore::WheelEventProcessingSteps::NonBlockingDOMEventDispatch };
        return m_tree->handleWheelEventWithNode(wheelEvent, processingSteps, node, targeting);
    }

    // Empties the pending animation maps, in their order.
    RemoteScrollingTreeMacPendingScrollAnimations takePendingScrollAnimations() const WTF_IGNORES_THREAD_SAFETY_ANALYSIS { return copyToVector(std::exchange(m_tree->m_nodesWithPendingScrollAnimations, { })); }
    RemoteScrollingTreeMacPendingKeyboardScrollAnimations takePendingKeyboardScrollAnimations() const WTF_IGNORES_THREAD_SAFETY_ANALYSIS { return copyToVector(std::exchange(m_tree->m_nodesWithPendingKeyboardScrollAnimations, { })); }
    RefPtr<WebCore::ScrollingTreeFrameScrollingNodeMac> rootFrameScrollingNodeMac() const { return dynamicDowncast<WebCore::ScrollingTreeFrameScrollingNodeMac>(m_tree->rootNode()); }

    bool receivedBeganEventFromMainThread() const WTF_IGNORES_THREAD_SAFETY_ANALYSIS { return m_tree->m_receivedBeganEventFromMainThread; }
    void setReceivedBeganEventFromMainThread(bool received) const WTF_IGNORES_THREAD_SAFETY_ANALYSIS { m_tree->m_receivedBeganEventFromMainThread = received; }
    // Waits, releasing the lock meanwhile, until the main thread has received the began event or timeoutTime; returns
    // whether it has.
    WTF_IGNORES_THREAD_SAFETY_ANALYSIS bool waitForBeganEventFromMainThread(MonotonicTime timeoutTime) const
    {
        return m_tree->m_waitingForBeganEventCondition.waitUntil(m_tree->m_treeLock, timeoutTime, [&] {
            assertIsHeld(m_tree->m_treeLock);
            return m_tree->m_receivedBeganEventFromMainThread;
        });
    }
    void notifyReceivedBeganEventFromMainThread() const { m_tree->m_waitingForBeganEventCondition.notifyOne(); }
    // ScrollingTree's protected members are visible only from its own Swift file.
    std::optional<WebCore::WheelScrollGestureState> gestureState() const { return m_tree->gestureState(); }
    void setGestureState(std::optional<WebCore::WheelScrollGestureState> gestureState) const { m_tree->setGestureState(gestureState); }

private:
    friend class RemoteScrollingTreeMac;
    SCROLLING_UNAVAILABLE_FROM_ASYNC explicit RemoteScrollingTreeMacTreeLock(RemoteScrollingTreeMac& tree) WTF_IGNORES_THREAD_SAFETY_ANALYSIS
        : m_tree(tree)
    {
        tree.m_treeLock.lock();
    }

    const Ref<RemoteScrollingTreeMac> m_tree;
};

inline RemoteScrollingTreeMacTreeLock RemoteScrollingTreeMac::lockTreeForWheelEvent() { return RemoteScrollingTreeMacTreeLock { *this }; }

} // namespace WebKit

#endif // PLATFORM(MAC) && ENABLE(UI_SIDE_COMPOSITING)
