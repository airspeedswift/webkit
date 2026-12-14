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

internal import WebCore_Private.CurlSwiftBoundary
internal import wtf.Core.FileSystem

// A request's body as curl reads it: element by element, each piece as large as curl's buffer allows. Made on the main
// thread, read on the scheduler's.
struct CurlFormDataStream: ~Copyable {
    private let formData: WebCore.FormData?
    private var isContentLengthUpdated = false
    private var cachedTotalSize: UInt64 = 0
    private(set) var totalReadSize: UInt64 = 0
    private var elementPosition = 0
    private var fileHandle: WTF.FileSystemImpl.FileHandle?
    private var dataOffset = 0

    init(_ formData: WebCore.FormData?) {
        // CurlRequestTransfer resolved it on the main thread (curlResolvedFormData).
        self.formData = formData
    }

    mutating func clean() {
        closeFile()
    }

    private mutating func closeFile() {
        fileHandle = nil
    }

    mutating func totalSize() -> UInt64 {
        guard let formData else {
            return 0
        }
        if isContentLengthUpdated {
            return cachedTotalSize
        }
        isContentLengthUpdated = true
        for index in 0..<WebCore.curlFormDataElementCount(formData) {
            // An element's length is the file's or the bytes' count; their sum is what curl is told, and it wraps as the
            // C++'s unsigned long long did.
            cachedTotalSize &+= WebCore.curlFormDataElementLength(formData, index)
        }
        return cachedTotalSize
    }

    // The count written at the start of the buffer, 0 at the end of the body, nil on a failure.
    mutating func read(_ buffer: inout MutableSpan<UInt8>) -> Int? {
        guard let formData else {
            return nil
        }
        let totalElementSize = WebCore.curlFormDataElementCount(formData)
        if elementPosition >= totalElementSize {
            return 0
        }

        let size = buffer.count
        var totalReadBytes = 0
        while elementPosition < totalElementSize && totalReadBytes < size {
            var output = buffer._mutatingExtracting(totalReadBytes..<size)
            let readBytes: Int?
            switch WebCore.curlFormDataElementKind(formData, elementPosition) {
            case .Data:
                readBytes = readFromData(formData, &output)
            case .File:
                readBytes = readFromFile(WebCore.curlFormDataElementFileName(formData, elementPosition), &output)
            default:
                assertionFailure()
                readBytes = nil
            }
            guard let readBytes else {
                return nil
            }
            totalReadBytes += readBytes
        }

        totalReadSize &+= UInt64(totalReadBytes)
        return totalReadBytes
    }

    // The whole file, from its start: the element's range is not used (the C++ read it the same way).
    private mutating func readFromFile(_ fileName: WTF.String, _ buffer: inout MutableSpan<UInt8>) -> Int? {
        if fileHandle == nil {
            fileHandle = WTF.FileSystemImpl.openFile(fileName, .Read)
        }
        guard fileHandle?.isValid() ?? false, var handle = fileHandle.take() else {
            closeFile()
            return nil
        }

        var bytesRead: UInt64 = 0
        guard WebCore.curlReadFile(&handle, &buffer, &bytesRead) else {
            closeFile()
            return nil
        }
        let readBytes = Int(truncatingIfNeeded: bytesRead)
        if readBytes == 0 {
            elementPosition += 1
        } else {
            fileHandle = consume handle
        }
        return readBytes
    }

    private mutating func readFromData(_ formData: WebCore.FormData, _ buffer: inout MutableSpan<UInt8>) -> Int {
        // The element's bytes from the offset, as many as the buffer holds.
        let elementSize = Int(truncatingIfNeeded: WebCore.curlFormDataElementLength(formData, elementPosition)) - dataOffset
        let readBytes = WebCore.curlFormDataElementCopyBytes(formData, elementPosition, dataOffset, &buffer)
        if elementSize > readBytes {
            dataOffset += readBytes
        } else {
            dataOffset = 0
            elementPosition += 1
        }
        return readBytes
    }
}
