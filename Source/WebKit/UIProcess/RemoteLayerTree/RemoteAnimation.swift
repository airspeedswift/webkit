// Copyright (C) 2026 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
// BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.

import WebKit_Internal

#if ENABLE_THREADED_ANIMATIONS

// The JSON a test reads to check a layer's remote animations. Its numbers are formatted as WTF::TextStream formats
// them, two fixed decimals.

private func jsonForTesting(_ time: WebCore.WebAnimationTime) -> WebKit.RefJSONValue {
    // A time in seconds goes through TextStream's Seconds operator, which appends its own "s".
    if let seconds = time.time().value {
        return WTF.JSONImpl.Value.create(WTF.String(WTF.String.numberToStringFixedWidth(seconds.value(), 2).description + "ss"))
    }
    if let percentage = time.percentage().value {
        return WTF.JSONImpl.Value.create(WTF.String(WTF.String.numberToStringFixedWidth(percentage, 2).description + "%"))
    }
    assertionFailure("A time that is neither seconds nor a percentage")
    return WTF.JSONImpl.Value.create(WTF.String())
}

private func jsonForTesting(_ time: WebCore.WebAnimationTime?) -> WebKit.RefJSONValue {
    guard let time else {
        return WTF.JSONImpl.Value.null()
    }
    return jsonForTesting(time)
}

private func jsonForTesting(_ compositeOperation: WebCore.CompositeOperation?) -> WebKit.RefJSONValue {
    guard let compositeOperation else {
        return WTF.JSONImpl.Value.null()
    }
    return jsonForTesting(compositeOperation)
}

private func jsonForTesting(_ compositeOperation: WebCore.CompositeOperation) -> WebKit.RefJSONValue {
    switch compositeOperation {
    case .Replace:
        return WTF.JSONImpl.Value.create(WTF.String("replace"))
    case .Add:
        return WTF.JSONImpl.Value.create(WTF.String("add"))
    case .Accumulate:
        return WTF.JSONImpl.Value.create(WTF.String("accumulate"))
    @unknown default:
        assertionFailure("An unknown composite operation")
        return WTF.JSONImpl.Value.null()
    }
}

private func jsonForTesting(_ timingFunction: WebCore.TimingFunction?) -> WebKit.RefJSONValue {
    guard let timingFunction else {
        return WTF.JSONImpl.Value.null()
    }
    return WTF.JSONImpl.Value.create(timingFunction.cssText())
}

private func jsonForTesting(_ direction: WebCore.PlaybackDirection) -> WTF.String {
    switch direction {
    case .Normal:
        return WTF.String("normal")
    case .Reverse:
        return WTF.String("reverse")
    case .Alternate:
        return WTF.String("alternate")
    case .AlternateReverse:
        return WTF.String("alternate-reverse")
    @unknown default:
        assertionFailure("An unknown playback direction")
        return WTF.String("")
    }
}

private func jsonForTesting(_ fillMode: WebCore.FillMode) -> WTF.String {
    switch fillMode {
    case .None:
        return WTF.String("none")
    case .Forwards:
        return WTF.String("forwards")
    case .Backwards:
        return WTF.String("backwards")
    case .Both:
        return WTF.String("both")
    case .Auto:
        return WTF.String("auto")
    @unknown default:
        assertionFailure("An unknown fill mode")
        return WTF.String("")
    }
}

private func jsonForTesting(_ timing: WebCore.AnimationEffectTiming) -> WebKit.RefJSONObject {
    let object = WTF.JSONImpl.Object.create()
    object.ptr().setString(WTF.String("direction"), jsonForTesting(timing.direction))
    object.ptr().setValue(WTF.String("easing"), consuming: jsonForTesting(timing.timingFunction.get()))
    object.ptr().setString(WTF.String("fill"), jsonForTesting(timing.fill))
    object.ptr().setDouble(WTF.String("iterationStart"), timing.iterationStart)
    object.ptr().setDouble(WTF.String("iterations"), timing.iterations)
    object.ptr().setValue(WTF.String("startDelay"), consuming: jsonForTesting(timing.startDelay))
    object.ptr().setValue(WTF.String("endDelay"), consuming: jsonForTesting(timing.endDelay))
    object.ptr().setValue(WTF.String("iterationDuration"), consuming: jsonForTesting(timing.iterationDuration))
    object.ptr().setValue(WTF.String("activeDuration"), consuming: jsonForTesting(timing.activeDuration))
    object.ptr().setValue(WTF.String("endTime"), consuming: jsonForTesting(timing.endTime))
    return object
}

