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

import QuartzCore
import WebKit_Internal

/// Removes and adds the animations a layer's commit changed.
///
/// The animations are described by the web process, so every Core Animation message that takes one of their values goes
/// through an exception barrier. If Core Animation throws, the rest of this layer's animation changes are skipped.
///
/// It takes the whole `LayerProperties` rather than its nested `AnimationChanges`, which the generated C++ header could
/// name only where `LayerProperties` is complete.
///
/// `properties` is borrowed from the transaction being applied, which keeps it alive and unchanged until this returns.
@_expose(Cxx)
func updateRemoteLayerAnimations(
    _ layer: CALayer,
    _ host: WebKit.RemoteLayerTreeHost?,
    _ properties: borrowing WebKit.LayerProperties
) {
    for key in properties.animationChanges.keysOfAnimationsToRemove {
        guard WKRemoteLayerTreeBarrierRemoveAnimation(layer, key.createNSString().get()) else {
            return
        }
    }

    for index in 0..<properties.animationChanges.addedAnimations.size() {
        let keyAndProperties = properties.animationChanges.addedAnimations[index]
        guard WebCore.PlatformCAAnimation.isValidKeyPath(keyAndProperties.second.keyPath, keyAndProperties.second.animationType) else {
            assertionFailure("invalid key path for the animation's type")
            continue
        }
        guard let animation = makeAnimation(layer, host, keyAndProperties.second),
            WKRemoteLayerTreeBarrierAddAnimation(layer, animation, keyAndProperties.first.createNSString().get())
        else {
            return
        }
        WebKit.setDoesNotInheritTimingForSwift(layer)
    }
}

