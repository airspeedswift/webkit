/*
 * Copyright (C) 2012-2023 Apple Inc. All rights reserved.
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

#include "DrawingAreaProxy.h"
#include "ImageBufferSetIdentifier.h"
#include "RemoteLayerTreeHost.h"
#include "TransactionID.h"
#include <WebCore/AnimationFrameRate.h>
#include <WebCore/FloatPoint.h>
#include <WebCore/IntPoint.h>
#include <WebCore/IntSize.h>
#include <WebCore/PageIdentifier.h>
#include <wtf/RefCounted.h>
#include <wtf/WeakHashMap.h>

OBJC_CLASS WKRemoteLayerTreeDrawingAreaState;

namespace WebKit {

class RemoteLayerTreeTransaction;
class RemotePageDrawingAreaProxy;
class RemoteScrollingCoordinatorProxy;
class RemoteScrollingCoordinatorTransaction;
struct EditorState;
struct MainFrameData;
struct PageData;
struct RemoteLayerTreeCommitBundle;

#if ENABLE(THREADED_ANIMATIONS)
class RemoteAnimationStack;
class RemoteAnimationTimeline;
// Swift spells a RefPtr<const T> result through a name.
using RemoteAnimationStackConstPtr = RefPtr<const RemoteAnimationStack>;
#endif

// What takeCommitAndApplyPageState() found: a commit to drop, or one to carry on with, and whether its display refresh had been delayed.
enum class CommitLayerTreeDisposition : uint8_t {
    Dropped,
    NotDelayed,
    Delayed,
};

enum class PendingCommitMessage : uint8_t {
    NotifyPendingCommitLayerTree,
    NotifyFlushingLayerTree,
    CommitLayerTree,
};

using ProcessIdentifierVector = Vector<WebCore::ProcessIdentifier>;
using WebProcessProxyVector = Vector<Ref<WebProcessProxy>>;
using OptionalMainFrameData = std::optional<MainFrameData>;

} // namespace WebKit

namespace WebKit {

class SWIFT_PRIVATE_FILEID("WebKit/RemoteLayerTreeDrawingAreaProxy.swift") __attribute__((swift_attr("~Sendable"))) RemoteLayerTreeDrawingAreaProxy : public DrawingAreaProxy, public RefCounted<RemoteLayerTreeDrawingAreaProxy> {
    WTF_MAKE_TZONE_ALLOCATED(RemoteLayerTreeDrawingAreaProxy);
    WTF_MAKE_NONCOPYABLE(RemoteLayerTreeDrawingAreaProxy);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(RemoteLayerTreeDrawingAreaProxy);
public:
    // For contents committed by a process other than the layer's owner, which the caller must have
    // checked may set them.
    void setLayerContentsFromAnotherProcess(WebCore::PlatformLayerIdentifier, RemoteLayerBackingStoreProperties&&);

    bool startDisplayOnlyImage(RemoteSnapshotIdentifier);
    bool completeDisplayOnlyImage(RemoteSnapshotIdentifier, ImageBufferBackendHandle&&);
    void releaseDisplayOnlyImage(RemoteSnapshotIdentifier);

    virtual ~RemoteLayerTreeDrawingAreaProxy();

    SWIFT_UNSAFE void ref() const final { RefCounted::ref(); }
    SWIFT_UNSAFE void deref() const final { RefCounted::deref(); }

    const RemoteLayerTreeHost& remoteLayerTreeHost() const { return *m_remoteLayerTreeHost; }
    SWIFT_UNSAFE std::unique_ptr<RemoteLayerTreeHost> detachRemoteLayerTreeHost();

#if ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)
    void updateDeferredInteractionRegions();
#endif

    virtual Ref<RemoteScrollingCoordinatorProxy> createScrollingCoordinatorProxy() const = 0;

    // Swift can override only a member its direct base declares; RemoteLayerTreeDrawingAreaProxyMac overrides these.
    void colorSpaceDidChange() override { DrawingAreaProxy::colorSpaceDidChange(); }
#if PLATFORM(MAC)
    void didChangeViewExposedRect() override { DrawingAreaProxy::didChangeViewExposedRect(); }
#endif
    WTF::MachSendRight createFence() override;

    void acceleratedAnimationDidStart(WebCore::PlatformLayerIdentifier, const String& key, MonotonicTime startTime);
    void acceleratedAnimationDidEnd(WebCore::PlatformLayerIdentifier, const String& key);

    NODELETE TransactionID nextMainFrameLayerTreeTransactionID() const;
    NODELETE TransactionID lastCommittedMainFrameLayerTreeTransactionID() const;

    virtual void didRefreshDisplay();
    virtual bool displayLinkWantsHighFrameRateForTesting() const { return false; };

    // True while this layer's transform is the page scale owned by the UI process (unified macOS zoom).
    // RemoteLayerTreePropertyApplier has to leave the committed transform alone in that case.
    virtual bool ownsTransformOfLayer(WebCore::PlatformLayerIdentifier) const { return false; }

    // Likewise for the position, which the scrolling thread writes scaled by the page scale while the web
    // process commits it unscaled. See RenderLayerCompositor::updateScrollLayerPosition().
    virtual bool ownsPositionOfLayer(WebCore::PlatformLayerIdentifier) const { return false; }

    bool hasDebugIndicator() const { return !!m_debugIndicatorLayerTreeHost; }

    RetainPtr<CALayer> layerWithIDForTesting(WebCore::PlatformLayerIdentifier) const;

    void viewWillStartLiveResize() final;
    void viewWillEndLiveResize() final;

#if ENABLE(THREADED_ANIMATIONS)
    void updateTimelinesRegistration(WebCore::ProcessIdentifier, const WebCore::AcceleratedTimelinesUpdate&, MonotonicTime);
    RefPtr<const RemoteAnimationTimeline> timeline(const TimelineID&) const;
    RemoteAnimationStackConstPtr animationStackForNodeWithIDForTesting(WebCore::PlatformLayerIdentifier) const;
#endif

    // For testing.
    unsigned countOfTransactionsWithNonEmptyLayerChanges() const { return m_countOfTransactionsWithNonEmptyLayerChanges; }

#if ENABLE(TOUCH_EVENT_REGIONS)
    WebCore::TrackingType eventTrackingTypeForPoint(WebCore::EventTrackingRegions::EventType, WebCore::IntPoint);
#endif

    void drawSlowFrameIndicator(CGContextRef);

    bool allowMultipleCommitLayerTreePending();

    // Testing: the main frame's process, then the remote pages' processes by identifier.
    WebProcessProxyVector processesForTesting();
    std::optional<TransactionID> committedLayerTreeTransactionIDForTesting(IPC::Connection&);
    // Commits `bundle` as the web process would have sent it. With `primePendingCommit` the process's pending commit is
    // replaced by one awaiting this bundle's transaction, as notifyPendingCommitLayerTree and notifyFlushingLayerTree
    // would have left it; without, the state is left as it is and commitLayerTree's checks decide.
    void commitLayerTreeForTesting(IPC::Connection&, RemoteLayerTreeCommitBundle&&, RemoteLayerTreeFullState&&, HashMap<ImageBufferSetIdentifier, std::unique_ptr<BufferSetBackendHandle>>&&, bool primePendingCommit);
    String commitStateForTestingAsText();

#if PLATFORM(MAC)
    // WebPageProxy returns the banner layers autoreleased; these return them retained, so that the Swift
    // that reads them on every commit does not add them to the autorelease pool.
    RetainPtr<CALayer> headerBannerLayer() const;
    RetainPtr<CALayer> footerBannerLayer() const;
#endif

protected:
    RemoteLayerTreeDrawingAreaProxy(WebPageProxy&, WebProcessProxy&);

    void updateDebugIndicatorPosition();

    bool shouldCoalesceVisualEditorStateUpdates() const override { return true; }

    IPC::Connection* connectionForIdentifier(WebCore::ProcessIdentifier);
    void forEachProcess(NOESCAPE const Function<void(WebProcessProxy&)>&);

    std::unique_ptr<RemoteLayerTreeHost> m_remoteLayerTreeHost;
    bool m_needsDisplayRefreshCallbacksForDrawing { false };
private:

    SWIFT_MAIN_ACTOR void remotePageProcessDidTerminate(WebCore::ProcessIdentifier) final;
    void sizeDidChange() final;
    void deviceScaleFactorDidChange(CompletionHandler<void()>&&) final;
    void minimumSizeForAutoLayoutDidChange() final;
    void sizeToContentAutoSizeMaximumSizeDidChange() final;
    void didUpdateGeometry();
    std::span<IPC::ReceiverName> messageReceiverNames() const final;

    virtual void scheduleDisplayRefreshCallbacks() { }
    virtual void pauseDisplayRefreshCallbacks() { }

    virtual void dispatchSetObscuredContentInsets() { }

    float indicatorScale(WebCore::IntSize contentsSize) const;
    void updateDebugIndicator() final;
    void updateDebugIndicator(WebCore::IntSize contentsSize, bool rootLayerChanged, float scale, WebCore::IntPoint scrollPosition);
    void initializeDebugIndicator();

    void initializeSlowFrameIndicator();
    void updateSlowFrameIndicator();

    void waitForDidUpdateActivityState(ActivityStateChangeID) final;
    void hideContentUntilPendingUpdate() final;
    SWIFT_MAIN_ACTOR void hideContentUntilAnyUpdate() final;
    bool hasVisibleContent() const final;

    WebCore::FloatPoint indicatorLocation() const;

    void addRemotePageDrawingAreaProxy(RemotePageDrawingAreaProxy&) final;
    void removeRemotePageDrawingAreaProxy(RemotePageDrawingAreaProxy&) final;

    // IPC::MessageReceiver
    void didReceiveMessage(IPC::Connection&, IPC::Decoder&) final;

    // Message handlers
    // FIXME(site-isolation): We really want a Connection parameter to all of these (including
    // on the DrawingAreaProxy base class), and make sure we filter them
    // appropriately. Can we enforce that?

    // FIXME(site-isolation): We currently allow this from any subframe process and it overwrites
    // the main frame's request. We should either ignore subframe requests, or
    // properly track all the requested and filter displayDidRefresh callback rates
    // per-frame.
    virtual void setPreferredFramesPerSecond(IPC::Connection&, WebCore::FramesPerSecond) { }

    void notifyPendingCommitLayerTree(IPC::Connection&, std::optional<TransactionID>, WebCore::PageIdentifier);
    void notifyFlushingLayerTree(IPC::Connection&, TransactionID, WebCore::PageIdentifier);
    void commitLayerTree(IPC::Connection&, const RemoteLayerTreeCommitBundle&, RemoteLayerTreeFullState&&, HashMap<ImageBufferSetIdentifier, std::unique_ptr<BufferSetBackendHandle>>&&);
    // The parts of commitLayerTree that Swift implements, which take the page it holds.
    SWIFT_MAIN_ACTOR void commitLayerTreeTransaction(WebPageProxy&, IPC::Connection&, const RemoteLayerTreeTransaction&, const RemoteScrollingCoordinatorTransaction&, OptionalMainFrameData, PageData, TransactionID);
    CommitLayerTreeDisposition takeCommitAndApplyPageState(WebPageProxy*, IPC::Connection&, TransactionID, std::optional<EditorState>, OptionalMainFrameData, PageData);
    void replyToCommitLayerTreeCallbacks(WebPageProxy&, IPC::Connection&, PageData);
    void finishCommitLayerTree(WebPageProxy&, IPC::Connection&, bool completedCommitWasDelayed, MonotonicTime startTime);
    // Swift cannot call the reply handler's CompletionHandler, nor use the signpost macro.
    static void replyToTransactionCallback(IPC::Connection&, IPC::AsyncReplyID);
    void emitSlowFrameSignpost();
#if HAVE(NSREFRESHCONTROLLER)
    void updateTopScrollStretch(RemoteScrollingCoordinatorProxy&);
    // Swift cannot call the page client, whose header it does not import.
    static void topScrollStretchDidChange(WebPageProxy&, float);
#endif
#if ENABLE(OVERLAY_REGIONS_IN_EVENT_REGION)
    // FIXME: Remove when Swift imports RemoteLayerTreeTransaction's lifetime-bound changedLayerProperties() and destroyedLayers().
    void updateOverlayRegions(RemoteScrollingCoordinatorProxy&, const RemoteLayerTreeTransaction&);
#endif
    virtual void didCommitLayerTree(IPC::Connection&, const RemoteLayerTreeTransaction&, const RemoteScrollingCoordinatorTransaction&, const std::optional<MainFrameData>&, const TransactionID&) { }
    void configureDebugIndicatorLayers();
    void configureSlowFrameIndicatorLayer();

    void asyncSetLayerContents(IPC::Connection&, WebCore::PlatformLayerIdentifier, RemoteLayerBackingStoreProperties&&);

    void sendUpdateGeometry();

    bool m_isWaitingForDidUpdateGeometry { false };

    void didRefreshDisplay(IPC::Connection*);
    bool maybePauseDisplayRefreshCallbacks();

    // Parts of the message handlers that use the commit state, which Swift holds.
    bool validateCommitLayerTree(IPC::Connection&, WebCore::PageIdentifier, TransactionID, bool hasMainFrameData);
    // FIXME: Find the commit state from the connection in Swift once a member implementation no longer retains self and its parameters across its C++ calls (rdar://191135319).
    // 0 is the page's own process.
    uint64_t remotePageProcessIdentifier(const IPC::Connection&) const;
    void primePendingCommitForTesting(uint64_t remotePageProcessIdentifier, TransactionID);
    OptionalTransactionID committedLayerTreeTransactionIDOfProcessForTesting(uint64_t remotePageProcessIdentifier);
    ProcessIdentifierVector remotePageProcessIdentifiers() const;
    void addRemotePageProcessState(WebCore::ProcessIdentifier, WebCore::PageIdentifier);
    void removeRemotePageProcessState(WebCore::ProcessIdentifier);

    // Swift cannot name the message types of Connection's send and wait templates.
    IPC::Error sendDisplayDidRefresh(IPC::Connection&);
    // FIXME: Send from Swift once a member implementation no longer retains self and its parameters across its C++ calls (rdar://191135319).
    IPC::Error sendDisplayDidRefreshToProcess(WebProcessProxy&);
    IPC::Error waitForPendingCommitMessage(IPC::Connection&, PendingCommitMessage, Seconds timeout);
    // Swift would count a reference to the web process to ask it.
    bool isWebProcessConnection(const IPC::Connection&) const;

    // Out of line, so that the Objective-C return is not inlined into Swift's callers.
    WKRemoteLayerTreeDrawingAreaState *state() const RETURNS_NONNULL;
    // Swift does not see through unique_ptr.
    RemoteLayerTreeHost* remoteLayerTreeHostIfExists() const { return m_remoteLayerTreeHost.get(); }
    RemoteLayerTreeHost* debugIndicatorLayerTreeHost() const { return m_debugIndicatorLayerTreeHost.get(); }
    // Swift does not see the members of Identified.
    DrawingAreaIdentifier drawingAreaIdentifier() const { return identifier(); }
    const RetainPtr<WKRemoteLayerTreeDrawingAreaState> m_state;

    WebCore::IntSize m_lastSentSize;
    WebCore::IntSize m_lastSentMinimumSizeForAutoLayout;
    WebCore::IntSize m_lastSentSizeToContentAutoSizeMaximumSize;

    const std::unique_ptr<RemoteLayerTreeHost> m_debugIndicatorLayerTreeHost;
    const RetainPtr<CALayer> m_tileMapHostLayer;
    const RetainPtr<CALayer> m_exposedRectIndicatorLayer;

    const RetainPtr<CALayer> m_slowFrameIndicatorLayer;

    Markable<IPC::AsyncReplyID> m_replyForUnhidingContent;
    bool m_hasDetachedRootLayer { false };

    ActivityStateChangeID m_activityStateChangeID { ActivityStateChangeAsynchronous };

    unsigned m_countOfTransactionsWithNonEmptyLayerChanges { 0 };
} SWIFT_SHARED_REFERENCE(.ref, .deref) SWIFT_RETURNED_AS_UNRETAINED_BY_DEFAULT;

} // namespace WebKit

SPECIALIZE_TYPE_TRAITS_DRAWING_AREA_PROXY(RemoteLayerTreeDrawingAreaProxy, DrawingAreaType::RemoteLayerTree)
