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

import CZlib

/// A zlib stream being inflated (RFC 1950, a 32 KB window), as PNG's IDAT and fdAT data are.
///
/// The `z_stream` is a heap allocation the inflater owns, so it never moves (zlib's state points back at it). Its
/// buffer pointers are set for one `inflate` call and cleared before it returns (CLAIMS.md, Z1 and Z2).
@safe
public struct Inflater: ~Copyable {
    /// How far `inflate` flushes (zlib's `Z_NO_FLUSH`, `Z_SYNC_FLUSH` and `Z_FINISH`).
    public enum Flush {
        case none
        case sync
        case finish
    }

    /// zlib's result codes.
    public enum Status: Equatable {
        case ok
        case streamEnd
        case needDictionary
        case bufferError
        case dataError
        case memoryError
        case streamError
    }

    /// What one `inflate` call did.
    public struct Result {
        /// zlib's result code.
        public let status: Status
        /// How many bytes of the input were consumed.
        public let bytesRead: Int
        /// How many bytes of the output were written.
        public let bytesWritten: Int
    }

    private static let windowBits: CInt = 15

    private let stream: UnsafeMutablePointer<z_stream>

    /// Makes an inflater, or nil when zlib cannot (`inflateInit2_`).
    public init?() {
        let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        unsafe stream.initialize(to: z_stream())
        let status = ZLIB_VERSION.withCString { version in
            unsafe inflateInit2_(stream, Self.windowBits, version, CInt(MemoryLayout<z_stream>.size))
        }
        guard status == Z_OK else {
            unsafe stream.deinitialize(count: 1)
            unsafe stream.deallocate()
            return nil
        }
        unsafe self.stream = stream
    }

    deinit {
        _ = unsafe inflateEnd(stream)
        unsafe stream.deinitialize(count: 1)
        unsafe stream.deallocate()
    }

    /// Inflates from `input` into `output`, at most `UInt32.max` bytes of each per call.
    public mutating func inflate(from input: Span<UInt8>, into output: inout MutableSpan<UInt8>, flush: Flush = .none) -> Result {
        guard !output.isEmpty else {
            return Result(status: .bufferError, bytesRead: 0, bytesWritten: 0)
        }
        let inputCount = min(input.count, Int(UInt32.max))
        let outputCount = min(output.count, Int(UInt32.max))
        let stream = unsafe self.stream
        var remainingInput = 0
        var remainingOutput = 0
        let code = input.withUnsafeBufferPointer { inputBuffer in
            output.withUnsafeMutableBufferPointer { outputBuffer in
                unsafe stream.pointee.next_in = UnsafeMutablePointer(mutating: inputBuffer.baseAddress)
                unsafe stream.pointee.avail_in = UInt32(inputCount)
                unsafe stream.pointee.next_out = outputBuffer.baseAddress
                unsafe stream.pointee.avail_out = UInt32(outputCount)
                let code = unsafe CZlib.inflate(stream, flush.zlibValue)
                remainingInput = unsafe Int(stream.pointee.avail_in)
                remainingOutput = unsafe Int(stream.pointee.avail_out)
                unsafe stream.pointee.next_in = nil
                unsafe stream.pointee.avail_in = 0
                unsafe stream.pointee.next_out = nil
                unsafe stream.pointee.avail_out = 0
                return code
            }
        }
        return Result(status: Status(zlibCode: code), bytesRead: inputCount - remainingInput, bytesWritten: outputCount - remainingOutput)
    }

    /// Starts a new stream with the same settings (`inflateReset`).
    public mutating func reset() -> Bool {
        unsafe inflateReset(stream) == Z_OK
    }
}

extension Inflater.Flush {
    fileprivate var zlibValue: CInt {
        switch self {
        case .none: Z_NO_FLUSH
        case .sync: Z_SYNC_FLUSH
        case .finish: Z_FINISH
        }
    }
}

extension Inflater.Status {
    fileprivate init(zlibCode: CInt) {
        switch zlibCode {
        case Z_OK: self = .ok
        case Z_STREAM_END: self = .streamEnd
        case Z_NEED_DICT: self = .needDictionary
        case Z_BUF_ERROR: self = .bufferError
        case Z_DATA_ERROR: self = .dataError
        case Z_MEM_ERROR: self = .memoryError
        default: self = .streamError
        }
    }
}

/// zlib's CRC-32, as PNG's chunk CRCs use it.
public enum CRC32 {
    /// Updates a running CRC-32 with `bytes` (`crc32`).
    public static func update(_ crc: UInt32, with bytes: Span<UInt8>) -> UInt32 {
        UInt32(truncatingIfNeeded: crc32(CUnsignedLong(crc), bytes))
    }
}
