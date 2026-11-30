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

// The multiple-line form of WTF::TextStream, for the remote layer tree's dumps: the same groups, indentation and
// number formats, so the text the logs and tests read does not change.
struct RemoteLayerTreeTextStream {
    private(set) var text = ""
    private(set) var indent: Int

    // A stream whose groups start at the indent of the C++ TextStream the text is written into.
    init(indent: Int = 0) {
        self.indent = indent
    }

    mutating func append(_ string: String) {
        text += string
    }

    // TextStream::startGroup() in multiple-line mode.
    mutating func startGroup() {
        text += "\n"
        text += String(repeating: "  ", count: indent)
        text += "("
        indent += 1
    }

    // TextStream::increaseIndent(), decreaseIndent() and writeIndent().
    mutating func increaseIndent() {
        indent += 1
    }

    mutating func decreaseIndent() {
        indent -= 1
    }

    mutating func writeIndent() {
        text += String(repeating: "  ", count: indent)
    }

    mutating func endGroup() {
        text += ")"
        indent -= 1
    }

    mutating func group(_ body: (inout Self) -> Void) {
        startGroup()
        body(&self)
        endGroup()
    }

    // TextStream::dumpProperty(name, value), with the value already in its TextStream form.
    mutating func dumpProperty(_ name: String, _ value: String) {
        startGroup()
        text += name
        text += " "
        text += value
        endGroup()
    }

    var release: WTF.String {
        WTF.String(text)
    }

    // TextStream << bool.
    static func format(_ value: Bool) -> String {
        value ? "1" : "0"
    }

    // TextStream << float and << double: fixed width with two decimals.
    static func format(_ value: Double) -> String {
        WTF.String.numberToStringFixedWidth(value, 2).description
    }

    // TextStream::FormatNumberRespectingIntegers: an integer when the value is within 0.0001 of its truncation.
    static func formatRespectingIntegers(_ value: Double) -> String {
        // truncateDoubleToInt32, for the values a dump meets: finite and within Int32.
        let truncated = value.isFinite ? Int32(max(min(value, Double(Int32.max)), Double(Int32.min))) : 0
        if abs(value - Double(truncated)) > 0.0001 {
            return format(value)
        }
        return String(truncated)
    }

    // TextStream << FloatPoint.
    static func formatPoint(x: Float, y: Float) -> String {
        "(" + formatRespectingIntegers(Double(x)) + "," + formatRespectingIntegers(Double(y)) + ")"
    }

    // TextStream << FloatSize.
    static func formatSize(width: Float, height: Float) -> String {
        "width=" + formatRespectingIntegers(Double(width)) + " height=" + formatRespectingIntegers(Double(height))
    }

    // TextStream << ProcessQualified<T>, given the object's and the process's TextStream forms.
    static func formatProcessQualified(_ object: UInt64, process: UInt64) -> String {
        "ProcessQualified(" + String(object) + ", " + String(process) + ")"
    }

    // TextStream << ViewportFitEdge.
    static func format(_ edge: WebCore.ViewportFitEdge) -> String {
        switch edge {
        case .Contain: "contain"
        case .ImplicitCover: "implicit cover"
        case .ExplicitCover: "explicit cover"
        @unknown default: ""
        }
    }

    // TextStream << ViewportFitEdges.
    static func format(_ edges: WebCore.ViewportFitEdges) -> String {
        "top " + format(edges.top) + ", left " + format(edges.left) + ", bottom " + format(edges.bottom) + ", right " + format(edges.right)
    }
}
