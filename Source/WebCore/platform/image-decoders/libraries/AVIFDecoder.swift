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

import CAVIF

/// An AV1 image file being decoded (`avifDecoder`).
///
/// The handle reads the bytes given to `parse` in place until it is destroyed, so the decoder holds them, and giving
/// it other bytes destroys the handle first, except that the handle `init` made, which has seen no bytes, takes the
/// first (CLAIMS.md, A1 and V1).
@safe
public struct AVIFDecoder: ~Copyable {
    private var decoder: UnsafeMutablePointer<avifDecoder>
    private var data: [UInt8] = []
    private var hasImage = false
    /// True until the first `parse`: the handle `init` made has been given no bytes yet, so that parse uses it.
    private var isFresh = true

    /// Makes a decoder that allows a missing pixi property, or nil when libavif cannot.
    public init?() {
        guard let decoder = unsafe Self.makeDecoder() else {
            return nil
        }
        unsafe self.decoder = decoder
    }

    deinit {
        unsafe avifDecoderDestroy(decoder)
    }

    private static func makeDecoder() -> UnsafeMutablePointer<avifDecoder>? {
        guard let decoder = unsafe avifDecoderCreate() else {
            return nil
        }
        // Allow the PixelInformationProperty ('pixi') to be missing in AV1 image
        // items. libheif v1.11.0 or older does not add the 'pixi' item property to
        // AV1 image items. (This issue has been corrected in libheif v1.12.0.).
        // See the definition of AVIF_STRICT_PIXI_REQUIRED in avif.h.
        unsafe decoder.pointee.strictFlags &= ~AVIF_STRICT_PIXI_REQUIRED.rawValue
        return unsafe decoder
    }

    /// Parses data, the file's bytes received so far, with a handle that has been given no other bytes.
    ///
    /// `avifDecoderSetIOMemory` and `avifDecoderParse`. False when the handle cannot be made, the bytes cannot be set,
    /// or they do not parse.
    public mutating func parse(_ data: [UInt8]) -> Bool {
        if !isFresh {
            guard let fresh = unsafe Self.makeDecoder() else {
                return false
            }
            unsafe avifDecoderDestroy(decoder)
            unsafe decoder = fresh
        }
        isFresh = false
        self.data = data
        hasImage = false
        let decoder = unsafe self.decoder
        let result = self.data.withUnsafeBufferPointer { bytes in
            unsafe avifDecoderSetIOMemory(decoder, bytes.baseAddress, bytes.count)
        }
        guard result == .AVIF_RESULT_OK else {
            return false
        }
        return unsafe avifDecoderParse(decoder) == .AVIF_RESULT_OK
    }

    /// Decodes the next image (`avifDecoderNextImage`).
    public mutating func nextImage() -> Bool {
        hasImage = unsafe avifDecoderNextImage(decoder) == .AVIF_RESULT_OK
        return hasImage
    }

    /// Decodes the image at `index` (`avifDecoderNthImage`).
    public mutating func nthImage(_ index: Int) -> Bool {
        guard let index = UInt32(exactly: index) else {
            hasImage = false
            return false
        }
        hasImage = unsafe avifDecoderNthImage(decoder, index) == .AVIF_RESULT_OK
        return hasImage
    }

    /// The number of images in the parsed file.
    public var imageCount: Int {
        Int(unsafe decoder.pointee.imageCount)
    }

    /// The size of the image the last successful `nextImage` or `nthImage` decoded.
    public var imageSize: (width: Int, height: Int)? {
        guard hasImage, let image = unsafe decoder.pointee.image else {
            return nil
        }
        return unsafe (Int(image.pointee.width), Int(image.pointee.height))
    }

    /// The duration in seconds of the image the last successful `nextImage` or `nthImage` decoded.
    public var imageDuration: Double {
        unsafe decoder.pointee.imageTiming.duration
    }

    /// Converts the decoded image to 8-bit BGRA rows of `width * 4` bytes, premultiplied if asked.
    ///
    /// `avifImageYUVToRGB`. Traps unless `pixels` holds at least `width * 4 * height` bytes; false when there is no
    /// image or the conversion fails. Only byte and 32-bit pixel spans are accepted: every bit pattern is a valid
    /// value of them, which the library's writes rely on (CLAIMS.md, V2).
    public func convertToBGRA8(premultiplyingAlpha: Bool, into pixels: inout MutableSpan<UInt8>) -> Bool {
        convert(premultiplyingAlpha: premultiplyingAlpha, into: &pixels)
    }

    /// Converts into pixels of 32 bits (an image backing store's), as the byte overload does.
    public func convertToBGRA8(premultiplyingAlpha: Bool, into pixels: inout MutableSpan<UInt32>) -> Bool {
        convert(premultiplyingAlpha: premultiplyingAlpha, into: &pixels)
    }

    // Private, and constrained to the integers the two overloads name: no client can reach it with another element type.
    private func convert<Pixel: FixedWidthInteger & UnsignedInteger & BitwiseCopyable>(
        premultiplyingAlpha: Bool,
        into pixels: inout MutableSpan<Pixel>
    ) -> Bool {
        guard hasImage, let image = unsafe decoder.pointee.image else {
            return false
        }
        let width = unsafe Int(image.pointee.width)
        let height = unsafe Int(image.pointee.height)
        let rowBytes = width * 4
        let byteCount = pixels.count * MemoryLayout<Pixel>.stride
        precondition(rowBytes * height <= byteCount, "AVIF pixels need width * 4 * height bytes")
        let result = pixels.withUnsafeMutableBytes { bytes in
            var rgb = unsafe avifRGBImage()
            unsafe avifRGBImageSetDefaults(&rgb, image)
            unsafe rgb.depth = 8
            unsafe rgb.alphaPremultiplied = premultiplyingAlpha ? AVIF_TRUE : AVIF_FALSE
            unsafe rgb.format = AVIF_RGB_FORMAT_BGRA
            unsafe rgb.rowBytes = UInt32(rowBytes)
            unsafe rgb.pixels = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return unsafe avifImageYUVToRGB(image, &rgb)
        }
        return result == .AVIF_RESULT_OK
    }
}
