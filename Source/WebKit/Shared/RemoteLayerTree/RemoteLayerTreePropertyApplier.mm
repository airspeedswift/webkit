/*
 * Copyright (C) 2013-2021 Apple Inc. All rights reserved.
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
#import "RemoteLayerTreePropertyApplier.h"

#import "Logging.h"
#import "PlatformCALayerRemote.h"
#import "RemoteLayerTreeDrawingAreaProxy.h"
#import "RemoteLayerTreeHost.h"
#import "RemoteLayerTreeInteractionRegionLayers.h"
#import "WKVideoView.h"
#import "WebKit-Swift.h"
#import "WebPageProxy.h"
#import <QuartzCore/QuartzCore.h>
#import <WebCore/ContentsFormatCocoa.h>
#import <WebCore/GraphicsLayerEnums.h>
#import <WebCore/MediaPlayerEnumsCocoa.h>
#import <WebCore/PlatformCAFilters.h>
#import <WebCore/ScrollbarThemeMac.h>
#import <WebCore/WebCoreCALayerExtras.h>
#import <pal/spi/cocoa/QuartzCoreSPI.h>
#import <wtf/BlockObjCExceptions.h>
#import <wtf/cocoa/TypeCastsCocoa.h>
#import <wtf/cocoa/VectorCocoa.h>

#if HAVE(CORE_ANIMATION_SEPARATED_LAYERS)
#import "WKSeparatedImageView.h"

#if USE(APPLE_INTERNAL_SDK)
#import <WebKitAdditions/SeparatedLayerAdditions.h>
#else
static void configureSeparatedLayer(CALayer *) { }
#endif

#endif // HAVE(CORE_ANIMATION_SEPARATED_LAYERS)

#if PLATFORM(IOS_FAMILY)
#import "RemoteLayerTreeViews.h"
#import <UIKit/UIView.h>
#import <UIKitSPI.h>
#endif

#if HAVE(MATERIAL_HOSTING)
#import "WKMaterialHostingSupport.h"
#endif

#if HAVE(CORE_MATERIAL)
#import <pal/cocoa/CoreMaterialSoftLink.h>
#endif


namespace WebKit {
using namespace WebCore;

#if HAVE(CORE_MATERIAL)

static MTCoreMaterialRecipe materialRecipeForAppleVisualEffect(AppleVisualEffect effect, AppleVisualEffectData::ColorScheme colorScheme)
{
    bool isDark = colorScheme == AppleVisualEffectData::ColorScheme::Dark;

    switch (effect) {
    case AppleVisualEffect::BlurUltraThinMaterial:
        return isDark ? PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformContentUltraThinDarkSingleton() : PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformContentUltraThinLightSingleton();
    case AppleVisualEffect::BlurThinMaterial:
        return isDark ? PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformContentThinDarkSingleton() : PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformContentThinLightSingleton();
    case AppleVisualEffect::BlurMaterial:
        return isDark ? PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformContentDarkSingleton() : PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformContentLightSingleton();
    case AppleVisualEffect::BlurThickMaterial:
        return isDark ? PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformContentThickDarkSingleton() : PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformContentThickLightSingleton();
    case AppleVisualEffect::BlurChromeMaterial:
        return isDark ? PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformChromeDarkSingleton() : PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformChromeLightSingleton();
    case AppleVisualEffect::None:
        return PAL::get_CoreMaterial_MTCoreMaterialRecipeNoneSingleton();
#if HAVE(MATERIAL_HOSTING)
    case AppleVisualEffect::GlassMaterial:
    case AppleVisualEffect::GlassClearMaterial:
    case AppleVisualEffect::GlassSubduedMaterial:
    case AppleVisualEffect::GlassMediaControlsMaterial:
    case AppleVisualEffect::GlassSubduedMediaControlsMaterial:
#endif
    case AppleVisualEffect::VibrancyLabel:
    case AppleVisualEffect::VibrancySecondaryLabel:
    case AppleVisualEffect::VibrancyTertiaryLabel:
    case AppleVisualEffect::VibrancyQuaternaryLabel:
    case AppleVisualEffect::VibrancyFill:
    case AppleVisualEffect::VibrancySecondaryFill:
    case AppleVisualEffect::VibrancyTertiaryFill:
    case AppleVisualEffect::VibrancySeparator:
        ASSERT_NOT_REACHED();
        return nil;
    }
}

static MTCoreMaterialVisualStyle materialVisualStyleForAppleVisualEffect(AppleVisualEffect effect)
{
    switch (effect) {
    case AppleVisualEffect::VibrancyLabel:
    case AppleVisualEffect::VibrancyFill:
        return PAL::get_CoreMaterial_MTCoreMaterialVisualStylePrimarySingleton();
    case AppleVisualEffect::VibrancySecondaryLabel:
    case AppleVisualEffect::VibrancySecondaryFill:
        return PAL::get_CoreMaterial_MTCoreMaterialVisualStyleSecondarySingleton();
    case AppleVisualEffect::VibrancyTertiaryLabel:
    case AppleVisualEffect::VibrancyTertiaryFill:
        return PAL::get_CoreMaterial_MTCoreMaterialVisualStyleTertiarySingleton();
    case AppleVisualEffect::VibrancyQuaternaryLabel:
        return PAL::get_CoreMaterial_MTCoreMaterialVisualStyleQuaternarySingleton();
    case AppleVisualEffect::VibrancySeparator:
        return PAL::get_CoreMaterial_MTCoreMaterialVisualStyleSeparatorSingleton();
    case AppleVisualEffect::None:
    case AppleVisualEffect::BlurUltraThinMaterial:
    case AppleVisualEffect::BlurThinMaterial:
    case AppleVisualEffect::BlurMaterial:
    case AppleVisualEffect::BlurThickMaterial:
    case AppleVisualEffect::BlurChromeMaterial:
#if HAVE(MATERIAL_HOSTING)
    case AppleVisualEffect::GlassMaterial:
    case AppleVisualEffect::GlassClearMaterial:
    case AppleVisualEffect::GlassSubduedMaterial:
    case AppleVisualEffect::GlassMediaControlsMaterial:
    case AppleVisualEffect::GlassSubduedMediaControlsMaterial:
#endif
        ASSERT_NOT_REACHED();
        return nil;
    }
}

static MTCoreMaterialVisualStyleCategory materialVisualStyleCategoryForAppleVisualEffect(AppleVisualEffect effect)
{
    switch (effect) {
    case AppleVisualEffect::VibrancyLabel:
    case AppleVisualEffect::VibrancySecondaryLabel:
    case AppleVisualEffect::VibrancyTertiaryLabel:
    case AppleVisualEffect::VibrancyQuaternaryLabel:
        return PAL::get_CoreMaterial_MTCoreMaterialVisualStyleCategoryStrokeSingleton();
    case AppleVisualEffect::VibrancyFill:
    case AppleVisualEffect::VibrancySecondaryFill:
    case AppleVisualEffect::VibrancyTertiaryFill:
    case AppleVisualEffect::VibrancySeparator:
        return PAL::get_CoreMaterial_MTCoreMaterialVisualStyleCategoryFillSingleton();
    case AppleVisualEffect::None:
    case AppleVisualEffect::BlurUltraThinMaterial:
    case AppleVisualEffect::BlurThinMaterial:
    case AppleVisualEffect::BlurMaterial:
    case AppleVisualEffect::BlurThickMaterial:
    case AppleVisualEffect::BlurChromeMaterial:
#if HAVE(MATERIAL_HOSTING)
    case AppleVisualEffect::GlassMaterial:
    case AppleVisualEffect::GlassClearMaterial:
    case AppleVisualEffect::GlassSubduedMaterial:
    case AppleVisualEffect::GlassMediaControlsMaterial:
    case AppleVisualEffect::GlassSubduedMediaControlsMaterial:
#endif
        ASSERT_NOT_REACHED();
        return nil;
    }
}

#if HAVE(MATERIAL_HOSTING)

NODELETE static WKHostedMaterialEffectType hostedMaterialEffectTypeForAppleVisualEffect(AppleVisualEffect effect)
{
    switch (effect) {
    case AppleVisualEffect::GlassMaterial:
        return WKHostedMaterialEffectTypeGlass;
    case AppleVisualEffect::GlassClearMaterial:
        return WKHostedMaterialEffectTypeClearGlass;
    case AppleVisualEffect::GlassSubduedMaterial:
        return WKHostedMaterialEffectTypeSubduedGlass;
    case AppleVisualEffect::GlassMediaControlsMaterial:
        return WKHostedMaterialEffectTypeMediaControlsGlass;
    case AppleVisualEffect::GlassSubduedMediaControlsMaterial:
        return WKHostedMaterialEffectTypeSubduedMediaControlsGlass;
    case AppleVisualEffect::None:
    case AppleVisualEffect::BlurUltraThinMaterial:
    case AppleVisualEffect::BlurThinMaterial:
    case AppleVisualEffect::BlurMaterial:
    case AppleVisualEffect::BlurThickMaterial:
    case AppleVisualEffect::BlurChromeMaterial:
    case AppleVisualEffect::VibrancyLabel:
    case AppleVisualEffect::VibrancySecondaryLabel:
    case AppleVisualEffect::VibrancyTertiaryLabel:
    case AppleVisualEffect::VibrancyQuaternaryLabel:
    case AppleVisualEffect::VibrancyFill:
    case AppleVisualEffect::VibrancySecondaryFill:
    case AppleVisualEffect::VibrancyTertiaryFill:
    case AppleVisualEffect::VibrancySeparator:
        ASSERT_NOT_REACHED();
        return WKHostedMaterialEffectTypeNone;
    }
}

NODELETE static WKHostedMaterialColorScheme hostedMaterialColorSchemeForAppleVisualEffectData(const AppleVisualEffectData& data)
{
    switch (data.colorScheme) {
    case AppleVisualEffectData::ColorScheme::Light:
        return WKHostedMaterialColorSchemeLight;
    case AppleVisualEffectData::ColorScheme::Dark:
        return WKHostedMaterialColorSchemeDark;
    }
}

#endif

static void applyVisualStylingToLayer(CALayer *layer, const AppleVisualEffectData& effectData)
{
    RetainPtr recipe = materialRecipeForAppleVisualEffect(effectData.contextEffect, effectData.colorScheme);
    if ([recipe isEqualToString:PAL::get_CoreMaterial_MTCoreMaterialRecipeNoneSingleton()]) {
        bool isDark = effectData.colorScheme == AppleVisualEffectData::ColorScheme::Dark;
#if PLATFORM(VISION)
        recipe = isDark ? PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformContentUltraThinDarkSingleton() : PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformContentUltraThinLightSingleton();
#else
        recipe = isDark ? PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformContentThickDarkSingleton() : PAL::get_CoreMaterial_MTCoreMaterialRecipePlatformContentThickLightSingleton();
#endif
    }

    // Despite the name, MTVisualStylingCreateDictionaryRepresentation returns an autoreleased object.
    SUPPRESS_RETAINPTR_CTOR_ADOPT RetainPtr visualStylingDescription = PAL::softLink_CoreMaterial_MTVisualStylingCreateDictionaryRepresentation(recipe.get(), materialVisualStyleCategoryForAppleVisualEffect(effectData.effect), materialVisualStyleForAppleVisualEffect(effectData.effect), nil);

    RetainPtr<NSArray<NSDictionary<NSString *, id> *>> filterDescriptionsArray = dynamic_objc_cast<NSArray>([visualStylingDescription objectForKey:@"filters"]);
    RetainPtr filterDescription = [filterDescriptionsArray firstObject];

    NSArray *filters = nil;
    if (filterDescription) {
        RetainPtr colorMatrix = dynamic_objc_cast<NSValue>([filterDescription objectForKey:kCAFilterInputColorMatrix]);
        RetainPtr filter = [CAFilter filterWithType:kCAFilterVibrantColorMatrix];
        [filter setValue:colorMatrix.get() forKey:kCAFilterInputColorMatrix];
        filters = @[ filter.get() ];
    }
    [layer setFilters:filters];
}

static void updateAppleVisualEffect(CALayer *layer, RemoteLayerTreeNode* layerTreeNode, AppleVisualEffectData effectData)
{
    if (RetainPtr materialLayer = dynamic_objc_cast<MTMaterialLayer>(layer)) {
        if (RetainPtr recipe = materialRecipeForAppleVisualEffect(effectData.effect, effectData.colorScheme)) {
            [materialLayer setRecipe:recipe.get()];
            return;
        }
    }

    if (appleVisualEffectAppliesFilter(effectData.effect)) {
        applyVisualStylingToLayer(layer, effectData);
        return;
    }

#if HAVE(MATERIAL_HOSTING)
    if (appleVisualEffectIsHostedMaterial(effectData.effect)) {
        CGFloat cornerRadius = 0;
        if (auto borderRect = effectData.borderRect) {
            // FIXME: Support more complex shapes and non-uniform corner radius.
            cornerRadius = std::max({
                borderRect->radii().topLeft().maxDimension(),
                borderRect->radii().topRight().maxDimension(),
                borderRect->radii().bottomLeft().maxDimension(),
                borderRect->radii().bottomRight().maxDimension()
            });
        }

#if PLATFORM(IOS_FAMILY)
        if (layerTreeNode) {
            if (RetainPtr materialHostingView = dynamic_objc_cast<WKMaterialHostingView>(layerTreeNode->uiView()))
                [materialHostingView updateMaterialEffectType:hostedMaterialEffectTypeForAppleVisualEffect(effectData.effect) colorScheme:hostedMaterialColorSchemeForAppleVisualEffectData(effectData) cornerRadius:cornerRadius];
        }
#endif

        [WKMaterialHostingSupport updateHostingLayer:layer materialEffectType:hostedMaterialEffectTypeForAppleVisualEffect(effectData.effect) colorScheme:hostedMaterialColorSchemeForAppleVisualEffectData(effectData) cornerRadius:cornerRadius];
    }
#endif // HAVE(MATERIAL_HOSTING)
}

#endif

void RemoteLayerTreePropertyApplier::applyPropertiesToLayer(CALayer *layer, RemoteLayerTreeNode* layerTreeNode, RemoteLayerTreeHost* layerTreeHost, const LayerProperties& properties)
{
    applyRemoteLayerTreePropertiesToLayer(layer, layerTreeNode, layerTreeHost, properties);
}

bool RemoteLayerTreePropertyApplier::applyBackingStoreToNode(RemoteLayerTreeNode& node, RemoteLayerTreeHost* layerTreeHost, const LayerProperties& properties)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS

    if (auto* backingStore = properties.backingStoreOrProperties.properties.get())
        node.applyBackingStore(layerTreeHost, *backingStore);
    return true;

    END_BLOCK_OBJC_EXCEPTIONS
    return false;
}

void RemoteLayerTreePropertyApplier::applyNameToLayer(CALayer *layer, const LayerProperties& properties)
{
    layer.name = properties.name.createNSString().get();
}

bool RemoteLayerTreePropertyApplier::applyFiltersToLayer(CALayer *layer, const LayerProperties& properties, bool backdropRootIsOpaque)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS

    PlatformCAFilters::setFiltersOnLayer(layer, properties.filters ? *properties.filters : FilterOperations(), backdropRootIsOpaque);
    return true;

    END_BLOCK_OBJC_EXCEPTIONS
    return false;
}

#if ENABLE(THREADED_ANIMATIONS)
bool RemoteLayerTreePropertyApplier::applyAcceleratedEffectsToNode(RemoteLayerTreeNode& node, RemoteLayerTreeHost& layerTreeHost, const LayerProperties& properties)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS

    LOG_WITH_STREAM(Animations, stream << "RemoteLayerTreePropertyApplier::applyProperties() for layer " << node.layerID() << " found " << properties.animationChanges.effects.size() << " effects.");
    node.setAcceleratedEffectsAndBaseValues(properties.animationChanges.effects, properties.animationChanges.baseValues, layerTreeHost);
    return true;

    END_BLOCK_OBJC_EXCEPTIONS
    return false;
}
#endif

#if HAVE(RUBBER_BANDING)
bool RemoteLayerTreePropertyApplier::applyCustomAppearanceToLayer(CALayer *layer, const LayerProperties& properties)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS

    switch (properties.customAppearance) {
    case GraphicsLayerCustomAppearance::None:
        ScrollbarThemeMac::removeOverhangAreaShadow(layer);
        break;
    case GraphicsLayerCustomAppearance::ScrollingShadow:
        ScrollbarThemeMac::setUpOverhangAreaShadow(layer);
        break;
    }
    return true;

    END_BLOCK_OBJC_EXCEPTIONS
    return false;
}
#endif

#if HAVE(AVKIT) && PLATFORM(IOS_FAMILY)
CALayer *RemoteLayerTreePropertyApplier::videoGravityLayer(CALayer *layer, RemoteLayerTreeNode* layerTreeNode)
{
    if (layerTreeNode) {
        if (RetainPtr videoView = dynamic_objc_cast<WKVideoView>(layerTreeNode->uiView()))
            return [videoView playerLayer];
    }
    return layer;
}
#endif

#if HAVE(CORE_MATERIAL)
bool RemoteLayerTreePropertyApplier::applyAppleVisualEffectToLayer(CALayer *layer, RemoteLayerTreeNode* layerTreeNode, const LayerProperties& properties)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS

    updateAppleVisualEffect(layer, layerTreeNode, properties.appleVisualEffectData);
    return true;

    END_BLOCK_OBJC_EXCEPTIONS
    return false;
}
#endif

#if HAVE(CORE_ANIMATION_SEPARATED_LAYERS)
bool RemoteLayerTreePropertyApplier::applySeparatedPropertiesToNode(RemoteLayerTreeNode& node, const LayerProperties& properties)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS

    if (properties.changedProperties & LayerChange::SeparatedChanged)
        node.setShouldBeSeparated(properties.isSeparated);

    if (properties.changedProperties & LayerChange::SeparatedChanged || properties.changedProperties & LayerChange::VisibleRectChanged) {
        if (node.visibleRect() && node.shouldBeSeparated()) {
            node.layer().separated = true;
            configureSeparatedLayer(node.layer());
        } else if (node.layer().isSeparated)
            node.layer().separated = false;
    }
    return true;

    END_BLOCK_OBJC_EXCEPTIONS
    return false;
}
#endif

#if PLATFORM(IOS_FAMILY)
bool RemoteLayerTreePropertyApplier::applyPropertiesToUIView(UIView *view, const LayerProperties& properties)
{
    BEGIN_BLOCK_OBJC_EXCEPTIONS

    if (properties.changedProperties.containsAny({ LayerChange::ContentsHiddenChanged, LayerChange::UserInteractionEnabledChanged }))
        view.userInteractionEnabled = !properties.contentsHidden && properties.userInteractionEnabled;

#if HAVE(MATERIAL_HOSTING)
    if (properties.changedProperties & LayerChange::BoundsChanged) {
        if (RetainPtr materialHostingView = dynamic_objc_cast<WKMaterialHostingView>(view))
            [materialHostingView updateHostingSize:properties.bounds.size()];
    }
#endif
    return true;

    END_BLOCK_OBJC_EXCEPTIONS
    return false;
}
#endif

} // namespace WebKit
