/*
 * Copyright (C) 1999 Lars Knoll (knoll@kde.org)
 *           (C) 1999 Antti Koivisto (koivisto@kde.org)
 *           (C) 2005 Allan Sandfeld Jensen (kde@carewolf.com)
 * Copyright (C) 2005-2026 Samuel Weinig (sam@webkit.org)
 * Copyright (C) 2005-2026 Apple Inc. All rights reserved.
 * Copyright (C) 2010-2018 Google Inc. All rights reserved.
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Library General Public
 * License as published by the Free Software Foundation; either
 * version 2 of the License, or (at your option) any later version.
 *
 * This library is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Library General Public License for more details.
 *
 * You should have received a copy of the GNU Library General Public License
 * along with this library; see the file COPYING.LIB.  If not, write to
 * the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
 * Boston, MA 02110-1301, USA.
 */

#include "config.h"
#include "RenderElement.h"

#include "AXObjectCache.h"
#include "AnchorPositionEvaluator.h"
#include "BorderShape.h"
#include "CachedResourceLoader.h"
#include "ContainerNodeInlines.h"
#include "ContentVisibilityDocumentState.h"
#include "DocumentPage.h"
#include "DocumentResourceLoader.h"
#include "DocumentView.h"
#include "ElementChildIteratorInlines.h"
#include "ElementRareData.h"
#include "EventHandler.h"
#include "FocusController.h"
#include "FrameSelection.h"
#include "HTMLAnchorElement.h"
#include "HTMLBodyElement.h"
#include "HTMLHtmlElement.h"
#include "HTMLImageElement.h"
#include "HTMLNames.h"
#include "HTMLTableCellElement.h"
#include "HTMLTableElement.h"
#include "ImageAnimationTimeline.h"
#include "InlineIteratorLineBox.h"
#include "InlineIteratorTextBox.h"
#include "InlineWalker.h"
#include "InspectorInstrumentation.h"
#include "LayoutElementBox.h"
#include "LayoutIntegrationBoxTreeUpdater.h"
#include "LayoutIntegrationLineLayout.h"
#include "LocalFrame.h"
#include "LocalFrameViewLayoutContext.h"
#include "Logging.h"
#include "OutlinePainter.h"
#include "Page.h"
#include "PathUtilities.h"
#include "ReferencedSVGResources.h"
#include "RenderAncestorIterator.h"
#include "RenderBlock.h"
#include "RenderBlockFlowInlines.h"
#include "RenderBoxModelObjectInlines.h"
#include "RenderChildIterator.h"
#include "RenderCounter.h"
#include "RenderDeprecatedFlexibleBox.h"
#include "RenderDescendantIterator.h"
#include "RenderElementInlines.h"
#include "RenderElementStyleInlines.h"
#include "RenderFlexibleBox.h"
#include "RenderFragmentContainer.h"
#include "RenderFragmentedFlow.h"
#include "RenderGeometryMap.h"
#include "RenderGrid.h"
#include "RenderHTMLCanvas.h"
#include "RenderImage.h"
#include "RenderIterator.h"
#include "RenderLayer.h"
#include "RenderLayerCompositor.h"
#include "RenderLayerInlines.h"
#include "RenderLayerSVGAdditionsInlines.h"
#include "RenderLayerScrollableArea.h"
#include "RenderLineBreak.h"
#include "RenderListItem.h"
#include "RenderMultiColumnSpannerPlaceholder.h"
#include "RenderObjectInlines.h"
#include "RenderSVGResourceContainer.h"
#include "RenderSVGText.h"
#include "RenderSVGViewportContainer.h"
#include "RenderTableCaption.h"
#include "RenderTableCell.h"
#include "RenderTableCol.h"
#include "RenderTableRow.h"
#include "RenderText.h"
#include "RenderTheme.h"
#include "RenderTreeBuilder.h"
#include "RenderTreeBuilderRuby.h"
#include "RenderView.h"
#include "ResolvedStyle.h"
#include "SVGElementTypeHelpers.h"
#include "SVGLengthContext.h"
#include "SVGRenderSupport.h"
#include "SVGSVGElement.h"
#include "ScrollAnchoringController.h"
#include "Settings.h"
#include "ShadowRoot.h"
#include "StyleComputedStyle+SettersInlines.h"
#include "StyleDifference.h"
#include "StylePendingResources.h"
#include "StylePrimitiveNumericTypes+Evaluation.h"
#include "StyleResolver.h"
#include "StyleScope.h"
#include "Styleable.h"
#include "TextAutoSizing.h"
#include "TextManipulationController.h"
#include "ViewTransition.h"
#include <wtf/MathExtras.h>
#include <wtf/ScopedLambda.h>
#include <wtf/StackStats.h>
#include <wtf/TZoneMallocInlines.h>
#include <wtf/text/TextStream.h>

#if ENABLE(CONTENT_CHANGE_OBSERVER)
#include "ContentChangeObserver.h"
#endif