/// Returns nil if Core Animation threw on one of the animation's values.
private func makeAnimation(
    _ layer: CALayer,
    _ host: WebKit.RemoteLayerTreeHost?,
    _ properties: borrowing WebKit.PlatformCAAnimationRemoteProperties
) -> CAAnimation? {
    let keyPath = properties.keyPath.createNSString().get()
    let animation: CAAnimation
    switch properties.animationType {
    case .Basic:
        let basicAnimation = CABasicAnimation(keyPath: keyPath.map { String($0) })
        guard setFromAndToValues(basicAnimation, properties) else {
            return nil
        }
        if properties.timingFunctions.size() > 0 {
            guard let timingFunction = mediaTimingFunction(properties.timingFunctions[0].ptr(), properties.reverseTimingFunctions) else {
                return nil
            }
            basicAnimation.timingFunction = timingFunction
        }
        animation = basicAnimation

    case .Group:
        let animationGroup = CAAnimationGroup()
        if properties.animations.size() > 0 {
            var animations: [CAAnimation] = []
            animations.reserveCapacity(properties.animations.size())
            for index in 0..<properties.animations.size() {
                // The group's key path is checked for each child, not the child's; an invalid one leaves the group empty.
                guard WebCore.PlatformCAAnimation.isValidKeyPath(properties.keyPath, properties.animationType) else {
                    assertionFailure("invalid key path for the animation group")
                    continue
                }
                guard let childAnimation = makeAnimation(layer, host, properties.animations[index]) else {
                    return nil
                }
                animations.append(childAnimation)
            }
            animationGroup.animations = animations
        }
        animation = animationGroup

    case .Keyframe:
        let keyframeAnimation = CAKeyframeAnimation(keyPath: keyPath.map { String($0) })
        if properties.keyValues.size() > 0 {
            var values: [Any] = []
            values.reserveCapacity(properties.keyValues.size())
            for index in 0..<properties.keyValues.size() {
                // A nil value skips the rest of the layer's changes.
                guard let value = animationValue(properties, index), let value else {
                    return nil
                }
                values.append(value)
            }
            keyframeAnimation.values = values
        }
        if properties.keyTimes.size() > 0 {
            var keyTimes: [NSNumber] = []
            keyTimes.reserveCapacity(properties.keyTimes.size())
            for index in 0..<properties.keyTimes.size() {
                keyTimes.append(NSNumber(value: properties.keyTimes[index]))
            }
            keyframeAnimation.keyTimes = keyTimes
        }
        if let timingFunction = properties.timingFunction.get() {
            // FIXME: handle reverse.
            guard let mediaTimingFunction = mediaTimingFunction(timingFunction, false) else {
                return nil
            }
            keyframeAnimation.timingFunction = mediaTimingFunction
        }
        if properties.timingFunctions.size() > 0 {
            var timingFunctions: [CAMediaTimingFunction] = []
            timingFunctions.reserveCapacity(properties.timingFunctions.size())
            for index in 0..<properties.timingFunctions.size() {
                guard let timingFunction = mediaTimingFunction(properties.timingFunctions[index].ptr(), properties.reverseTimingFunctions)
                else {
                    return nil
                }
                timingFunctions.append(timingFunction)
            }
            keyframeAnimation.timingFunctions = timingFunctions
        }
        animation = keyframeAnimation

    case .Spring:
        let springAnimation = CASpringAnimation(keyPath: keyPath.map { String($0) })
        guard setFromAndToValues(springAnimation, properties) else {
            return nil
        }
        if properties.timingFunctions.size() > 0,
            let spring = WebKit.springTimingFunctionForSwift(properties.timingFunctions[0].ptr()).get()
        {
            guard WKRemoteLayerTreeBarrierSetAnimationTimingProperty(springAnimation, .springMass, spring.mass()),
                WKRemoteLayerTreeBarrierSetAnimationTimingProperty(springAnimation, .springStiffness, spring.stiffness()),
                WKRemoteLayerTreeBarrierSetAnimationTimingProperty(springAnimation, .springDamping, spring.damping()),
                WKRemoteLayerTreeBarrierSetAnimationTimingProperty(springAnimation, .springInitialVelocity, spring.initialVelocity())
            else {
                return nil
            }
        }
        animation = springAnimation

    @unknown default:
        return nil
    }

    guard WKRemoteLayerTreeBarrierSetAnimationTimingProperty(animation, .beginTime, properties.beginTime),
        WKRemoteLayerTreeBarrierSetAnimationTimingProperty(animation, .duration, properties.duration),
        WKRemoteLayerTreeBarrierSetAnimationTimingProperty(animation, .timeOffset, properties.timeOffset),
        WKRemoteLayerTreeBarrierSetAnimationTimingProperty(animation, .repeatCount, Double(properties.repeatCount)),
        WKRemoteLayerTreeBarrierSetAnimationTimingProperty(animation, .speed, Double(properties.speed))
    else {
        return nil
    }
    animation.autoreverses = properties.autoReverses
    animation.isRemovedOnCompletion = properties.removedOnCompletion

    if let propertyAnimation = animation as? CAPropertyAnimation {
        propertyAnimation.isAdditive = properties.additive
        if properties.valueFunction != .NoValueFunction, let name = WebCore.toCAValueFunctionType(properties.valueFunction).get() {
            propertyAnimation.valueFunction = CAValueFunction(name: CAValueFunctionName(rawValue: String(name)))
        }
    }

    if properties.fillMode != .NoFillMode, let fillMode = WebCore.toCAFillModeType(properties.fillMode).get() {
        animation.fillMode = CAMediaTimingFillMode(rawValue: String(fillMode))
    }

    if properties.hasExplicitBeginTime {
        animation.setValue(true, forKey: String(WKExplicitBeginTimeFlag))
    }

    if let host, let layerID = Optional(fromCxx: WebKit.RemoteLayerTreeNode.layerID(layer)) {
        animation.delegate = host.ensureAnimationDelegateForSwift(layerID) as? any CAAnimationDelegate
    }

    WebKit.setHighFrameRateForSwift(animation)

    return animation
}

/// Sets a basic or spring animation's from and to values; false if Core Animation threw on one.
private func setFromAndToValues(
    _ animation: CABasicAnimation,
    _ properties: borrowing WebKit.PlatformCAAnimationRemoteProperties
) -> Bool {
    guard properties.keyValues.size() > 1 else {
        return true
    }
    guard let fromValue = animationValue(properties, 0), let toValue = animationValue(properties, 1) else {
        return false
    }
    animation.fromValue = fromValue
    animation.toValue = toValue
    return true
}