private func stringForTesting(_ property: WebCore.AcceleratedEffectProperty) -> WTF.String {
    switch property {
    case .Opacity:
        return WTF.String("opacity")
    case .Transform:
        return WTF.String("transform")
    case .Translate:
        return WTF.String("translate")
    case .Rotate:
        return WTF.String("rotate")
    case .Scale:
        return WTF.String("scale")
    case .OffsetPath:
        return WTF.String("offsetPath")
    case .OffsetDistance:
        return WTF.String("offsetDistance")
    case .OffsetPosition:
        return WTF.String("offsetPosition")
    case .OffsetAnchor:
        return WTF.String("offsetAnchor")
    case .OffsetRotate:
        return WTF.String("offsetRotate")
    case .Filter:
        return WTF.String("filter")
    case .BackdropFilter:
        return WTF.String("backdropFilter")
    @unknown default:
        assertionFailure("An unknown accelerated effect property")
        return WTF.String("")
    }
}

// TextStream writes a number with two fixed decimals.
private func textForTesting(_ value: Double) -> Swift.String {
    WTF.String.numberToStringFixedWidth(value, 2).description
}

private func textForTesting(_ operation: WebCore.TransformOperation) -> WTF.String {
    if let matrixOperation = WebKit.matrixTransformOperationForSwift(operation).get() {
        let matrix = matrixOperation.matrix()
        let values: [Double] = [matrix.a(), matrix.b(), matrix.c(), matrix.d(), matrix.e(), matrix.f()]
        let text: Swift.String = values.map(textForTesting).joined(separator: ", ")
        return WTF.String("matrix(\(text))")
    }
    if let matrix3DOperation = WebKit.matrix3DTransformOperationForSwift(operation).get() {
        let matrix = matrix3DOperation.matrix()
        let values: [Double] = [
            matrix.m11(), matrix.m12(), matrix.m13(), matrix.m14(),
            matrix.m21(), matrix.m22(), matrix.m23(), matrix.m24(),
            matrix.m31(), matrix.m32(), matrix.m33(), matrix.m34(),
            matrix.m41(), matrix.m42(), matrix.m43(), matrix.m44(),
        ]
        let text: Swift.String = values.map(textForTesting).joined(separator: ", ")
        return WTF.String("matrix3d(\(text))")
    }
    if let perspective = WebKit.perspectiveTransformOperationForSwift(operation).get() {
        guard let perspectiveValue = perspective.perspective().value else {
            return WTF.String("perspective()")
        }
        let text: Swift.String = textForTesting(Double(perspectiveValue))
        return WTF.String("perspective(\(text))")
    }
    if let rotate = WebKit.rotateTransformOperationForSwift(operation).get() {
        let axis: Swift.String = [rotate.x(), rotate.y(), rotate.z()].map(textForTesting).joined(separator: ",")
        let angle: Swift.String = textForTesting(rotate.angle())
        return WTF.String("rotate(\(angle)deg,\(axis))")
    }
    if let scale = WebKit.scaleTransformOperationForSwift(operation).get() {
        let text: Swift.String = [scale.x(), scale.y(), scale.z()].map(textForTesting).joined(separator: ",")
        return WTF.String("scale(\(text))")
    }
    if let skew = WebKit.skewTransformOperationForSwift(operation).get() {
        let angleX: Swift.String = textForTesting(skew.angleX())
        let angleY: Swift.String = textForTesting(skew.angleY())
        return WTF.String("skew(\(angleX),\(angleY))")
    }
    if let translate = WebKit.translateTransformOperationForSwift(operation).get() {
        let values: [Float] = [translate.x(), translate.y(), translate.z()]
        let text: Swift.String = values.map { textForTesting(Double($0)) }.joined(separator: ",")
        return WTF.String("translate(\(text))")
    }
    assertionFailure("An unknown transform operation")
    return WTF.String("")
}

private func jsonForTesting(_ point: WebCore.FloatPoint) -> WebKit.RefJSONObject {
    let object = WTF.JSONImpl.Object.create()
    object.ptr().setDouble(WTF.String("x"), Double(point.x()))
    object.ptr().setDouble(WTF.String("y"), Double(point.y()))
    return object
}

