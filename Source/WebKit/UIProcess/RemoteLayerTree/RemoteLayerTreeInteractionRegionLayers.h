/*
 * Copyright (C) 2022 Apple Inc. All rights reserved.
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

#if ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)

#include "RemoteLayerTreeHost.h"
#include "RemoteLayerTreeNode.h"
#include "RemoteLayerTreeTransaction.h"
#include <wtf/CheckedPtr.h>
#include <wtf/HashMap.h>

namespace WebKit {

void updateLayersForInteractionRegions(RemoteLayerTreeNode&, RemoteLayerTreeHost* = nullptr);

// Keeps the glow layers in `container` in sync with `interactionRegions`, which are in its coordinates. Only the regions
// that intersect `visibleRect` get a layer. The model process uses this for the layers it draws in a portal scene.
void updateLayersForInteractionRegions(CALayer *container, const Vector<WebCore::InteractionRegion>& interactionRegions, const WebCore::FloatRect& visibleRect, RemoteLayerTreeHost* = nullptr);

// One update of a container's region layers, which Swift implements (RemoteLayerTreeInteractionRegionLayers.swift). A
// function Swift implements cannot take an Objective-C object, so it takes its inputs as this value, which owns them.
// The region layers' class and remote effects (soft-linked RealitySystemSupport) and the layer SPI are reached through
// RemoteLayerTreeInteractionRegionShims.h.
struct InteractionRegionLayers {
    static void update(InteractionRegionLayers);
    size_t regionCount() const { return regions.size(); }
    WebCore::InteractionRegion region(size_t index) const { return regions[index]; }


    RetainPtr<CALayer> container;
    Vector<WebCore::InteractionRegion> regions;
    WebCore::FloatRect visibleRect;
    CheckedPtr<RemoteLayerTreeHost> host;
};

} // namespace WebKit

#endif
