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

#include <WebCore/AcceleratedEffectValues.h>
#include <WebCore/Matrix3DTransformOperation.h>
#include <WebCore/MatrixTransformOperation.h>
#include <WebCore/PerspectiveTransformOperation.h>
#include <WebCore/RotateTransformOperation.h>
#include <WebCore/ScaleTransformOperation.h>
#include <WebCore/SkewTransformOperation.h>
#include <WebCore/TranslateTransformOperation.h>
#include <wtf/JSONValues.h>

namespace WebKit {

using AcceleratedEffectProperties = OptionSet<WebCore::AcceleratedEffectProperty>;

// Swift cannot downcast a foreign reference type, nor switch over a Variant.
inline RefPtr<WebCore::MatrixTransformOperation> matrixTransformOperationForSwift(WebCore::TransformOperation& operation) { return dynamicDowncast<WebCore::MatrixTransformOperation>(operation); }
inline RefPtr<WebCore::Matrix3DTransformOperation> matrix3DTransformOperationForSwift(WebCore::TransformOperation& operation) { return dynamicDowncast<WebCore::Matrix3DTransformOperation>(operation); }
inline RefPtr<WebCore::PerspectiveTransformOperation> perspectiveTransformOperationForSwift(WebCore::TransformOperation& operation) { return dynamicDowncast<WebCore::PerspectiveTransformOperation>(operation); }
inline RefPtr<WebCore::RotateTransformOperation> rotateTransformOperationForSwift(WebCore::TransformOperation& operation) { return dynamicDowncast<WebCore::RotateTransformOperation>(operation); }
inline RefPtr<WebCore::ScaleTransformOperation> scaleTransformOperationForSwift(WebCore::TransformOperation& operation) { return dynamicDowncast<WebCore::ScaleTransformOperation>(operation); }
inline RefPtr<WebCore::SkewTransformOperation> skewTransformOperationForSwift(WebCore::TransformOperation& operation) { return dynamicDowncast<WebCore::SkewTransformOperation>(operation); }
inline RefPtr<WebCore::TranslateTransformOperation> translateTransformOperationForSwift(WebCore::TransformOperation& operation) { return dynamicDowncast<WebCore::TranslateTransformOperation>(operation); }
inline bool offsetPositionIsNormalForSwift(const WebCore::AcceleratedEffectOffsetPosition& position) { return WTF::holdsAlternative<WebCore::AcceleratedEffectOffsetPosition::Normal>(position.value); }
inline std::optional<WebCore::FloatPoint> offsetPositionPointForSwift(const WebCore::AcceleratedEffectOffsetPosition& position)
{
    if (auto* point = std::get_if<WebCore::FloatPoint>(&position.value))
        return *point;
    return std::nullopt;
}

// Swift cannot convert a Ref<JSON::Object> or Ref<JSON::Array> to the Ref<JSON::ObjectBase> or Ref<JSON::ArrayBase>
// these take.
inline void setObjectForSwift(JSON::Object& object, const String& name, Ref<JSON::Object> value) { object.setObject(name, WTF::move(value)); }
inline void setArrayForSwift(JSON::Object& object, const String& name, Ref<JSON::Array> value) { object.setArray(name, WTF::move(value)); }
inline void pushObjectForSwift(JSON::Array& array, Ref<JSON::Object> value) { array.pushObject(WTF::move(value)); }

}

#endif // ENABLE(THREADED_ANIMATIONS)