/// The Core Animation value for one of the animation's key values, which is nil for a filter Core Animation has no
/// value for; nil if Core Animation threw on it.
private func animationValue(_ properties: borrowing WebKit.PlatformCAAnimationRemoteProperties, _ index: Int) -> Any?? {
    if let number = Optional(fromCxx: properties.keyValueNumberForSwift(index)) {
        return NSNumber(value: number)
    }
    if let color = Optional(fromCxx: properties.keyValueColorForSwift(index)) {
        let rgba: UInt32 = WebKit.packedSRGBAForSwift(color)
        let components: [NSNumber] = [
            NSNumber(value: UInt8(truncatingIfNeeded: rgba >> 24)),
            NSNumber(value: UInt8(truncatingIfNeeded: rgba >> 16)),
            NSNumber(value: UInt8(truncatingIfNeeded: rgba >> 8)),
            NSNumber(value: UInt8(truncatingIfNeeded: rgba)),
        ]
        return components
    }
    if let point = Optional(fromCxx: properties.keyValuePointForSwift(index)) {
        return [NSNumber(value: point.x()), NSNumber(value: point.y()), NSNumber(value: point.z())]
    }
    if let matrix = Optional(fromCxx: properties.keyValueTransformForSwift(index)) {
        return NSValue(caTransform3D: caTransform3D(matrix))
    }
    guard let filter = properties.keyValueFilterForSwift(index).get() else {
        return .some(nil)
    }
    var threw = false
    let value = WebKit.filterValueForSwift(filter, &threw)
    guard !threw else {
        return nil
    }
    return .some(value.get())
}

/// Returns nil if Core Animation threw on the timing function's values.
private func mediaTimingFunction(_ function: WebCore.TimingFunction, _ reverse: Bool) -> CAMediaTimingFunction? {
    var threw = false
    let mediaTimingFunction = WebKit.mediaTimingFunctionForSwift(function, reverse, &threw)
    guard !threw else {
        return nil
    }
    return mediaTimingFunction.get()
}

/// TransformationMatrix's `operator CATransform3D`, which Swift does not import on every platform: each entry narrowed
/// to float, as WebCore's does.
private func caTransform3D(_ matrix: borrowing WebCore.TransformationMatrix) -> CATransform3D {
    func entry(_ value: Double) -> CGFloat { CGFloat(Float(value)) }
    return CATransform3D(
        m11: entry(matrix.m11()),
        m12: entry(matrix.m12()),
        m13: entry(matrix.m13()),
        m14: entry(matrix.m14()),
        m21: entry(matrix.m21()),
        m22: entry(matrix.m22()),
        m23: entry(matrix.m23()),
        m24: entry(matrix.m24()),
        m31: entry(matrix.m31()),
        m32: entry(matrix.m32()),
        m33: entry(matrix.m33()),
        m34: entry(matrix.m34()),
        m41: entry(matrix.m41()),
        m42: entry(matrix.m42()),
        m43: entry(matrix.m43()),
        m44: entry(matrix.m44())
    )
}

// MARK: Text

extension WebKit.PlatformCAAnimationRemoteProperties {
    @cxx
    @implementation
    static func describe(_ animation: WebKit.PlatformCAAnimationRemoteProperties, _ indent: Int32) -> WTF.String {
        var ts = RemoteLayerTreeTextStream(indent: Int(indent))
        animation.write(&ts)
        return ts.release
    }