namespace WebCore {

WTF_MAKE_TZONE_ALLOCATED_IMPL(RenderElement);

struct SameSizeAsRenderElement : public RenderObject, private Layout::ElementBox {
    SingleThreadPackedWeakPtr<RenderObject> firstChild;
    SingleThreadPackedWeakPtr<RenderObject> lastChild;
    unsigned bitfields : 21;
};

float opacity(const RenderElement& renderer)
{
    return renderer.opacity();
}

static_assert(sizeof(RenderElement) == sizeof(SameSizeAsRenderElement), "RenderElement should stay small");

inline RenderElement::RenderElement(Type type, ContainerNode& elementOrDocument, UniqueRef<Style::ComputedStyle>&& style, OptionSet<TypeFlag> flags, TypeSpecificFlags typeSpecificFlags)
    : RenderObject(type, elementOrDocument, flags, typeSpecificFlags)
    , Layout::ElementBox(WTF::move(style), LayoutIntegration::BoxTreeUpdater::elementAttributes(*this))
    , m_firstChild(nullptr)
    , m_lastChild(nullptr)
{
    ASSERT(RenderObject::isRenderElement());
    ASSERT(&RenderObject::layoutBox() == &layoutBox());
}

RenderElement::RenderElement(Type type, Element& element, UniqueRef<Style::ComputedStyle>&& style, OptionSet<TypeFlag> baseTypeFlags, TypeSpecificFlags typeSpecificFlags)
    : RenderElement(type, static_cast<ContainerNode&>(element), WTF::move(style), baseTypeFlags, typeSpecificFlags)
{
}

RenderElement::RenderElement(Type type, Document& document, UniqueRef<Style::ComputedStyle>&& style, OptionSet<TypeFlag> baseTypeFlags, TypeSpecificFlags typeSpecificFlags)
    : RenderElement(type, static_cast<ContainerNode&>(document), WTF::move(style), baseTypeFlags, typeSpecificFlags)
{
}

RenderElement::~RenderElement()
{
    // Do not add any code here. Add it to willBeDestroyed() instead.
    ASSERT(!m_firstChild);
}

NODELETE static RefPtr<Style::Image> minimallySupportedContentDataImage(const Style::Content& content)
{
    // Minimal support for content properties replacing an entire element.
    // Works only if we have exactly one piece of content and it's a URL.
    // Otherwise acts as if we didn't support this feature.
    auto* data = content.tryData();
    if (!data)
        return nullptr;
    if (data->visible.size() != 1)
        return nullptr;
    auto* image = std::get_if<Style::Content::Image>(&data->visible[0]);
    if (!image)
        return nullptr;
    return image->image.value.ptr();
}

bool RenderElement::isContentDataSupported(const Style::Content& content)
{
    return minimallySupportedContentDataImage(content) != nullptr;
}

RenderPtr<RenderElement> RenderElement::createFor(Element& element, UniqueRef<Style::ComputedStyle>&& style, OptionSet<ConstructBlockLevelRendererFor> rendererTypeOverride)
{
    if (!rendererTypeOverride) {
        if (RefPtr styleImage = minimallySupportedContentDataImage(style->content()); styleImage && !element.isPseudoElement()) {
            Style::loadPendingResources(style, protect(element.document()), &element);
            auto image = createRenderer<RenderImage>(RenderObject::Type::Image, element, WTF::move(style), styleImage.get());
            image->setIsGeneratedContent();
            image->updateAltText();
            return image;
        }
    }

    switch (style->display().value) {
    case Style::DisplayType::None:
    case Style::DisplayType::Contents:
        return nullptr;
    case Style::DisplayType::InlineFlow:
        if (rendererTypeOverride.contains(ConstructBlockLevelRendererFor::Inline))
            return createRenderer<RenderBlockFlow>(RenderObject::Type::BlockFlow, element, WTF::move(style));
        return createRenderer<RenderBoxModelObject>(RenderObject::Type::Inline, element, WTF::move(style));
    case Style::DisplayType::BlockFlow:
    case Style::DisplayType::BlockFlowRoot:
    case Style::DisplayType::InlineFlowRoot:
        return createRenderer<RenderBlockFlow>(RenderObject::Type::BlockFlow, element, WTF::move(style));
    case Style::DisplayType::BlockFlowListItem:
        if (rendererTypeOverride.contains(ConstructBlockLevelRendererFor::ListItem))
            return createRenderer<RenderBlockFlow>(RenderObject::Type::BlockFlow, element, WTF::move(style));
        return createRenderer<RenderListItem>(element, WTF::move(style));
    case Style::DisplayType::BlockFlex:
    case Style::DisplayType::InlineFlex:
        return createRenderer<RenderFlexibleBox>(RenderObject::Type::FlexibleBox, element, WTF::move(style));
    case Style::DisplayType::BlockGrid:
    case Style::DisplayType::InlineGrid:
    case Style::DisplayType::BlockGridLanes:
    case Style::DisplayType::InlineGridLanes:
        return createRenderer<RenderGrid>(element, WTF::move(style));
    case Style::DisplayType::BlockDeprecatedFlex:
    case Style::DisplayType::InlineDeprecatedFlex:
        if (rendererTypeOverride.contains(ConstructBlockLevelRendererFor::DeprecatedFlexBox))
            return createRenderer<RenderBlockFlow>(RenderObject::Type::BlockFlow, element, WTF::move(style));
        return createRenderer<RenderDeprecatedFlexibleBox>(element, WTF::move(style));
    case Style::DisplayType::RubyBase:
        return createRenderer<RenderBoxModelObject>(RenderObject::Type::Inline, element, WTF::move(style));
    case Style::DisplayType::RubyText:
        return createRenderer<RenderBlockFlow>(RenderObject::Type::BlockFlow, element, WTF::move(style));
    case Style::DisplayType::InlineRuby:
        return createRenderer<RenderBoxModelObject>(RenderObject::Type::Inline, element, WTF::move(style));
    case Style::DisplayType::BlockRuby:
        return createRenderer<RenderBlockFlow>(RenderObject::Type::BlockFlow, element, WTF::move(style));

    default: {
        if (style->display().isTableOrTablePart() && rendererTypeOverride.contains(ConstructBlockLevelRendererFor::TableOrTablePart))
            return createRenderer<RenderBlockFlow>(RenderObject::Type::BlockFlow, element, WTF::move(style));

        switch (style->display().value) {
        case Style::DisplayType::BlockTable:
        case Style::DisplayType::InlineTable:
            return createRenderer<RenderTable>(RenderObject::Type::Table, element, WTF::move(style));
        case Style::DisplayType::TableCell:
            return createRenderer<RenderTableCell>(element, WTF::move(style));
        case Style::DisplayType::TableCaption:
            return createRenderer<RenderTableCaption>(element, WTF::move(style));
        case Style::DisplayType::TableRowGroup:
        case Style::DisplayType::TableHeaderGroup:
        case Style::DisplayType::TableFooterGroup:
            return createRenderer<RenderTableSection>(element, WTF::move(style));
        case Style::DisplayType::TableRow:
            return createRenderer<RenderTableRow>(element, WTF::move(style));
        case Style::DisplayType::TableColumnGroup:
        case Style::DisplayType::TableColumn:
            return createRenderer<RenderTableCol>(element, WTF::move(style));
        default:
            break;
        }
        break;
    }
    }
    ASSERT_NOT_REACHED();
    return nullptr;
}

const Style::ComputedStyle& RenderElement::firstLineStyle() const
{
    // FIXME: It would be better to just set anonymous block first-line styles correctly.
    if (isAnonymousBlock()) {
        if (!previousInFlowSibling()) {
            if (auto* firstLineStyle = parent()->style().pseudoElementStyle({ PseudoElementType::FirstLine }))
                return *firstLineStyle;
        }
        return style();
    }

    if (auto* firstLineStyle = style().pseudoElementStyle({ PseudoElementType::FirstLine }))
        return *firstLineStyle;

    return style();
}

bool RenderElement::isInLineLayoutHelper() const
{
    return LayoutIntegration::LineLayout::containing(*this) != nullptr;
}

static void forEachRegisteredImageInStyle(const Style::ComputedStyle& style, NOESCAPE const auto& function)
{
    auto callFunction = [&](RefPtr<Style::Image> image) {
        if (image)
            function(*image);
    };

    for (auto& backgroundLayer : style.backgroundLayers().usedValues())
        callFunction(backgroundLayer.image().tryStyleImage());
    for (auto& maskLayer : style.maskLayers().usedValues())
        callFunction(maskLayer.image().tryStyleImage());
    callFunction(style.borderImageSource().tryStyleImage());
    callFunction(style.maskBorderSource().tryStyleImage());
    callFunction(style.shapeOutside().tryStyleImage());
}

void RenderElement::forEachStyleImage(NOESCAPE const ScopedLambda<void(Style::Image&)>& function)
{
    forEachRegisteredImageInStyle(style(), function);
    if (auto* firstLineStyle = style().pseudoElementStyle({ PseudoElementType::FirstLine }))
        forEachRegisteredImageInStyle(*firstLineStyle, function);
}

template<typename FillLayers> void RenderElement::updateFillImages(const FillLayers* oldLayers, const FillLayers* newLayers)
{
    auto fillImagesAreIdentical = [](const FillLayers* layers1, const FillLayers* layers2) -> bool {
        if (layers1 == layers2)
            return true;
        if (!layers1 || !layers2)
            return false;
        if (layers1->usedLength() != layers2->usedLength())
            return false;

        for (auto [layer1, layer2] : zippedRange(layers1->usedValues(), layers2->usedValues())) {
            if (layer1.image() != layer2.image())
                return false;
            if (RefPtr image = layer1.image().tryStyleImage(); image && (image->errorOccurred() || !image->hasImage() || image->usesDataProtocol()))
                return false;
        }
        return true;
    };

    auto isRegisteredWithNewFillImages = [&]() -> bool {
        if (!newLayers)
            return true;
        for (auto& layer : newLayers->usedValues()) {
            if (RefPtr image = layer.image().tryStyleImage(); image && !image->hasClient(styleImageClient()))
                return false;
        }
        return true;
    };

    // If images have the same characteristics and this element is already registered as a
    // client to the new images, there is nothing to do.
    if (fillImagesAreIdentical(oldLayers, newLayers) && isRegisteredWithNewFillImages())
        return;

    // A rebuilt style holds new images equal to the old ones.
    auto oldLayersHaveEqualImage = [&](const Style::Image& image) {
        return oldLayers && std::ranges::any_of(oldLayers->usedValues(), [&](auto& layer) {
            RefPtr oldImage = layer.image().tryStyleImage();
            return oldImage && *oldImage == image;
        });
    };

    // Add before removing, to avoid removing all clients of an image that is in both sets.
    if (newLayers) {
        for (auto& layer : newLayers->usedValues()) {
            if (RefPtr image = layer.image().tryStyleImage()) {
                image->addClient(styleImageClient());
                if (!oldLayersHaveEqualImage(*image))
                    didStartShowingImage(*image);
            }
        }
    }
    if (oldLayers) {
        for (auto& layer : oldLayers->usedValues()) {
            if (RefPtr image = layer.image().tryStyleImage())
                image->removeClient(styleImageClient());
        }
    }
}

void RenderElement::updateImage(Style::Image* oldImage, Style::Image* newImage)
{
    if (oldImage == newImage)
        return;
    if (oldImage)
        oldImage->removeClient(styleImageClient());
    if (newImage) {
        newImage->addClient(styleImageClient());
        if (!oldImage || *oldImage != *newImage)
            didStartShowingImage(*newImage);
    }
}

void RenderElement::didStartShowingImage(const Style::Image& image)
{
    image.sendInitialNotifications(protect(styleImageClient()), image);
}

void RenderElement::updateShapeImage(const Style::ShapeOutside* oldShapeValue, const Style::ShapeOutside* newShapeValue)
{
    if (oldShapeValue || newShapeValue)
        updateImage(oldShapeValue ? oldShapeValue->tryStyleImage().get() : nullptr, newShapeValue ? newShapeValue->tryStyleImage().get() : nullptr);
}

bool RenderElement::repaintBeforeStyleChange(Style::Difference diff, const Style::ComputedStyle& oldStyle, const Style::ComputedStyle& newStyle)
{
    auto vis = [](const Style::ComputedStyle& s) {
        return s.isForceHidden() ? Visibility::Hidden : s.visibility();
    };
    auto oldVis = vis(oldStyle);
    auto newVis = vis(newStyle);
    auto dsf = newStyle.deviceScaleFactor();
    auto oldHasTransformOrOffsetPath = !oldStyle.transform().isNone() || !oldStyle.offsetPath().isNone();
    auto newHasTransformOrOffsetPath = !newStyle.transform().isNone() || !newStyle.offsetPath().isNone();
    RepaintBeforeStyleChangeInfo info {
        oldStyle.position() != newStyle.position()
            || oldStyle.usedZIndex() != newStyle.usedZIndex()
            || oldStyle.clip() != newStyle.clip()
            || oldStyle.clip().isAuto() != newStyle.clip().isAuto()
            || oldStyle.opacity().isOpaque() != newStyle.opacity().isOpaque()
            || oldHasTransformOrOffsetPath != newHasTransformOrOffsetPath
            || oldStyle.filter().isNone() != newStyle.filter().isNone(),
        !newStyle.usedZIndex().isAuto(),
        oldStyle.position() != newStyle.position() && oldStyle.position() == PositionType::Static,
        newStyle.usedContentVisibility() == ContentVisibility::Hidden && oldStyle.usedContentVisibility() != ContentVisibility::Hidden && oldVis == Visibility::Visible,
        oldVis != newVis,
        oldVis == Visibility::Hidden,
        newVis == Visibility::Visible,
        Style::effectiveOutlineSize(newStyle, newStyle.usedZoomForLength(), dsf) < Style::effectiveOutlineSize(oldStyle, oldStyle.usedZoomForLength(), dsf),
    };
    return repaintBeforeStyleChangeSwift(diff, info);
}

void RenderElement::initializeStyle()
{
    Style::loadPendingResources(style(), protect(document()), protect(element()).get());

    styleWillChange(Style::DifferenceResult::NewStyle, style());
    m_hasInitializedStyle = true;
    LayoutIntegration::BoxTreeUpdater::updateFirstLineStyleState(*this);
    styleDidChange(Style::DifferenceResult::NewStyle, nullptr);

    // We shouldn't have any text children that would need styleDidChange at this point.
    ASSERT(!childrenOfType<RenderText>(*this).first());

    // It would be nice to assert that !parent() here, but some RenderLayer subrenderers
    // have their parent set before getting a call to initializeStyle() :|

    if (auto styleable = Styleable::fromRenderer(*this))
        setCapturedInViewTransition(styleable->capturedInViewTransition());
}

#if !LOG_DISABLED
static void logStyleDifference(const RenderElement& renderer, const Style::ComputedStyle& style1, const Style::ComputedStyle& style2, Style::Difference diff)
{
    if (LogStyle.state != WTFLogChannelState::On)
        return;

    TextStream diffStream(TextStream::LineMode::MultipleLine, TextStream::Formatting::NumberRespectingIntegers);
    diffStream.increaseIndent(2);
    Style::dumpDifferences(diffStream, style1, style2);
    if (!diffStream.isEmpty())
        LOG_WITH_STREAM(Style, stream << renderer << " " << diff << ":\n" << diffStream.release());
}
#endif

UniqueRef<Style::ComputedStyle> RenderElement::setStyle(UniqueRef<Style::ComputedStyle>&& style, Style::DifferenceResult minimalStyleDifference)
{
    // FIXME: Should change RenderView so it can use initializeStyle too.
    // If we do that, we can assert m_hasInitializedStyle unconditionally,
    // and remove the check of m_hasInitializedStyle below too.
    ASSERT(m_hasInitializedStyle || isRenderView());

    auto diff = Style::Difference { };
    if (m_hasInitializedStyle) {
        diff = Style::difference(this->style(), style);
#if !LOG_DISABLED
        logStyleDifference(*this, this->style(), style, diff);
#endif
    }

    diff.result = std::max(diff.result, minimalStyleDifference);
    diff = adjustStyleDifference(diff);

    Style::loadPendingResources(style, protect(document()), protect(element()).get());

    auto didRepaint = repaintBeforeStyleChange(diff, this->style(), style);
    styleWillChange(diff, style);
    auto oldStyle = mutableStyle().replace(WTF::move(style));
    bool detachedFromParent = !parent();
    // Also on equal style changes, since the first-line style of an inline box can change with them. Text reads it below.
    LayoutIntegration::BoxTreeUpdater::updateFirstLineStyleState(*this);

    // Text renderers inherit from their parent.
    bool hasTextChildren = false;
    for (CheckedRef child : childrenOfType<RenderText>(*this)) {
        child->inheritStyleFromParent();
        hasTextChildren = true;
    }

    adjustFragmentedFlowStateOnContainingBlockChangeIfNeeded(oldStyle, this->style());

    styleDidChange(diff, &oldStyle);

    if (hasTextChildren) {
        // The old style has the old inherited values of the text.
        for (CheckedRef child : childrenOfType<RenderText>(*this)) {
            if (!child->inheritsStyleFromDisplayContentsParent())
                child->styleDidChange(diff, &oldStyle);
        }
    }

    // FIXME: |this| might be destroyed here. This can currently happen for a RenderTextFragment when
    // its first-letter block gets an update in RenderTextFragment::styleDidChange. For RenderTextFragment(s),
    // we will safely bail out with the detachedFromParent flag. We might want to broaden this condition
    // in the future as we move renderer changes out of layout and into style changes.
    if (detachedFromParent)
        return oldStyle;

    // Now that the layer (if any) has been updated, we need to adjust the diff again,
    // check whether we should layout now, and decide if we need to repaint.
    auto updatedDiff = adjustStyleDifference(diff);

    if (diff <= Style::DifferenceResult::LayoutOutOfFlowMovementOnly)
        setNeedsLayoutForStyleDifference(updatedDiff, &oldStyle);

    if (!didRepaint && (updatedDiff.result == Style::DifferenceResult::RepaintLayer || shouldRepaintForStyleDifference(updatedDiff))) {
        // Do a repaint with the new style now, e.g., for example if we go from
        // not having an outline to having an outline.
        repaint();
    }

    return oldStyle;
}

void RenderElement::notifyTextChildAttached(RenderObject& child)
{
    if (CheckedPtr textRenderer = dynamicDowncast<RenderText>(child))
        textRenderer->styleDidChange(Style::DifferenceResult::Equal, nullptr);
}

void RenderElement::willInvalidateLayoutForInspector()
{
    InspectorInstrumentation::willInvalidateLayout(*this);
}

bool RenderElement::isRunningOrAboutToRunAcceleratedTransformRelatedAnimation() const
{
    auto styleable = Styleable::fromRenderer(*this);
    return styleable && styleable->isRunningOrAboutToRunAcceleratedTransformRelatedAnimation();
}

void RenderElement::captureAnchorScrollSnapshotsIfNeeded()
{
    if (auto* box = dynamicDowncast<RenderBox>(*this); box && Style::AnchorPositionEvaluator::isAnchorPositioned(style()))
        Style::AnchorPositionEvaluator::captureScrollSnapshots(*box);
}

void RenderElement::repaintAllClientsOfEnclosingSVGResourceContainer() const
{
    if (auto* enclosingResourceContainer = lineageOfType<RenderSVGResourceContainer>(*this).first())
        enclosingResourceContainer->repaintAllClients();
}

bool RenderElement::hasEnclosingSVGResourceContainer() const
{
    return lineageOfType<RenderSVGResourceContainer>(*this).first() != nullptr;
}

bool RenderElement::queryLayoutContextFlagHelper(uint8_t kind) const
{
    switch (kind) {
    case 0:
        return view().frameView().layoutContext().subtreeLayoutRoot() == this;
    case 1:
        return layoutContext().isSkippedContentForLayout(*this);
    case 2:
        return document().view()->layoutContext().needsFullRepaint();
    case 3:
        return document().view()->layoutContext().isInLayout();
    default:
        return false;
    }
}

void RenderElement::performLayoutContextActionHelper(uint8_t kind) const
{
    if (!kind)
        view().frameView().layoutContext().clearSubtreeLayoutRoot();
    else if (kind == 1)
        view().layoutContext().markForUpdateLayerPositionsAfterSVGTransformChange();
}

void RenderElement::removeOnlyThisLayerHelper(RenderObject& child)
{
    if (auto* modelObject = dynamicDowncast<RenderLayerModelObject>(child); modelObject && modelObject->layer() && modelObject->layer()->parent())
        modelObject->layer()->removeOnlyThisLayer();
}

bool RenderElement::hasEnclosingSVGHiddenContainer() const
{
    return ancestorsOfType<RenderSVGHiddenContainer>(*this).first() != nullptr;
}

bool RenderElement::areActiveDOMObjectsSuspended() const
{
    return document().activeDOMObjectsAreSuspended();
}

RenderObject* RenderElement::attachRendererInternal(RenderPtr<RenderObject> child, RenderObject* beforeChild)
{
    document().incRenderTreeVersion();
    child->setParent(this);
    if (CheckedPtr textChild = dynamicDowncast<RenderText>(*child))
        textChild->inheritStyleFromParent();
    else if (CheckedPtr element = dynamicDowncast<RenderElement>(*child); element && element->isAnonymousBlock()) {
        // An anonymous block uses the first-line style of its parent.
        LayoutIntegration::BoxTreeUpdater::updateFirstLineStyleState(*element);
    }

    if (m_firstChild == beforeChild)
        m_firstChild = child.get();

    if (beforeChild) {
        CheckedPtr previousSibling = beforeChild->previousSibling();
        if (previousSibling)
            previousSibling->setNextSibling(child.get());
        child->setPreviousSibling(previousSibling.get());
        child->setNextSibling(beforeChild);
        beforeChild->setPreviousSibling(child.get());
        return child.release();
    }
    {
        CheckedPtr lastChild = m_lastChild.get();
        if (lastChild)
            lastChild->setNextSibling(child.get());
        child->setPreviousSibling(lastChild.get());
    }
    m_lastChild = child.get();
    return child.release();
}

RenderPtr<RenderObject> RenderElement::detachRendererInternal(RenderObject& renderer)
{
    document().incRenderTreeVersion();
    CheckedPtr parent = renderer.parent();
    ASSERT(parent);
    CheckedPtr nextSibling = renderer.nextSibling();

    if (auto* previousSibling = renderer.previousSibling())
        previousSibling->setNextSibling(nextSibling.get());
    if (nextSibling)
        nextSibling->setPreviousSibling(renderer.previousSibling());

    if (parent->firstChild() == &renderer)
        parent->m_firstChild = nextSibling.get();
    if (parent->lastChild() == &renderer)
        parent->m_lastChild = renderer.previousSibling();

    renderer.setPreviousSibling(nullptr);
    renderer.setNextSibling(nullptr);
    renderer.setParent(nullptr);
    return RenderPtr<RenderObject>(&renderer);
}

RenderLayer* RenderElement::layerParent() const
{
    return RenderLayer::fromOwnerHandle(linkLayerParent());
}

void RenderElement::propagateStyleToAnonymousChildren(StylePropagationType propagationType)
{
    // FIXME: We could save this call when the change only affected non-inherited properties.
    for (CheckedRef elementChild : childrenOfType<RenderElement>(*this)) {
        if (!elementChild->isAnonymous() || elementChild->style().pseudoElementType() || elementChild->isViewTransitionContainingBlock())
            continue;

        auto display = elementChild->style().display();
        bool isBlockOrRuby = is<RenderBlock>(elementChild.get()) || display == Style::DisplayType::InlineRuby || display == Style::DisplayType::RubyBase;
        if (propagationType == StylePropagationType::BlockAndRubyChildren && !isBlockOrRuby)
            continue;

        // RenderFragmentedFlows are updated through the RenderView::styleDidChange function.
        if (is<RenderFragmentedFlow>(elementChild.get()))
            continue;

        auto newStyle = [&] {
            if (display == Style::DisplayType::RubyBase || display == Style::DisplayType::InlineRuby)
                return createAnonymousStyleForRuby(style(), display);
            return Style::ComputedStyle::createAnonymousStyleWithDisplay(style(), display);
        }();

        if (style().specifiesColumns()) {
            if (elementChild->style().specifiesColumns())
                newStyle->inheritColumnPropertiesFrom(style());
            if (elementChild->style().columnSpan() == ColumnSpan::All)
                newStyle->setColumnSpan(ColumnSpan::All);
        }

        updateAnonymousChildStyle(newStyle);

        elementChild->setStyle(WTF::move(newStyle));
    }
}

void RenderElement::styleWillChange(Style::Difference diff, const Style::ComputedStyle& newStyle)
{
    auto* oldStyle = hasInitializedStyle() ? &style() : nullptr;
    if (oldStyle && diff >= Style::DifferenceResult::Repaint) {
        if (auto* inlineFormattingContextRoot = dynamicDowncast<RenderBlockFlow>(*this); inlineFormattingContextRoot && inlineFormattingContextRoot->inlineLayout())
            inlineFormattingContextRoot->inlineLayout()->rootStyleWillChange(*inlineFormattingContextRoot, newStyle);
        if (LayoutIntegration::BoxTreeUpdater::isInLiveFormattingContext(*this)) {
            if (auto* lineLayout = LayoutIntegration::LineLayout::containing(*this))
                lineLayout->styleWillChange(*this, newStyle, diff);
        }
    }
    auto vis = [](const Style::ComputedStyle& s) {
        return s.isForceHidden() ? Visibility::Hidden : s.visibility();
    };
    bool needsEventRegion = false;
    if (oldStyle) {
        needsEventRegion = oldStyle->usedPointerEvents() != newStyle.usedPointerEvents()
#if ENABLE(TOUCH_ACTION_REGIONS)
            || oldStyle->usedTouchAction() != newStyle.usedTouchAction()
#endif
            || oldStyle->eventListenerRegionTypes() != newStyle.eventListenerRegionTypes();
#if ENABLE(EDITABLE_REGION)
        if (!needsEventRegion && (oldStyle->usedUserModify() != UserModify::ReadOnly) != (newStyle.usedUserModify() != UserModify::ReadOnly))
            needsEventRegion = protect(page())->shouldBuildEditableRegion();
#endif
    }
    StyleWillChangeInfo info {
        settings().shouldAllowUserInstalledFonts() || newStyle.fontDescription().shouldAllowUserInstalledFonts() == AllowUserInstalledFonts::No,
        oldStyle != nullptr,
        oldStyle && (vis(*oldStyle) != vis(newStyle) || oldStyle->usedZIndex() != newStyle.usedZIndex()),
        oldStyle && vis(*oldStyle) != vis(newStyle),
        oldStyle && oldStyle->effectiveInert() != newStyle.effectiveInert(),
        oldStyle && oldStyle->usedContentVisibility() != newStyle.usedContentVisibility(),
        needsEventRegion,
        oldStyle && oldStyle->floating() != newStyle.floating(),
        oldStyle && oldStyle->position() != newStyle.position(),
        newStyle.position(),
        oldStyle && oldStyle->hasOutline(),
        newStyle.hasOutline(),
        oldStyle && oldStyle->pageName().isCustomIdent(),
        newStyle.pageName().isCustomIdent(),
        oldStyle && oldStyle->filter().hasFilterThatMovesPixels(),
        newStyle.filter().hasFilterThatMovesPixels(),
        Style::hasImageWithAttachment(newStyle.backgroundLayers(), FillAttachment::FixedBackground),
        Style::hasEntirelyFixedBackground(newStyle.backgroundLayers()),
    };
    if (element()) {
        bool contentVisibilityChanged = oldStyle && oldStyle->contentVisibility() != newStyle.contentVisibility();
        if (contentVisibilityChanged) {
            if (oldStyle->contentVisibility() == ContentVisibility::Auto)
                ContentVisibilityDocumentState::unobserve(*protect(element()));
            auto wasSkippedContent = oldStyle->contentVisibility() == ContentVisibility::Hidden ? IsSkippedContent::Yes : IsSkippedContent::No;
            auto isSkippedContent = newStyle.contentVisibility() == ContentVisibility::Hidden ? IsSkippedContent::Yes : IsSkippedContent::No;
            ContentVisibilityDocumentState::updateAnimations(protect(*element()), wasSkippedContent, isSkippedContent);
        }
        if ((contentVisibilityChanged || !oldStyle) && newStyle.contentVisibility() == ContentVisibility::Auto)
            ContentVisibilityDocumentState::observe(*protect(element()));
    }
    styleWillChangeSwift(diff, info);
}

inline void RenderCounter::rendererStyleChanged(RenderElement& renderer, const Style::ComputedStyle* oldStyle, const Style::ComputedStyle& newStyle)
{
    if ((!oldStyle || oldStyle->usedCounterDirectives().map.isEmpty()) && newStyle.usedCounterDirectives().map.isEmpty())
        return;

    rendererStyleChangedSlowCase(renderer, oldStyle, newStyle);
}

void RenderElement::styleDidChange(Style::Difference diff, const Style::ComputedStyle* oldStyle)
{
    auto registerImages = [this](auto* style, auto* oldStyle) {
        if (!style && !oldStyle)
            return;
        if ((style && Style::hasImageInAnyLayer(style->backgroundLayers())) || (oldStyle && Style::hasImageInAnyLayer(oldStyle->backgroundLayers())))
            updateFillImages(oldStyle ? &oldStyle->backgroundLayers() : nullptr, style ? &style->backgroundLayers() : nullptr);
        if ((style && Style::hasImageInAnyLayer(style->maskLayers())) || (oldStyle && Style::hasImageInAnyLayer(oldStyle->maskLayers())))
            updateFillImages(oldStyle ? &oldStyle->maskLayers() : nullptr, style ? &style->maskLayers() : nullptr);
        updateImage(oldStyle ? oldStyle->borderImageSource().tryStyleImage().get() : nullptr, style ? style->borderImageSource().tryStyleImage().get() : nullptr);
        updateImage(oldStyle ? oldStyle->maskBorderSource().tryStyleImage().get() : nullptr, style ? style->maskBorderSource().tryStyleImage().get() : nullptr);
        updateShapeImage(oldStyle ? &oldStyle->shapeOutside() : nullptr, style ? &style->shapeOutside() : nullptr);
    };
    notifyTextManipulationControllerIfDisplayedForSwift();
    registerImages(&style(), oldStyle);
    registerImages(style().pseudoElementStyle({ PseudoElementType::FirstLine }), oldStyle ? oldStyle->pseudoElementStyle({ PseudoElementType::FirstLine }) : nullptr);
    SVGRenderSupport::styleChanged(*this, oldStyle);
    if (parent() && (diff == Style::DifferenceResult::Layout || diff == Style::DifferenceResult::Overflow))
        RenderCounter::rendererStyleChanged(*this, oldStyle, style());

    bool requiresLayerRepaint = false;
    if (oldStyle && hasLayer())
        requiresLayerRepaint = Style::differenceRequiresLayerRepaint(style(), *oldStyle, downcast<RenderLayerModelObject>(*this).layer()->isComposited());

    StyleDidChangeInfo info {
        oldStyle != nullptr,
        oldStyle && element() ? Style::ContainmentChecker { *oldStyle, *element() }.shouldApplyStyleContainment() : false,
        oldStyle && oldStyle->position() != style().position(),
        oldStyle && oldStyle->pageName() != style().pageName(),
        oldStyle && oldStyle->originalDisplay().isBlockType() != style().originalDisplay().isBlockType(),
        oldStyle && oldStyle->cursor() != style().cursor(),
        oldStyle && oldStyle->outlineStyle() == OutlineStyle::Auto,
        oldStyle ? Style::effectiveOutlineSize(*oldStyle, oldStyle->usedZoomForLength(), style().deviceScaleFactor()) : 0.0f,
        style().scrollAnchoringSuppressionStyleDidChange(oldStyle),
        style().outOfFlowPositionStyleDidChange(oldStyle),
        requiresLayerRepaint,
    };
    styleDidChangeSwift(diff, info);
}

void RenderElement::willBeDestroyed()
{
#if ENABLE(CONTENT_CHANGE_OBSERVER)
    if (!renderTreeBeingDestroyed() && element())
        protect(protect(document())->contentChangeObserver())->rendererWillBeDestroyed(protect(*element()));
#endif
    if (Style::hasImageWithAttachment(style().backgroundLayers(), FillAttachment::FixedBackground) && !settings().fixedBackgroundsPaintRelativeToDocument())
        protect(view().frameView())->removeSlowRepaintObject(*this);

    unregisterForVisibleInViewportCallback();

    if (hasCounterNodeMap())
        RenderCounter::destroyCounterNodes(*this);

    RenderObject::willBeDestroyed();

    clearSubtreeLayoutRootIfNeeded();

    auto unregisterImages = [&](const Style::ComputedStyle& style) {
        forEachRegisteredImageInStyle(style, [&](Style::Image& image) {
            image.removeClient(styleImageClient());
        });
    };

    if (hasInitializedStyle()) {
        unregisterImages(style());

        if (protect(style())->hasOutline())
            view().decrementRendersWithOutline();

        if (style().filter().hasFilterThatMovesPixels())
            view().decrementRenderersWithPixelMovingFilter();

        if (style().pageName().isCustomIdent())
            view().frameView().layoutContext().decrementRenderersWithNamedPage();

        if (CheckedPtr firstLineStyle = style().pseudoElementStyle({ PseudoElementType::FirstLine }))
            unregisterImages(*firstLineStyle);
    }

    if (m_hasPausedImageAnimations)
        protect(view())->removeRendererWithPausedImageAnimations(*this);

    if (style().contentVisibility() == ContentVisibility::Auto && element())
        ContentVisibilityDocumentState::rendererWillBeDestroyed(*protect(element()));
}

void RenderElement::setNeedsOutOfFlowMovementLayout(const Style::ComputedStyle* oldStyle)
{
    bool requiresLayerRepaint = oldStyle && hasLayer()
        && Style::differenceRequiresLayerRepaint(style(), *oldStyle, downcast<RenderLayerModelObject>(*this).layer()->isComposited());
    setNeedsOutOfFlowMovementLayoutSwift(requiresLayerRepaint);
}

void RenderElement::setNeedsLayoutForStyleDifference(Style::Difference diff, const Style::ComputedStyle* oldStyle)
{
    bool requiresLayerRepaint = oldStyle && hasLayer()
        && Style::differenceRequiresLayerRepaint(style(), *oldStyle, downcast<RenderLayerModelObject>(*this).layer()->isComposited());
    setNeedsLayoutForStyleDifferenceSwift(diff, requiresLayerRepaint);
}

void RenderElement::paintAsInlineBlock(PaintInfo& paintInfo, const LayoutPoint& childPoint)
{
    paintAsInlineBlockSwift(PaintInfoView { paintInfo }, childPoint);
}

template<typename FillLayers> static bool mustRepaintFillLayers(const RenderElement& renderer, const FillLayers& layers)
{
    // Nobody will use multiple layers without wanting fancy positioning.
    if (layers.usedLength() > 1)
        return true;

    auto& layer = layers.usedFirst();

    // Make sure we have a valid image.
    RefPtr image = layer.image().tryStyleImage();
    if (!image || !image->canRender(&renderer))
        return false;

    if (!layer.positionX().isKnownZero() || !layer.positionY().isKnownZero())
        return true;

    return WTF::switchOn(layer.size(),
        [](const CSS::Keyword::Contain&) {
            return true;
        },
        [](const CSS::Keyword::Cover&) {
            return true;
        },
        [&](const Style::BackgroundSize::LengthSize& size) {
            if (size.width().isPercentOrCalculated() || size.height().isPercentOrCalculated())
                return true;
            // If the image has neither an intrinsic width nor an intrinsic height, its size is determined as for 'contain'.
            if ((size.width().isAuto() || size.height().isAuto()) && image->isGeneratedImage())
                return true;
            return false;
        }
    );
}

bool RenderElement::mustFullRepaintOnSizeChangeHelper(LayoutRect oldOutlineBounds, LayoutRect newOutlineBounds) const
{
    if (hasMask() && mustRepaintFillLayers(*this, style().maskLayers()))
        return true;
    if (usedStyle().hasBorderRadius()
        && BorderShape::shapeForBorderRect(usedStyle(), oldOutlineBounds).radii() != BorderShape::shapeForBorderRect(usedStyle(), newOutlineBounds).radii()) {
        return true;
    }
    if (!hasVisibleBoxDecorations())
        return false;
    if (mustRepaintFillLayers(*this, style().backgroundLayers()))
        return true;
    return style().border().hasBorder() && borderImageIsLoadedAndCanBeRendered();
}

RenderElement::RepaintDecorationMetrics RenderElement::repaintDecorationMetricsHelper() const
{
    CheckedRef style = this->style();
    auto zoom = style->usedZoomForLength();
    auto insetShadowExtent = Style::shadowInsetExtent(style->boxShadow(), zoom);
    auto [shadowLeft, shadowRight] = Style::shadowHorizontalExtent(style->boxShadow(), zoom);
    auto [shadowTop, shadowBottom] = Style::shadowVerticalExtent(style->boxShadow(), zoom);
    LayoutUnit borderRightExtent;
    LayoutUnit borderBottomExtent;
    if (auto* renderBox = dynamicDowncast<RenderBox>(*this)) {
        auto borderBoxSize = renderBox->borderBoxSize();
        borderRightExtent = std::max({ renderBox->borderRight(), renderBox->usedStyle().borderTopRightRadius(borderBoxSize).width(), renderBox->usedStyle().borderBottomRightRadius(borderBoxSize).width() });
        borderBottomExtent = std::max({ renderBox->borderBottom(), renderBox->usedStyle().borderBottomLeftRadius(borderBoxSize).height(), renderBox->usedStyle().borderBottomRightRadius(borderBoxSize).height() });
    }
    return {
        LayoutUnit { usedStyle().outlineSize() },
        LayoutUnit { usedStyle().outlineOffset() },
        borderRightExtent,
        borderBottomExtent,
        insetShadowExtent.right(),
        insetShadowExtent.bottom(),
        shadowLeft,
        shadowRight,
        shadowTop,
        shadowBottom,
    };
}

bool RenderElement::repaintAfterLayoutIfNeeded(SingleThreadWeakPtr<const RenderLayerModelObject>&& repaintContainer, RequiresFullRepaint requiresFullRepaint, const RepaintRects& oldRects, const RepaintRects& newRects)
{
    return repaintAfterLayoutIfNeededBody(repaintContainer.get(), requiresFullRepaint, oldRects, newRects);
}

bool RenderElement::mayCauseRepaintInsideViewport(const IntRect* optionalViewportRect) const
{
    return mayCauseRepaintInsideViewportBody(optionalViewportRect != nullptr, optionalViewportRect ? *optionalViewportRect : IntRect { });
}

void RenderElement::imageFrameAvailable(const Style::Image& image)
{
    if (RefPtr element = this->element()) {
        if (RefPtr cachedImage = image.cachedImage(); cachedImage && protect(cachedImage->image())->isBitmapImage())
            element->dispatchWebKitImageReadyEventForTesting();
    }
}

void RenderElement::imageAnimationPaused(const Style::Image&)
{
    protect(view())->addRendererWithPausedImageAnimations(*this);
}

bool RenderElement::isShowingImageVisiblyInDocument(const Document& document) const
{
    return &this->document() == &document && isVisibleInViewport();
}

void RenderElement::imageFinishedLoading(const Style::Image& image)
{
    imageContentChanged(image);
}

Ref<ImageAnimationTimeline> RenderElement::imageAnimationTimeline() const
{
    if (RefPtr imageElement = dynamicDowncast<HTMLImageElement>(element()))
        return imageElement->imageAnimationTimeline();
    return page().imageAnimationTimeline();
}

void RenderElement::imageContentChanged(const Style::Image& image)
{
#if HAVE(SUPPORT_HDR_DISPLAY)
    bool hasHDRContent = image.hasHDRContent();

    if (!document().hasHDRContent()) {
        if (hasHDRContent)
            protect(document())->setHasHDRContent();
    }

    if (document().hasHDRContent()) {
        if (hasHDRContent) {
            RefPtr element = this->element();
            if (element)
                element->invalidateStyleAndLayerComposition();
        }

        if (CheckedPtr layer = enclosingLayer()) {
            auto changeType = hasHDRContent ? ContentChangeType::HDRImage : ContentChangeType::Image;
            layer->contentChanged(changeType);
        }
    }
#else
    UNUSED_PARAM(image);
#endif
}

void RenderElement::scheduleRenderingUpdateForImage(const Style::Image& image)
{
    if (RefPtr cachedImage = image.cachedImage())
        protect(protect(document())->cachedResourceLoader())->scheduleRenderingUpdateForImage(*cachedImage);
}

bool RenderElement::repaintForPausedImageAnimationsIfNeeded(const IntRect& visibleRect)
{
    ASSERT(m_hasPausedImageAnimations);

    bool hasAnimation = false;
    forEachStyleImage([&](Style::Image& image) {
        hasAnimation = hasAnimation || image.hasAnimation();
    });
    if (!hasAnimation)
        return true;

    if (!allowsAnimation() || !isVisibleInDocumentRect(visibleRect))
        return false;

    repaint();

    forEachStyleImage([](Style::Image& image) {
        image.startAnimation();
    });

    // For directly-composited animated GIFs it does not suffice to call repaint() to resume animation. We need to mark the image as changed.
    if (CheckedPtr modelObject = dynamicDowncast<RenderBoxModelObject>(*this))
        modelObject->contentChanged(ContentChangeType::Image);

    return true;
}

const Style::ComputedStyle* RenderElement::lazyPseudoElementStyle(const Style::PseudoElementIdentifier& pseudoElementIdentifier, const Style::ComputedStyle* parentStyle) const
{
    ASSERT(Style::isHighlightPseudoElement(pseudoElementIdentifier.type) || pseudoElementIdentifier.type == PseudoElementType::InternalWritingSuggestions);

    // hasPseudoStyle is only tracked for public pseudo types.
    if (allPublicPseudoElementTypes.contains(pseudoElementIdentifier.type) && !style().hasPseudoStyle(pseudoElementIdentifier.type))
        return nullptr;

    auto* cachedStyle = style().pseudoElementStyle(pseudoElementIdentifier);
    if (cachedStyle)
        return cachedStyle;

    std::unique_ptr<Style::ComputedStyle> result = resolvePseudoElementStyle(pseudoElementIdentifier, parentStyle);
    if (result) {
        return protect(const_cast<Style::ComputedStyle&>(style()))->addPseudoElementStyle(WTF::move(result));
    }
    return nullptr;
}

std::unique_ptr<Style::ComputedStyle> RenderElement::resolvePseudoElementStyle(const Style::PseudoElementRequest& pseudoElementRequest, const Style::ComputedStyle* parentStyle, const Style::ComputedStyle* ownStyle) const
{
    if (allPublicPseudoElementTypes.contains(pseudoElementRequest.type()) && !ownStyle && !style().hasPseudoStyle(pseudoElementRequest.type()))
        return nullptr;

    if (!parentStyle) {
        ASSERT(!ownStyle);
        parentStyle = &style();
    }

    if (isAnonymous())
        return nullptr;

    Ref element = *this->element();
    Ref styleResolver = element->styleResolver();

    auto resolvedStyle = styleResolver->styleForPseudoElement(element, pseudoElementRequest, { parentStyle });
    if (!resolvedStyle)
        return nullptr;

    Style::loadPendingResources(protect(*resolvedStyle->style), protect(document()), element.ptr());

    return WTF::move(resolvedStyle->style);
}

RenderElement* RenderElement::rendererForPseudoStyleAcrossShadowBoundary() const
{
    if (auto* root = element()->containingShadowRoot()) {
        if (root->mode() == ShadowRootMode::UserAgent) {
            auto* currentElement = element()->shadowHost();
            // When an element has display: contents, this element doesn't have a renderer
            // and its children will render as children of the parent element.
            while (currentElement && currentElement->hasDisplayContents())
                currentElement = currentElement->parentElement();
            if (currentElement)
                return currentElement->renderer();
        }
    }

    return nullptr;
}

const Style::ComputedStyle* RenderElement::textSegmentPseudoStyle(PseudoElementType pseudoElementType) const
{
    if (isAnonymous())
        return nullptr;

    if (auto* pseudoStyle = lazyPseudoElementStyle({ pseudoElementType })) {
        // We intentionally return the pseudo style here if it exists before ascending to the
        // shadow host element. This allows us to apply pseudo styles in user agent shadow
        // roots, instead of always deferring to the shadow host's selection pseudo style.
        return pseudoStyle;
    }

    if (auto* renderer = rendererForPseudoStyleAcrossShadowBoundary())
        return renderer->lazyPseudoElementStyle({ pseudoElementType });

    return nullptr;
}

template<typename Property>
Color RenderElement::selectionColor() const
{
    // If the element is unselectable, or we are only painting the selection,
    // don't override the foreground color with the selection foreground color.
    if (style().usedUserSelect() == UserSelect::None
        || (view().frameView().paintBehavior().containsAny({ PaintBehavior::SelectionOnly, PaintBehavior::SelectionAndBackgroundsOnly })))
        return Color();

    if (CheckedPtr pseudoStyle = selectionPseudoStyle(); pseudoStyle && pseudoStyle->hasAuthorHighlightColors()) {
        Style::ColorPropertyResolver<Style::ColorPropertyTraits<Property>> colorPropertyResolver { *pseudoStyle };
        auto color = colorPropertyResolver.visitedDependentColorApplyingColorFilter();
        if (!color.isValid())
            color = pseudoStyle->visitedDependentColorApplyingColorFilter();
        return color;
    }

    auto styleColorOptions = this->styleColorOptions(StyleColorOptionsPurpose::Rendering);

    if (frame().selection().isFocusedAndActive())
        return theme().activeSelectionForegroundColor(styleColorOptions);
    return theme().inactiveSelectionForegroundColor(styleColorOptions);
}

const Style::ComputedStyle* RenderElement::selectionPseudoStyle() const
{
    return textSegmentPseudoStyle(PseudoElementType::Selection);
}

Color RenderElement::selectionForegroundColor() const
{
    return selectionColor<PropertyNameConstant<CSSPropertyID::WebkitTextFillColor>>();
}

Color RenderElement::selectionEmphasisMarkColor() const
{
    return selectionColor<PropertyNameConstant<CSSPropertyID::TextEmphasisColor>>();
}

const Style::ComputedStyle* RenderElement::spellingErrorPseudoStyle() const
{
    return textSegmentPseudoStyle(PseudoElementType::SpellingError);
}

const Style::ComputedStyle* RenderElement::grammarErrorPseudoStyle() const
{
    return textSegmentPseudoStyle(PseudoElementType::GrammarError);
}

const Style::ComputedStyle* RenderElement::targetTextPseudoStyle() const
{
    return textSegmentPseudoStyle(PseudoElementType::TargetText);
}

FloatPoint RenderElement::svgTextOrLayerNominalLocationHelper() const
{
    if (auto* text = RenderSVGText::locateRenderSVGTextAncestor(*this))
        return text->nominalSVGLayoutLocation();
    if (auto* modelObject = dynamicDowncast<RenderLayerModelObject>(*this))
        return modelObject->nominalSVGLayoutLocation();
    return { };
}

FloatRect RenderElement::localToAbsoluteStrokeBoundingBoxHelper() const
{
    return localToAbsoluteQuad(strokeBoundingBoxInLocalCoordinates(), MapCoordinatesMode::UseTransforms).boundingBox();
}

RenderElement::AnchorPointResult RenderElement::localToAbsolutePointWithFixedHelper(const RenderObject& renderer, FloatPoint point) const
{
    bool insideFixed = false;
    auto mapped = renderer.localToAbsolute(point, MapCoordinatesMode::UseTransforms, &insideFixed);
    return { mapped, insideFixed, true };
}

bool RenderElement::isNodeEqualToElementHelper(const RenderObject& renderer) const
{
    return renderer.node() && renderer.node() == element();
}

bool RenderElement::textHasLeftmostTextBoxHelper(const RenderObject& renderer) const
{
    auto* textRenderer = dynamicDowncast<RenderText>(renderer);
    return textRenderer && InlineIterator::lineLeftmostTextBoxFor(*textRenderer);
}

LayoutRect RenderElement::textLinesBoundingBoxHelper(const RenderObject& renderer) const
{
    auto* textRenderer = dynamicDowncast<RenderText>(renderer);
    return textRenderer ? textRenderer->linesBoundingBox() : LayoutRect { };
}

LayoutRect RenderElement::absoluteAnchorRect(bool* insideFixed) const
{
    auto result = absoluteAnchorRectBody();
    if (insideFixed)
        *insideFixed = result.insideFixed;
    return result.rect;
}

MarginRect RenderElement::absoluteAnchorRectWithScrollMargin(bool* insideFixed) const
{
    auto result = absoluteAnchorRectWithScrollMarginBody();
    if (insideFixed)
        *insideFixed = result.insideFixed;
    return { result.marginRect, result.anchorRect };
}

void RenderElement::paintOutline(PaintInfo& paintInfo, const LayoutRect& paintRect)
{
    paintOutlineSwift(PaintInfoView { paintInfo }, paintRect);
}

RenderElement* RenderElement::multiColumnSpannerIfPlaceholderHelper() const
{
    if (auto* placeholder = dynamicDowncast<RenderMultiColumnSpannerPlaceholder>(*this))
        return placeholder->spanner();
    return nullptr;
}

void RenderElement::pushOntoGeometryMap(RenderGeometryMap& geometryMap, const RenderLayerModelObject* repaintContainer, RenderElement* container, bool containerSkipped) const
{
    pushOntoGeometryMapSwift(geometryMap.handleForSwift(), repaintContainer, container, containerSkipped);
}

const RenderElement* RenderElement::pushMappingToContainer(const RenderLayerModelObject* ancestorToStopAt, RenderGeometryMap& geometryMap) const
{
    return dynamicDowncast<RenderElement>(pushMappingToContainerSwift(ancestorToStopAt, geometryMap.handleForSwift()).renderer());
}

RenderBoxModelObject* RenderElement::offsetParent() const
{
    return dynamicDowncast<RenderBoxModelObject>(offsetParentBody().renderer());
}

RenderHTMLCanvas* RenderElement::drawableCanvas() const
{
    return dynamicDowncast<RenderHTMLCanvas>(drawableCanvasBody().renderer());
}

RenderBlock* RenderElement::nearestNonAnonymousContainingBlockIncludingSelf() const
{
    return dynamicDowncast<RenderBlock>(nearestNonAnonymousContainingBlockIncludingSelfBody().renderer());
}

void RenderElement::adjustFragmentedFlowStateOnContainingBlockChangeIfNeeded(const Style::ComputedStyle& oldStyle, const Style::ComputedStyle& newStyle)
{
    if (fragmentedFlowState() == FragmentedFlowState::NotInsideFlow)
        return;
    bool mayNotBeContainingBlockAnymore = oldStyle.position() != style().position()
        || oldStyle.hasTransformRelatedProperty() != style().hasTransformRelatedProperty()
        || oldStyle.willChange() != newStyle.willChange()
        || oldStyle.backdropFilter().isNone() != newStyle.backdropFilter().isNone()
#if HAVE(CORE_MATERIAL)
        || appleVisualEffectNeedsBackdrop(oldStyle.appleVisualEffect()) != appleVisualEffectNeedsBackdrop(newStyle.appleVisualEffect())
#endif
        || oldStyle.usedContain().contains(Style::ContainValue::Layout) != newStyle.usedContain().contains(Style::ContainValue::Layout)
        || oldStyle.usedContain().contains(Style::ContainValue::Size) != newStyle.usedContain().contains(Style::ContainValue::Size);
    adjustFragmentedFlowStateOnContainingBlockChangeIfNeededSwift(mayNotBeContainingBlockAnymore);
}

ReferencedSVGResources& RenderElement::ensureReferencedSVGResources()
{
    auto& rareData = ensureRareData();
    if (!rareData.referencedSVGResources)
        rareData.referencedSVGResources = makeUnique<ReferencedSVGResources>(*this);

    return *rareData.referencedSVGResources;
}

ReferencedSVGResources* RenderElement::referencedSVGResources() const
{
    if (!hasRareData())
        return nullptr;

    return rareData().referencedSVGResources.get();
}

void RenderElement::clearReferencedSVGResources()
{
    if (!hasRareData())
        return;

    ensureRareData().referencedSVGResources = nullptr;
}

// This needs to run when the entire render tree has been constructed, so can't be called from styleDidChange.
void RenderElement::updateReferencedSVGResources()
{
    auto referencedElementIDs = ReferencedSVGResources::referencedSVGResourceIDs(protect(style()), protect(document()));
    if (!referencedElementIDs.isEmpty())
        ensureReferencedSVGResources().updateReferencedResources(protect(treeScopeForSVGReferences()), referencedElementIDs);
    else
        clearReferencedSVGResources();
}

bool RenderElement::addReferencedSVGResourceIfNeeded(SVGElement& targetElement, const AtomString& targetID)
{
    return ensureReferencedSVGResources().addReferencedSVGResourceIfNeeded(targetElement, targetID);
}

std::unique_ptr<Style::ComputedStyle> RenderElement::animatedStyle()
{
    std::unique_ptr<Style::ComputedStyle> result;

    if (auto styleable = Styleable::fromRenderer(*this))
        result = styleable->computeAnimatedStyle();

    if (!result)
        result = Style::ComputedStyle::clonePtr(style());

    return result;
}

static constexpr size_t pseudoElementRendererIndex(PseudoElementType type)
{
    switch (type) {
    case PseudoElementType::Backdrop:   return 0;
    case PseudoElementType::Checkmark:  return 1;
    case PseudoElementType::PickerIcon: return 2;
    default: WTF_UNREACHABLE();
    }
}

SingleThreadWeakPtr<RenderBlockFlow> RenderElement::pseudoElementRenderer(PseudoElementType type) const
{
    if (!hasRareData())
        return nullptr;
    return rareData().pseudoElementRenderers[pseudoElementRendererIndex(type)];
}

bool RenderElement::hasBackdropRendererForSwift(const RenderObject& renderer) const
{
    auto backdropRenderer = pseudoElementRenderer(PseudoElementType::Backdrop);
    return backdropRenderer && backdropRenderer.get() == &renderer;
}

void RenderElement::setPseudoElementRenderer(PseudoElementType type, RenderBlockFlow& renderer)
{
    ensureRareData().pseudoElementRenderers[pseudoElementRendererIndex(type)] = renderer;
}

bool RenderElement::isSVGElementOrSVGViewportContainerHelper() const
{
    return is<SVGElement>(element()) || is<RenderSVGViewportContainer>(*this);
}

FloatSize RenderElement::determineSVGViewportSizeHelper() const
{
    RefPtr viewportElement = dynamicDowncast<SVGElement>(element());

    // RenderSVGViewportContainer is the only possible anonymous renderer in the SVG tree.
    if (!viewportElement && document().settings().layerBasedSVGEngineEnabled()) {
        if (auto* container = dynamicDowncast<RenderSVGViewportContainer>(*this))
            viewportElement = &container->svgSVGElement();
    }

    if (!viewportElement)
        return { };

    // FIXME: [LBSE] Upstream: Cache the immutable SVGLengthContext per SVGElement, to avoid the repeated RenderSVGRoot size queries in determineViewport().
    return SVGLengthContext(viewportElement.get()).viewportSize().value_or(FloatSize { });
}

bool RenderElement::isHTMLTableOrTableCellElementForSwift() const
{
    return isAnyOf<HTMLTableElement, HTMLTableCellElement>(element());
}

const RenderHTMLCanvas* RenderElement::asRenderHTMLCanvasForSwift() const
{
    return dynamicDowncast<RenderHTMLCanvas>(this);
}

void RenderElement::scheduleCursorUpdateIfNeededForSwift()
{
#if !PLATFORM(IOS_FAMILY)
    frame().eventHandler().scheduleCursorUpdate();
#endif
}

void RenderElement::notifyAXObjectCacheInertOrVisibilityChangeForSwift()
{
    Ref document = this->document();
    if (CheckedPtr cache = document->existingAXObjectCache())
        cache->onInertOrVisibilityChange(*this);
}

void RenderElement::updateNamedPageRendererCountForSwift(bool increment)
{
    if (increment)
        view().frameView().layoutContext().incrementRenderersWithNamedPage();
    else
        view().frameView().layoutContext().decrementRenderersWithNamedPage();
}

void RenderElement::notifyTextManipulationControllerIfDisplayedForSwift()
{
    RefPtr protectedElement = element();
    if (protectedElement && protectedElement->shouldNotifyTextManipulationControllerIfDisplayed() && !isSkippedContent()) {
        protectedElement->clearShouldNotifyTextManipulationControllerIfDisplayed();
        if (auto* textManipulationController = document().textManipulationControllerIfExists())
            textManipulationController->didAddOrCreateRendererForNode(*protectedElement);
    }
}

void RenderElement::notifyScrollAnchoringControllerForSwift(const RenderLayerModelObject* ancestorWithScrollableArea)
{
    CheckedPtr<ScrollAnchoringController> controller;
    if (ancestorWithScrollableArea && ancestorWithScrollableArea->hasLayer()) {
        if (CheckedPtr scrollableArea = ancestorWithScrollableArea->layer()->scrollableArea())
            controller = scrollableArea->scrollAnchoringController();
    } else
        controller = protect(view().frameView())->scrollAnchoringController();
    if (controller)
        controller->notifyChildHadSuppressingStyleChange(*this);
}

void RenderElement::logScrollAnchoringSuppressionStyleChangeForSwift() const
{
    LOG_WITH_STREAM(ScrollAnchoring, stream << "RenderElement::styleDidChange: scroll anchoring suppression style change on " << *this);
}

void RenderElement::paintWithViewForSwift(NOESCAPE PaintInfoView paintInfo, LayoutPoint childPoint)
{
    paint(*paintInfo, childPoint);
}

std::optional<IntBoxExtent> RenderElement::calculateStyleFilterOutsetsForSwift() const
{
    return style().filter().calculateOutsets(style().usedZoomForLength());
}

bool RenderElement::borderImageCanRenderAndIsLoadedForSwift() const
{
    RefPtr borderImage = style().borderImageSource().tryStyleImage();
    return borderImage && borderImage->canRender(this) && borderImage->isLoaded(this);
}

std::optional<bool> RenderElement::htmlImageElementAllowsAnimationForSwift() const
{
    if (RefPtr imageElement = dynamicDowncast<HTMLImageElement>(element()))
        return imageElement->allowsAnimation();
    return std::nullopt;
}

bool RenderElement::selectionShouldShowBlockCursorAndIsCaretForSwift() const
{
    return frame().selection().shouldShowBlockCursor() && frame().selection().isCaret();
}

std::optional<Color> RenderElement::authorSelectionBackgroundColorForSwift() const
{
    CheckedPtr pseudoStyle = selectionPseudoStyle();
    if (pseudoStyle && pseudoStyle->hasAuthorHighlightColors()) {
        auto color = pseudoStyle->visitedDependentUsedBackgroundColorApplyingColorFilter();
        if (color.isValid())
            return color;
    }
    return std::nullopt;
}

Color RenderElement::transformSelectionBackgroundColorForSwift(std::optional<Color> color, OptionSet<StyleColorOptions> colorOptions) const
{
    return theme().transformSelectionBackgroundColor(color.value_or(protect(style())->visitedDependentColorApplyingColorFilter()), colorOptions);
}

bool RenderElement::frameSelectionIsFocusedAndActiveForSwift() const
{
    return frame().selection().isFocusedAndActive();
}

Color RenderElement::selectionBackgroundColorForSwift(bool active, OptionSet<StyleColorOptions> colorOptions) const
{
    return active ? theme().activeSelectionBackgroundColor(colorOptions) : theme().inactiveSelectionBackgroundColor(colorOptions);
}

bool RenderElement::scrollMarginBoxIsZeroForSwift() const
{
    return Style::isZero(style().scrollMarginBox());
}

LayoutBoxExtent RenderElement::scrollMarginExtentForRectForSwift(LayoutRect anchorRect) const
{
    return Style::extentForRect(style().scrollMarginBox(), anchorRect, style().usedZoomForLength());
}

void RenderElement::paintOutlineWithOutlinePainterForSwift(NOESCAPE PaintInfoView paintInfo, LayoutRect paintRect)
{
    Paint::OutlinePainter { *paintInfo }.paintOutline(*this, paintRect);
}

void RenderElement::collectAndIssueRepaintForOutlineAutoForSwift(float outlineSize)
{
    auto focusRingRects = Paint::OutlinePainter::collectFocusRingRects(*this, LayoutPoint(), containerForRepaint().renderer.get());
    LayoutRect repaintRect;
    for (auto rect : focusRingRects) {
        rect.inflate(outlineSize);
        repaintRect.unite(rect);
    }
    repaintRectangle(repaintRect);
}

bool RenderElement::htmlImageElementDisallowsOrientationOverrideForSwift() const
{
    auto* imageElement = dynamicDowncast<HTMLImageElement>(element());
    return imageElement && !imageElement->allowsOrientationOverride();
}

std::optional<float> RenderElement::resolvedFixedStyleHeightForAutosizingForSwift(const RenderObject& renderer)
{
    const Style::ComputedStyle& style = renderer.style();
    if (auto fixedHeight = style.height().tryFixed())
        return fixedHeight->resolveZoom(style.usedZoomForLength());
    return std::nullopt;
}

int RenderElement::textAutoSizingFixedHeightDepthForSwift()
{
    return TextAutoSizingFixedHeightDepth;
}

bool RenderElement::isAXCustomColorPaintPhaseForSwift(PaintPhase phase)
{
#if ENABLE(AX_CUSTOM_COLOR_MODE)
    return phase == PaintPhase::AXCustomColorComputeBackdrops || phase == PaintPhase::AXCustomColorCollectBackgrounds;
#else
    UNUSED_PARAM(phase);
    return false;
#endif
}

bool RenderElement::updateOrResetTextAutoSizingForSwift(bool reset)
{
    RefPtr document = view().frameView().frame().document();
    if (!document)
        return false;
    if (reset) {
        LOG(TextAutosizing, "RenderElement::resetTextAutosizing()");
        document->textAutoSizing().reset();
    } else
        document->textAutoSizing().updateRenderTree();
    return true;
}

}
