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

import CLCMS2

/// An lcms2 colour profile (`cmsHPROFILE`).
@safe
public struct ColorProfile: ~Copyable {
    fileprivate let profile: UnsafeMutableRawPointer

    /// The profile an ICC profile's bytes describe (`cmsOpenProfileFromMem`), which lcms2 copies.
    public init?(iccData: Span<UInt8>) {
        guard let profile = unsafe cmsOpenProfileFromMem(iccData.bytes) else {
            return nil
        }
        unsafe self.init(adopting: profile)
    }

    /// lcms2's built-in sRGB profile (`cmsCreate_sRGBProfile`).
    public static func sRGB() -> ColorProfile? {
        guard let profile = unsafe cmsCreate_sRGBProfile() else {
            return nil
        }
        return unsafe ColorProfile(adopting: profile)
    }

    @unsafe
    private init(adopting profile: UnsafeMutableRawPointer) {
        unsafe self.profile = profile
    }

    deinit {
        _ = unsafe cmsCloseProfile(profile)
    }

    /// Whether the profile describes RGB data.
    public var isRGB: Bool {
        unsafe cmsGetColorSpace(profile) == cmsSigRgbData
    }
}

/// An lcms2 transform between two profiles of 4-byte pixels, relative colorimetric (`cmsHTRANSFORM`).
///
/// It keeps no reference to the profiles (CLAIMS.md, L1).
@safe
public struct ColorTransform: ~Copyable {
    /// The layout of a 4-byte pixel.
    public enum PixelFormat {
        case bgra8
        case rgba8
    }

    private let transform: UnsafeMutableRawPointer

    /// A transform from `source` to `destination` for pixels of `format`, or nil when lcms2 cannot make one.
    public init?(from source: borrowing ColorProfile, to destination: borrowing ColorProfile, format: PixelFormat = .bgra8) {
        let format = format.lcmsValue
        guard
            let transform = unsafe cmsCreateTransform(
                source.profile,
                format,
                destination.profile,
                format,
                cmsUInt32Number(INTENT_RELATIVE_COLORIMETRIC),
                0
            )
        else {
            return nil
        }
        unsafe self.transform = transform
    }

    deinit {
        unsafe cmsDeleteTransform(transform)
    }

    /// Transforms `pixels` in place (`cmsDoTransform`).
    ///
    /// Traps unless their size in bytes is a multiple of 4, and unless there are fewer than 2^32 pixels (a span of 16 GiB
    /// or more). Only byte and 32-bit pixel spans are accepted: every bit pattern is a valid value of them, which
    /// lcms2's writes rely on (CLAIMS.md, L2).
    public func transform(_ pixels: inout MutableSpan<UInt8>) {
        transformPixels(&pixels)
    }

    /// Transforms pixels of 32 bits (an image backing store's), as the byte overload does.
    public func transform(_ pixels: inout MutableSpan<UInt32>) {
        transformPixels(&pixels)
    }

    // Private, and constrained to the integers the two overloads name: no client can reach it with another element type.
    private func transformPixels<Pixel: FixedWidthInteger & UnsignedInteger & BitwiseCopyable>(_ pixels: inout MutableSpan<Pixel>) {
        let byteCount = pixels.count * MemoryLayout<Pixel>.stride
        precondition(byteCount.isMultiple(of: 4), "a colour transform takes whole 4-byte pixels")
        precondition(byteCount / 4 <= Int(cmsUInt32Number.max), "a colour transform takes fewer than 2^32 pixels")
        let pixelCount = cmsUInt32Number(byteCount / 4)
        guard pixelCount > 0 else {
            return
        }
        let transform = unsafe self.transform
        pixels.withUnsafeMutableBytes { bytes in
            unsafe cmsDoTransform(transform, bytes.baseAddress, bytes.baseAddress, pixelCount)
        }
    }
}

extension ColorTransform.PixelFormat {
    // lcms2.h: TYPE_BGRA_8 is COLORSPACE_SH(PT_RGB) | EXTRA_SH(1) | CHANNELS_SH(3) | BYTES_SH(1) | DOSWAP_SH(1) |
    // SWAPFIRST_SH(1), and TYPE_RGBA_8 the same without the swaps; Swift does not import the function-like macros.
    fileprivate var lcmsValue: cmsUInt32Number {
        let rgba: cmsUInt32Number = (4 << 16) | (1 << 7) | (3 << 3) | 1
        switch self {
        case .rgba8: return rgba
        case .bgra8: return rgba | (1 << 10) | (1 << 14)
        }
    }
}