    // operator<<(TextStream&, const PlatformCAAnimationRemote::Properties&).
    private func write(_ ts: inout RemoteLayerTreeTextStream) {
        typealias TextStream = RemoteLayerTreeTextStream
        let animationType = animationType
        ts.append("type=")
        ts.append(WebKit.textForSwift(animationType, Int32(ts.indent)).description)
        ts.append(" keyPath=")
        ts.append(keyPath.description)

        if beginTime != 0 {
            ts.dumpProperty("beginTime", TextStream.format(beginTime))
        }
        if duration != 0 {
            ts.dumpProperty("duration", TextStream.format(duration))
        }
        if timeOffset != 0 {
            ts.dumpProperty("timeOffset", TextStream.format(timeOffset))
        }
        ts.dumpProperty("repeatCount", TextStream.format(Double(repeatCount)))
        if speed != 1 {
            ts.dumpProperty("speed", TextStream.format(Double(speed)))
        }
        let fillMode = fillMode
        let valueFunction = valueFunction
        ts.dumpProperty("fillMode", WebKit.textForSwift(fillMode, Int32(ts.indent + 1)).description)
        ts.dumpProperty("valueFunction", WebKit.textForSwift(valueFunction, Int32(ts.indent + 1)).description)
        if let timingFunction = timingFunction.get() {
            ts.dumpProperty("timing function", WebKit.textForSwift(timingFunction, Int32(ts.indent + 1)).description)
        }
        if autoReverses {
            ts.dumpProperty("autoReverses", TextStream.format(autoReverses))
        }
        if !removedOnCompletion {
            ts.dumpProperty("removedOnCompletion", TextStream.format(removedOnCompletion))
        }
        if additive {
            ts.dumpProperty("additive", TextStream.format(additive))
        }
        if reverseTimingFunctions {
            ts.dumpProperty("reverseTimingFunctions", TextStream.format(reverseTimingFunctions))
        }
        if hasExplicitBeginTime {
            ts.dumpProperty("hasExplicitBeginTime", TextStream.format(hasExplicitBeginTime))
        }

        ts.append("\n")
        ts.increaseIndent()
        ts.writeIndent()
        ts.append("(keyframes")
        ts.increaseIndent()

        let keyValueCount = keyValues.size()
        let keyTimeCount = keyTimes.size()
        let timingFunctionCount = timingFunctions.size()
        for index in 0..<max(keyValueCount, keyTimeCount, timingFunctionCount) {
            ts.append("\n")
            ts.writeIndent()
            ts.append("(keyframe " + String(index))
            if index < keyTimeCount {
                ts.dumpProperty("time", TextStream.format(Double(keyTimes[index])))
            }
            if index < timingFunctionCount {
                let timingFunction = timingFunctions[index]
                ts.dumpProperty("timing function", WebKit.textForSwift(timingFunction, Int32(ts.indent + 1)).description)
            }
            if index < keyValueCount {
                ts.group { ts in
                    ts.append("value ")
                    ts.append(keyValueText(index, Int32(ts.indent)))
                }
            }
            ts.append(")")
        }

        ts.decreaseIndent()
        ts.decreaseIndent()

        if animations.size() > 0 {
            ts.append("\n")
            ts.increaseIndent()
            ts.writeIndent()
            ts.append("(animations")
            ts.increaseIndent()

            for index in 0..<animations.size() {
                ts.append("\n")
                ts.writeIndent()
                ts.append("(animation ")
                animations[index].write(&ts)
                ts.append(")")
            }

            ts.decreaseIndent()
            ts.decreaseIndent()
        }
    }

    private func keyValueText(_ index: Int, _ indent: Int32) -> String {
        if let number = Optional(fromCxx: keyValueNumberForSwift(index)) {
            return "number=" + RemoteLayerTreeTextStream.format(Double(number))
        }
        if let color = Optional(fromCxx: keyValueColorForSwift(index)) {
            return "color=" + WebKit.textForSwift(color, indent).description
        }
        if let point = Optional(fromCxx: keyValuePointForSwift(index)) {
            return "point=" + WebKit.textForSwift(point, indent).description
        }
        if let matrix = Optional(fromCxx: keyValueTransformForSwift(index)) {
            return "transform=" + WebKit.textForSwift(matrix, indent).description
        }
        if let filter = keyValueFilterForSwift(index).get() {
            return "filter=" + WebKit.textForSwift(filter, indent).description
        }
        return ""
    }
}

// The animation's properties, which the layer's commit sends to the UI process.
extension WebKit.PlatformCAAnimationRemote {
    @cxx
    @implementation
    override func copy() -> WebKit.PlatformCAAnimationRefForSwift {
        let copy = Self.create(m_properties.animationType, m_properties.keyPath)
        let animation = copy.get()
        animation.setBeginTime(m_properties.beginTime)
        animation.setDuration(m_properties.duration)
        animation.setSpeed(m_properties.speed)
        animation.setTimeOffset(m_properties.timeOffset)
        animation.setRepeatCount(m_properties.repeatCount)
        animation.setAutoreverses(m_properties.autoReverses)
        animation.setFillMode(m_properties.fillMode)
        animation.setRemovedOnCompletion(m_properties.removedOnCompletion)
        animation.setAdditive(m_properties.additive)
        animation.copyTimingFunctionFrom(self)
        animation.setValueFunction(m_properties.valueFunction)

        WebKit.asPlatformCAAnimationRemoteForSwift(animation).setHasExplicitBeginTime(m_properties.hasExplicitBeginTime)

        // Copy the specific Basic or Keyframe values.
        if m_properties.animationType == .Keyframe {
            animation.copyValuesFrom(self)
            animation.copyKeyTimesFrom(self)
            animation.copyTimingFunctionsFrom(self)
        } else {
            animation.copyFromValueFrom(self)
            animation.copyToValueFrom(self)
        }

        animation.copyAnimationsFrom(self)
        return copy
    }

