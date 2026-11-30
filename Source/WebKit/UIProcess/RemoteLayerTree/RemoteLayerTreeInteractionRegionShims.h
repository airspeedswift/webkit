/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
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

// The RealitySystemSupport and CoreAnimation SPI the interaction region layers use, for Swift: QuartzCoreSPI.h
// declares nothing when it is built as a module, and RealitySystemSupport is soft-linked in
// RemoteLayerTreeInteractionRegionLayers.mm, which defines these.

#import <QuartzCore/QuartzCore.h>

NS_HEADER_AUDIT_BEGIN(nullability, sendability)

#ifdef __cplusplus
extern "C" {
#endif

// RealitySystemSupport's glow effect layer class, or nil when it cannot be loaded.
Class _Nullable WKInteractionRegionGlowLayerClass(void);
// The remote effect user info that allows every input type but the pointer, made once; nil when the key cannot be loaded.
NSDictionary * _Nullable WKInteractionRegionEffectUserInfo(void);
// For a glow effect layer: its brightness for the interaction region input types, and its effect group.
void WKInteractionRegionConfigureGlowLayer(CALayer *, float brightnessMultiplier, NSString *groupName, NSDictionary * _Nullable userInfo);
void WKInteractionRegionSetGlowLayerPhotoContentHint(CALayer *, BOOL isPhoto);
void WKInteractionRegionConfigureGuardLayer(CALayer *, NSString *groupName, NSDictionary * _Nullable userInfo);
void WKInteractionRegionSetHitTestsAsOpaque(CALayer *);

#ifdef __cplusplus
}
#endif

NS_HEADER_AUDIT_END(nullability, sendability)

#endif // ENABLE(GAZE_GLOW_FOR_INTERACTION_REGIONS)
