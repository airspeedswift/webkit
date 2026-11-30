/*
 * Copyright (C) 2013-2023 Apple Inc. All rights reserved.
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

#include "RemoteLayerTreeNode.h"
#include "RemoteLayerTreeTransaction.h"

namespace WebKit {

class RemoteLayerTreeHost;

class SWIFT_PRIVATE_FILEID("WebKit/RemoteLayerTreePropertyApplier.swift") RemoteLayerTreePropertyApplier {
public:
    // Swift's applyRemoteLayerTreePropertiesToLayer() applies them; this is for the web process's C++.
    static void applyPropertiesToLayer(CALayer *, RemoteLayerTreeNode*, RemoteLayerTreeHost*, const LayerProperties&);

    // For Swift's applyRemoteLayerTreePropertiesToLayer(), each inside an Objective-C exception handler, returning false
    // if one was raised. Swift does not read the effects list, and CoreMaterial does not import into Swift.
    static bool applyBackingStoreToNode(RemoteLayerTreeNode&, RemoteLayerTreeHost*, const LayerProperties&);
    static bool applyFiltersToLayer(CALayer *, const LayerProperties&, bool backdropRootIsOpaque);
    // FIXME: Set the name from Swift once an NSString * property of an Objective-C class (CALayer.name) no longer imports as a bridged Swift String?.
    static void applyNameToLayer(CALayer *, const LayerProperties&);
#if ENABLE(THREADED_ANIMATIONS)
    static bool applyAcceleratedEffectsToNode(RemoteLayerTreeNode&, RemoteLayerTreeHost&, const LayerProperties&);
#endif
#if HAVE(RUBBER_BANDING)
    static bool applyCustomAppearanceToLayer(CALayer *, const LayerProperties&);
#endif
#if HAVE(CORE_MATERIAL)
    static bool applyAppleVisualEffectToLayer(CALayer *, RemoteLayerTreeNode*, const LayerProperties&);
#endif
#if HAVE(AVKIT) && PLATFORM(IOS_FAMILY)
    // The player layer of the node's video view, or the layer itself. WKVideoView's playerLayer is main-actor-isolated
    // in Swift, and the web process's C++ also applies properties.
    static CALayer *videoGravityLayer(CALayer *, RemoteLayerTreeNode*);
#endif
    // For the host's applyPropertiesAfterMask(), each inside an Objective-C exception handler, returning false if one
    // was raised. configureSeparatedLayer() does not import into Swift.
#if HAVE(CORE_ANIMATION_SEPARATED_LAYERS)
    static bool applySeparatedPropertiesToNode(RemoteLayerTreeNode&, const LayerProperties&);
#endif
#if PLATFORM(IOS_FAMILY)
    static bool applyPropertiesToUIView(UIView *, const LayerProperties&);
#endif
};

} // namespace WebKit