    @cxx
    @implementation
    override func keyPath() -> WTF.String {
        m_properties.keyPath
    }

    @cxx
    @implementation
    override func beginTime() -> CFTimeInterval {
        m_properties.beginTime
    }

    @cxx
    @implementation
    override func setBeginTime(_ value: CFTimeInterval) {
        m_properties.beginTime = value

        // Also set a flag to tell us if we've passed in a 0 value. The flag is needed because later beginTime will get
        // changed to the time at which it fired and we need to know whether or not it was 0 to begin with.
        if value != 0 {
            m_properties.hasExplicitBeginTime = true
        }
    }

    @cxx
    @implementation
    override func duration() -> CFTimeInterval {
        m_properties.duration
    }

    @cxx
    @implementation
    override func setDuration(_ value: CFTimeInterval) {
        m_properties.duration = value
    }

    @cxx
    @implementation
    override func speed() -> Float {
        m_properties.speed
    }

    @cxx
    @implementation
    override func setSpeed(_ value: Float) {
        m_properties.speed = value
    }

    @cxx
    @implementation
    override func timeOffset() -> CFTimeInterval {
        m_properties.timeOffset
    }

    @cxx
    @implementation
    override func setTimeOffset(_ value: CFTimeInterval) {
        m_properties.timeOffset = value
    }

    @cxx
    @implementation
    override func repeatCount() -> Float {
        m_properties.repeatCount
    }

    @cxx
    @implementation
    override func setRepeatCount(_ value: Float) {
        m_properties.repeatCount = value
    }

    @cxx
    @implementation
    override func autoreverses() -> Bool {
        m_properties.autoReverses
    }

    @cxx
    @implementation
    override func setAutoreverses(_ value: Bool) {
        m_properties.autoReverses = value
    }

    @cxx
    @implementation
    override func fillMode() -> WebCore.PlatformCAAnimationFillModeType {
        m_properties.fillMode
    }

    @cxx
    @implementation
    override func setFillMode(_ value: WebCore.PlatformCAAnimationFillModeType) {
        m_properties.fillMode = value
    }

    @cxx
    @implementation
    override func setTimingFunction(_ value: WebCore.TimingFunction?, _ reverse: Bool) {
        // The C++ dereferenced the timing function without a check; a missing one still stops here.
        guard let value else {
            preconditionFailure("setTimingFunction without a timing function")
        }
        m_properties.timingFunction = .init(value.clone().ptr())
    }

    @cxx
    @implementation
    override func copyTimingFunctionFrom(_ value: borrowing WebCore.PlatformCAAnimation) {
        m_properties.timingFunction = WebKit.asPlatformCAAnimationRemoteForSwift(value).m_properties.timingFunction
    }

    @cxx
    @implementation
    override func isRemovedOnCompletion() -> Bool {
        m_properties.removedOnCompletion
    }

    @cxx
    @implementation
    override func setRemovedOnCompletion(_ value: Bool) {
        m_properties.removedOnCompletion = value
    }

    @cxx
    @implementation
    override func isAdditive() -> Bool {
        m_properties.additive
    }

    @cxx
    @implementation
    override func setAdditive(_ value: Bool) {
        m_properties.additive = value
    }

    @cxx
    @implementation
    override func valueFunction() -> WebCore.PlatformCAAnimationValueFunctionType {
        m_properties.valueFunction
    }

    @cxx
    @implementation
    override func setValueFunction(_ value: WebCore.PlatformCAAnimationValueFunctionType) {
        m_properties.valueFunction = value
    }

    @cxx
    @implementation
    override func setFromValue(_ value: Float) {
        if m_properties.animationType != .Basic {
            return
        }
        m_properties.keyValues.resize(2)
        m_properties.setKeyValueForSwift(0, value)
    }

