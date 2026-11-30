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

#import "config.h"
#import "RemoteLayerTreeInteractionRegionLayers.h"

#if ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)

#import "PlatformCALayerRemote.h"
#import "RealitySystemSupportSPI.h"
#import "RemoteLayerTreeHost.h"
#import "RemoteLayerTreeInteractionRegionShims.h"
#import <WebCore/WebActionDisablingCALayerDelegate.h>
#import <wtf/SoftLinking.h>

SOFT_LINK_PRIVATE_FRAMEWORK_OPTIONAL(RealitySystemSupport)
SOFT_LINK_CLASS_OPTIONAL(RealitySystemSupport, RCPGlowEffectLayer)
SOFT_LINK_CONSTANT_MAY_FAIL(RealitySystemSupport, RCPAllowedInputTypesUserInfoKey, const NSString *)

namespace WebKit {
using namespace WebCore;

RCPRemoteEffectInputTypes interactionRegionInputTypes = RCPRemoteEffectInputTypesAll ^ RCPRemoteEffectInputTypePointer;

} // namespace WebKit

Class WKInteractionRegionGlowLayerClass()
{
    return getRCPGlowEffectLayerClassSingleton();
}

NSDictionary *WKInteractionRegionEffectUserInfo()
{
    static NeverDestroyed<RetainPtr<NSDictionary>> interactionRegionEffectUserInfo;
    static bool cached = false;
    if (!cached) {
        if (canLoadRCPAllowedInputTypesUserInfoKey())
            interactionRegionEffectUserInfo.get() = @{ getRCPAllowedInputTypesUserInfoKeySingleton(): @(WebKit::interactionRegionInputTypes) };
        cached = true;
    }
    return interactionRegionEffectUserInfo.get().get();
}

void WKInteractionRegionConfigureGlowLayer(CALayer *layer, float brightnessMultiplier, NSString *groupName, NSDictionary *userInfo)
{
    [(RCPGlowEffectLayer *)layer setBrightnessMultiplier:brightnessMultiplier forInputTypes:WebKit::interactionRegionInputTypes];
    [(RCPGlowEffectLayer *)layer setEffectGroupConfigurator:^void(CARemoteEffectGroup *group)
    {
        group.groupName = groupName;
        group.matched = YES;
        group.userInfo = userInfo;
    }];
}

void WKInteractionRegionSetGlowLayerPhotoContentHint(CALayer *layer, BOOL isPhoto)
{
    [(RCPGlowEffectLayer *)layer setContentRenderingHints:isPhoto ? RCPGlowEffectContentRenderingHintPhoto : 0];
}

void WKInteractionRegionConfigureGuardLayer(CALayer *layer, NSString *groupName, NSDictionary *userInfo)
{
    CARemoteEffectGroup *group = [CARemoteEffectGroup groupWithEffects:@[]];
    group.groupName = groupName;
    group.matched = YES;
    group.userInfo = userInfo;
    layer.remoteEffects = @[ group ];
}

void WKInteractionRegionSetHitTestsAsOpaque(CALayer *layer)
{
    [layer setHitTestsAsOpaque:YES];
}

namespace WebKit {

void updateLayersForInteractionRegions(RemoteLayerTreeNode& node, RemoteLayerTreeHost* host)
{
    ASSERT(node.uiView());

    if (node.eventRegion().interactionRegions().isEmpty() || !node.uiView()) {
        node.removeInteractionRegionsContainer();
        return;
    }

    // A layer without a visible rect shows none of its regions.
    auto visibleRect = node.visibleRect();
    InteractionRegionLayers::update({ node.ensureInteractionRegionsContainer(), node.eventRegion().interactionRegions(), visibleRect ? *visibleRect : FloatRect { }, host });
}

void updateLayersForInteractionRegions(CALayer *container, const Vector<WebCore::InteractionRegion>& interactionRegions, const FloatRect& visibleRect, RemoteLayerTreeHost* host)
{
    InteractionRegionLayers::update({ container, interactionRegions, visibleRect, host });
}

} // namespace WebKit

#endif // ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)