private func jsonForTesting(_ x: Double, _ y: Double, _ z: Double) -> WebKit.RefJSONObject {
    let object = WTF.JSONImpl.Object.create()
    object.ptr().setDouble(WTF.String("x"), x)
    object.ptr().setDouble(WTF.String("y"), y)
    object.ptr().setDouble(WTF.String("z"), z)
    return object
}

private func jsonForTesting(
    _ values: borrowing WebCore.AcceleratedEffectValues,
    _ properties: WebKit.AcceleratedEffectProperties
) -> WebKit.RefJSONObject {
    let convertedValues = WTF.JSONImpl.Object.create()
    // OptionSet's iterator visits the set bits from the lowest.
    var remaining = properties.toRaw()
    while remaining != 0 {
        let bit = remaining & (0 &- remaining)
        remaining &= remaining &- 1
        guard let property = WebCore.AcceleratedEffectProperty(rawValue: bit) else {
            assertionFailure("An unknown accelerated effect property")
            continue
        }
        let propertyName = stringForTesting(property)
        switch property {
        case .Opacity:
            convertedValues.ptr().setDouble(propertyName, Double(values.opacity.value))
        case .Rotate:
            if let operation = values.rotate.get(), let rotate = WebKit.rotateTransformOperationForSwift(operation).get() {
                let object = jsonForTesting(rotate.x(), rotate.y(), rotate.z())
                object.ptr().setDouble(WTF.String("angle"), rotate.angle())
                WebKit.setObjectForSwift(convertedValues.ptr(), propertyName, object)
            } else {
                convertedValues.ptr().setValue(propertyName, consuming: WTF.JSONImpl.Value.null())
            }
        case .Scale:
            if let operation = values.scale.get(), let scale = WebKit.scaleTransformOperationForSwift(operation).get() {
                WebKit.setObjectForSwift(convertedValues.ptr(), propertyName, jsonForTesting(scale.x(), scale.y(), scale.z()))
            } else {
                convertedValues.ptr().setValue(propertyName, consuming: WTF.JSONImpl.Value.null())
            }
        case .Transform:
            if values.transform.isEmpty() {
                convertedValues.ptr().setValue(propertyName, consuming: WTF.JSONImpl.Value.null())
            } else {
                let convertedTransform = WTF.JSONImpl.Array.create()
                for index in 0..<values.transform.size() {
                    convertedTransform.ptr().pushString(textForTesting(values.transform[index].ptr()))
                }
                WebKit.setArrayForSwift(convertedValues.ptr(), propertyName, convertedTransform)
            }
        case .Translate:
            if let operation = values.translate.get(), let translate = WebKit.translateTransformOperationForSwift(operation).get() {
                let json = jsonForTesting(Double(translate.x()), Double(translate.y()), Double(translate.z()))
                WebKit.setObjectForSwift(convertedValues.ptr(), propertyName, json)
            } else {
                convertedValues.ptr().setValue(propertyName, consuming: WTF.JSONImpl.Value.null())
            }
        case .OffsetDistance:
            convertedValues.ptr().setDouble(propertyName, Double(values.offsetDistance.value))
        case .OffsetPosition:
            if WebKit.offsetPositionIsNormalForSwift(values.offsetPosition) {
                convertedValues.ptr().setString(propertyName, WTF.String("normal"))
            } else if let point = WebKit.offsetPositionPointForSwift(values.offsetPosition).value {
                WebKit.setObjectForSwift(convertedValues.ptr(), propertyName, jsonForTesting(point))
            } else {
                convertedValues.ptr().setString(propertyName, WTF.String("auto"))
            }
        case .OffsetAnchor:
            if let anchor = values.offsetAnchor.value.value {
                WebKit.setObjectForSwift(convertedValues.ptr(), propertyName, jsonForTesting(anchor))
            } else {
                convertedValues.ptr().setValue(propertyName, consuming: WTF.JSONImpl.Value.null())
            }
        case .OffsetRotate:
            if values.offsetRotate.hasAuto {
                convertedValues.ptr().setString(propertyName, WTF.String("auto"))
            } else {
                convertedValues.ptr().setDouble(propertyName, Double(values.offsetRotate.angle))
            }
        case .OffsetPath, .Filter, .BackdropFilter:
            // Not implemented.
            break
        @unknown default:
            assertionFailure("An unknown accelerated effect property")
        }
    }
    return convertedValues
}