    @cxx
    @implementation
    override func setFromValue(_ operation: borrowing WebCore.FilterOperation) {
        if m_properties.animationType != .Basic {
            return
        }
        m_properties.keyValues.resize(2)
        m_properties.setKeyValueForSwift(0, operation)
    }

    @cxx
    @implementation
    override func setToValue(_ value: Float) {
        if m_properties.animationType != .Basic {
            return
        }
        m_properties.keyValues.resize(2)
        m_properties.setKeyValueForSwift(1, value)
    }

    @cxx
    @implementation
    override func setToValue(_ operation: borrowing WebCore.FilterOperation) {
        if m_properties.animationType != .Basic {
            return
        }
        m_properties.keyValues.resize(2)
        m_properties.setKeyValueForSwift(1, operation)
    }

    @cxx
    @implementation
    func setFromTransformByValue(_ value: WebCore.TransformationMatrix) {
        if m_properties.animationType != .Basic {
            return
        }
        m_properties.keyValues.resize(2)
        m_properties.setKeyValueForSwift(0, value)
    }

    @cxx
    @implementation
    func setFromPointByValue(_ value: WebCore.FloatPoint3D) {
        if m_properties.animationType != .Basic {
            return
        }
        m_properties.keyValues.resize(2)
        m_properties.setKeyValueForSwift(0, value)
    }

    @cxx
    @implementation
    func setFromColorByValue(_ value: WebCore.Color) {
        if m_properties.animationType != .Basic {
            return
        }
        m_properties.keyValues.resize(2)
        m_properties.setKeyValueForSwift(0, value)
    }

    @cxx
    @implementation
    func setToTransformByValue(_ value: WebCore.TransformationMatrix) {
        if m_properties.animationType != .Basic {
            return
        }
        m_properties.keyValues.resize(2)
        m_properties.setKeyValueForSwift(1, value)
    }

    @cxx
    @implementation
    func setToPointByValue(_ value: WebCore.FloatPoint3D) {
        if m_properties.animationType != .Basic {
            return
        }
        m_properties.keyValues.resize(2)
        m_properties.setKeyValueForSwift(1, value)
    }

    @cxx
    @implementation
    func setToColorByValue(_ value: WebCore.Color) {
        if m_properties.animationType != .Basic {
            return
        }
        m_properties.keyValues.resize(2)
        m_properties.setKeyValueForSwift(1, value)
    }

    @cxx
    @implementation
    override func copyFromValueFrom(_ value: borrowing WebCore.PlatformCAAnimation) {
        let other = WebKit.asPlatformCAAnimationRemoteForSwift(value)
        if other.m_properties.keyValues.isEmpty() {
            return
        }
        m_properties.keyValues.resize(2)
        m_properties.keyValues[0] = other.m_properties.keyValues[0]
    }

    @cxx
    @implementation
    override func copyToValueFrom(_ value: borrowing WebCore.PlatformCAAnimation) {
        let other = WebKit.asPlatformCAAnimationRemoteForSwift(value)
        if other.m_properties.keyValues.size() < 2 {
            return
        }
        m_properties.keyValues.resize(2)
        m_properties.keyValues[1] = other.m_properties.keyValues[1]
    }

    @cxx
    @implementation
    override func copyValuesFrom(_ value: borrowing WebCore.PlatformCAAnimation) {
        m_properties.keyValues = WebKit.asPlatformCAAnimationRemoteForSwift(value).m_properties.keyValues
    }

    @cxx
    @implementation
    override func copyKeyTimesFrom(_ value: borrowing WebCore.PlatformCAAnimation) {
        m_properties.keyTimes = WebKit.asPlatformCAAnimationRemoteForSwift(value).m_properties.keyTimes
    }

    @cxx
    @implementation
    override func copyTimingFunctionsFrom(_ value: borrowing WebCore.PlatformCAAnimation) {
        let other = WebKit.asPlatformCAAnimationRemoteForSwift(value)
        m_properties.timingFunctions = other.m_properties.timingFunctions
        m_properties.reverseTimingFunctions = other.m_properties.reverseTimingFunctions
    }

    @cxx
    @implementation
    override func copyAnimationsFrom(_ value: borrowing WebCore.PlatformCAAnimation) {
        m_properties.animations = WebKit.asPlatformCAAnimationRemoteForSwift(value).m_properties.animations
    }
}
