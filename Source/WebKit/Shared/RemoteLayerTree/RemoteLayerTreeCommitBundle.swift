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

private typealias TextStream = RemoteLayerTreeTextStream

private func layerIDText(_ identifier: WebCore.PlatformLayerIdentifier) -> String {
    TextStream.formatProcessQualified(identifier.objectValue().toUInt64(), process: identifier.processIdentifier().toUInt64())
}

extension WebKit.PageData {
    @cxx
    @implementation
    static func describe(_ data: WebKit.PageData) -> WTF.String {
        var ts = TextStream()
        ts.group { ts in
            ts.append("PageData")
            ts.dumpProperty("renderTreeSize", String(data.renderTreeSize))
        }
        return ts.release
    }
}

extension WebKit.MainFrameData {
    @cxx
    @implementation
    static func describe(_ data: WebKit.MainFrameData) -> WTF.String {
        var ts = TextStream()
        ts.group { ts in
            ts.append("MainFrameData")

            ts.dumpProperty(
                "baseLayoutViewportSize",
                TextStream.formatSize(
                    width: data.baseLayoutViewportSize.width().toFloat(),
                    height: data.baseLayoutViewportSize.height().toFloat()
                )
            )

            let minOrigin = data.minStableLayoutViewportOrigin
            if minOrigin.x().rawValue() != 0 || minOrigin.y().rawValue() != 0 {
                ts.dumpProperty(
                    "minStableLayoutViewportOrigin",
                    TextStream.formatPoint(x: minOrigin.x().toFloat(), y: minOrigin.y().toFloat())
                )
            }
            let maxOrigin = data.maxStableLayoutViewportOrigin
            ts.dumpProperty("maxStableLayoutViewportOrigin", TextStream.formatPoint(x: maxOrigin.x().toFloat(), y: maxOrigin.y().toFloat()))

            if data.pageScaleFactor != 1 {
                ts.dumpProperty("pageScaleFactor", TextStream.format(data.pageScaleFactor))
            }

            #if WTF_PLATFORM_MAC
            ts.dumpProperty("pageScalingLayer", data.pageScalingLayerID.asOptional().value.map(layerIDText) ?? "unset")
            ts.dumpProperty("scrolledContentsLayerID", data.scrolledContentsLayerID.asOptional().value.map(layerIDText) ?? "unset")
            ts.dumpProperty("mainFrameClipLayerID", data.mainFrameClipLayerID.asOptional().value.map(layerIDText) ?? "unset")
            #endif

            ts.dumpProperty("minimumScaleFactor", TextStream.format(data.minimumScaleFactor))
            ts.dumpProperty("maximumScaleFactor", TextStream.format(data.maximumScaleFactor))
            ts.dumpProperty("initialScaleFactor", TextStream.format(data.initialScaleFactor))
            ts.dumpProperty("viewportMetaTagWidth", TextStream.format(data.viewportMetaTagWidth))
            ts.dumpProperty("viewportMetaTagWidthWasExplicit", TextStream.format(data.viewportMetaTagWidthWasExplicit))
            ts.dumpProperty("viewportMetaTagCameFromImageDocument", TextStream.format(data.viewportMetaTagCameFromImageDocument))
            ts.dumpProperty("allowsUserScaling", TextStream.format(data.allowsUserScaling))
            ts.dumpProperty("viewportFitEdges", TextStream.format(data.viewportFitEdges))
            ts.dumpProperty("isInStableState", TextStream.format(data.isInStableState))
        }
        return ts.release
    }
}

extension WebKit.RemoteLayerTreeCommitBundle {
    @cxx
    @implementation
    static func describe(
        _ transactionID: WebKit.TransactionID,
        _ startTime: WTF.MonotonicTime,
        _ fixedContainerEdgeCount: Int,
        _ editorState: WebKit.OptionalEditorState
    ) -> WTF.String {
        var ts = TextStream()
        ts.group { ts in
            ts.append("RemoteLayerTreeCommitBundle")

            ts.dumpProperty("transactionID", WebKit.textForSwift(transactionID, Int32(ts.indent + 1)).description)
            ts.dumpProperty("startTime", TextStream.format(startTime.secondsSinceEpoch().milliseconds()))

            if fixedContainerEdgeCount > 0 {
                ts.dumpProperty("fixedContainerEdges", String(fixedContainerEdgeCount))
            }

            if let editorState = editorState.value {
                ts.group { ts in
                    ts.append("EditorState")
                    ts.append(WebKit.textForSwift(editorState, Int32(ts.indent)).description)
                }
            }
        }
        return ts.release
    }
}