extension WebKit.RemoteAnimationTimeline {
    @cxx
    @implementation
    func toJSONForTesting() -> WebKit.RefJSONObject {
        let object = WTF.JSONImpl.Object.create()
        object.ptr().setValue(WTF.String("currentTime"), consuming: jsonForTesting(currentTime()))
        object.ptr().setValue(WTF.String("duration"), consuming: jsonForTesting(duration().value))
        // JSON::Object::setInteger takes an int; tests read the identifier's low 32 bits.
        object.ptr().setInteger(WTF.String("identifier"), CInt(truncatingIfNeeded: identifier().objectValue().toUInt64()))
        return object
    }
}

extension WebKit.RemoteAnimation {
    @cxx
    @implementation
    func toJSONForTesting() -> WebKit.RefJSONObject {
        let effect = m_effect.ptr()
        let timeline = m_timeline.ptr()
        let resolvedTiming = effect.resolvedTimingForTesting(timeline.currentTime(), timeline.duration())

        let properties = WTF.JSONImpl.Array.create()
        // OptionSet's iterator visits the set bits from the lowest.
        var remaining = animatedProperties().toRaw()
        while remaining != 0 {
            let bit = remaining & (0 &- remaining)
            remaining &= remaining &- 1
            if let property = WebCore.AcceleratedEffectProperty(rawValue: bit) {
                properties.ptr().pushString(stringForTesting(property))
            }
        }

        let keyframes = WTF.JSONImpl.Array.create()
        for index in 0..<keyframeCountForTesting() {
            let convertedKeyframe = jsonForTesting(keyframeValuesForTesting(index), keyframeAnimatedPropertiesForTesting(index))
            convertedKeyframe.ptr().setDouble(WTF.String("offset"), keyframeOffsetForTesting(index))
            let composite = jsonForTesting(keyframeCompositeOperationForTesting(index).value)
            convertedKeyframe.ptr().setValue(WTF.String("composite"), consuming: composite)
            convertedKeyframe.ptr().setValue(WTF.String("easing"), consuming: jsonForTesting(keyframeTimingFunctionForTesting(index).get()))
            WebKit.pushObjectForSwift(keyframes.ptr(), convertedKeyframe)
        }

        let object = WTF.JSONImpl.Object.create()
        object.ptr().setValue(WTF.String("composite"), consuming: jsonForTesting(effect.compositeOperation()))
        object.ptr().setBoolean(WTF.String("paused"), effect.paused())
        object.ptr().setDouble(WTF.String("playbackRate"), effect.playbackRate())
        object.ptr().setValue(WTF.String("startTime"), consuming: jsonForTesting(effect.startTime().value))
        object.ptr().setValue(WTF.String("holdTime"), consuming: jsonForTesting(effect.holdTime().value))
        WebKit.setArrayForSwift(object.ptr(), WTF.String("properties"), properties)
        WebKit.setArrayForSwift(object.ptr(), WTF.String("keyframes"), keyframes)
        WebKit.setObjectForSwift(object.ptr(), WTF.String("timing"), jsonForTesting(timingForTesting()))
        WebKit.setObjectForSwift(object.ptr(), WTF.String("timeline"), timeline.toJSONForTesting())
        if let progress = resolvedTiming.transformedProgress.asOptional().value {
            object.ptr().setDouble(WTF.String("progress"), progress)
        }
        return object
    }
}

extension WebKit.RemoteAnimationStack {
    @cxx
    @implementation
    func toJSONForTesting() -> WebKit.RefJSONObject {
        let animations = WTF.JSONImpl.Array.create()
        var animatedProperties = WebKit.AcceleratedEffectProperties()
        for index in 0..<m_animations.size() {
            let animation = m_animations[index].ptr()
            animatedProperties.add(animation.animatedProperties())
            WebKit.pushObjectForSwift(animations.ptr(), animation.toJSONForTesting())
        }

        let object = WTF.JSONImpl.Object.create()
        WebKit.setArrayForSwift(object.ptr(), WTF.String("animations"), animations)
        WebKit.setObjectForSwift(object.ptr(), WTF.String("baseValues"), jsonForTesting(m_baseValues, animatedProperties))
        return object
    }
}

#endif
