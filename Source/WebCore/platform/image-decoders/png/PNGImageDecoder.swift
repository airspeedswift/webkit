// @cxx-header Source/WebCore/platform/image-decoders/png/PNGImageDecoder.cpp

// PNGImageDecoder, over PNGImageReader (PNGImageReader.swift), which does what
// libpng's progressive reader did for the C++, with zlib under it.
//
// FIXME: APNG (acTL, fcTL, fdAT). Until it is here, ImageDecoderCore does not
// decode PNG: the reader ignores those chunks as libpng ignores unknown ones.

internal import WebCoreImageCodecLibraries
internal import WebCore_Private.ImageDecoderSwiftTypes

// MARK: - The decoder's state

/// PNGImageDecoder's members other than the frame cache.
///
/// Reached only from ImageDecoderCore (or ICOImageDecoderState, for an ICO's
/// PNG entries), with its lock held.
final class PNGImageDecoderState {
    // @cxx-comment Source/WebCore/platform/image-decoders/png/PNGImageDecoder.cpp:56-56
    private static let maxGamma = 21474.83
    private static let defaultGamma = 2.2
    private static let inverseGamma = 0.45455

    // @cxx-comment Source/WebCore/platform/image-decoders/png/PNGImageDecoder.cpp:61-66
    private static let maxPNGSize = 1_000_000
    private static let maxDecodedPixels = maxPNGSize * maxPNGSize

    // libpng's gamma limits (PNG_LIB_GAMMA_MIN, PNG_LIB_GAMMA_MAX): png_set_gamma
    // stores nothing for a value outside them.
    private static let libraryGammaMinimum = 1000
    private static let libraryGammaMaximum = 10_000_000

    /// decodeIfNeededAndGetFrameCount.
    let frameCount = 1

    private let ignoreGammaAndColorProfile: Bool
    private var reader: PNGImageReader?
    private var decodingSizeOnly = false
    private var hasAlpha = false
    private var interlaceBuffer: [UInt8] = []
    private var decodedPixelCount = 0
    #if USE_LCMS
    private var iccTransform: ColorTransform?
    #endif

    init(ignoreGammaAndColorProfile: Bool) {
        self.ignoreGammaAndColorProfile = ignoreGammaAndColorProfile
    }

    private func clear() {
        reader = nil
        interlaceBuffer = []
        #if USE_LCMS
        iccTransform = nil
        #endif
    }

    @discardableResult
    private func setFailed(_ frames: inout ImageDecoderFrameCache) -> Bool {
        clear()
        return frames.setFailed()
    }

    private func isComplete(_ frames: borrowing ImageDecoderFrameCache) -> Bool {
        if frames.frameCount() == 0 {
            return false
        }
        for index in 0..<frames.frameCount() where !frames.isFrameComplete(index) {
            return false
        }
        return true
    }

    private func isCompleteAtIndex(_ frames: borrowing ImageDecoderFrameCache, _ index: Int) -> Bool {
        index < frames.frameCount() && frames.isFrameComplete(index)
    }

    /// Decodes the image. If `onlySize` is true, stops decoding after
    /// calculating the image size. If decoding fails but there is no more
    /// data coming, sets the "decode failure" flag.
    func decode(
        _ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>, onlySize: Bool, haltAtFrame: Int,
        allDataReceived: Bool
    ) {
        if frames.failed() {
            return
        }

        if reader == nil {
            clear()
            reader = PNGImageReader()
        }

        // @cxx-comment Source/WebCore/platform/image-decoders/png/PNGImageDecoder.cpp:606-607
        if !readerDecode(&frames, data, onlySize: onlySize, haltAtFrame: haltAtFrame) && allDataReceived {
            setFailed(&frames)
        }
        // @cxx-comment Source/WebCore/platform/image-decoders/png/PNGImageDecoder.cpp:610-611
        else if isComplete(frames) {
            clear()
        }
    }

    /// PNGImageReader::decode.
    private func readerDecode(
        _ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>, onlySize: Bool, haltAtFrame: Int
    ) -> Bool {
        guard let reader else {
            return false
        }
        decodingSizeOnly = onlySize
        let result = reader.process(data) { event in
            switch event {
            case .header:
                return headerAvailable(&frames, reader)
            case .row(let index):
                return rowAvailable(&frames, reader, index)
            }
        }
        switch result {
        case .failed:
            return setFailed(&frames)
        case .complete:
            pngComplete(&frames)
        case .needMoreData, .paused:
            break
        }

        if onlySize {
            return frames.isSizeAvailable()
        }
        return isCompleteAtIndex(frames, haltAtFrame)
    }

    /// convert_gamma_value: a gamma under 128 is a factor, scaled to libpng's
    /// fixed point; png_set_gamma's arguments are below 21474.84, so the result
    /// is in range.
    private static func fixedGamma(_ gamma: Double) -> Int {
        var value = gamma
        if value > 0 && value < 128 {
            value *= 100_000
        }
        return Int((value + 0.5).rounded(.down))
    }

    private func headerAvailable(_ frames: inout ImageDecoderFrameCache, _ reader: PNGImageReader) -> PNGImageReaderReply {
        guard let header = reader.header else {
            return .fail
        }

        // @cxx-comment Source/WebCore/platform/image-decoders/png/PNGImageDecoder.cpp:305-305
        let pixelCount = header.width.multipliedReportingOverflow(by: header.height)
        guard !pixelCount.overflow, pixelCount.partialValue <= Self.maxDecodedPixels - decodedPixelCount else {
            return .fail
        }
        decodedPixelCount += pixelCount.partialValue

        let size = WebCore.ImageDecoderSize(width: Int32(header.width), height: Int32(header.height))
        if !frames.setSize(size) {
            return .fail
        }

        // @cxx-comment Source/WebCore/platform/image-decoders/png/PNGImageDecoder.cpp:392-392
        var fileGamma = Self.inverseGamma
        if !ignoreGammaAndColorProfile, let storedGamma = reader.fileGamma {
            fileGamma = Double(storedGamma) * 0.00001
            if fileGamma <= 0 || fileGamma > Self.maxGamma {
                fileGamma = Self.inverseGamma
            }
        }
        // png_set_gamma(png, cDefaultGamma, fileGamma).
        let screen = Self.fixedGamma(Self.defaultGamma)
        let file = Self.fixedGamma(fileGamma)
        let supported = { (gamma: Int) in gamma >= Self.libraryGammaMinimum && gamma <= Self.libraryGammaMaximum }
        reader.startRows(gamma: supported(file) && supported(screen) ? (screen: screen, file: file) : nil)

        #if USE_LCMS
        if !ignoreGammaAndColorProfile, let iccProfile = reader.iccProfile {
            if let profile = ColorProfile(iccData: iccProfile.span), profile.isRGB, let srgbProfile = ColorProfile.sRGB() {
                iccTransform = ColorTransform(from: profile, to: srgbProfile)
            }
        }
        #endif

        hasAlpha = reader.outputChannels == 4

        if decodingSizeOnly {
            // @cxx-comment Source/WebCore/platform/image-decoders/png/PNGImageDecoder.cpp:432-432
            return .pause
        }
        return .proceed
    }

    /// currentFrameBuffer: whether frame 0 has a buffer to paint into, or nil
    /// when the buffer cannot be made, which fails the image.
    private func prepareFrameBuffer(_ frames: inout ImageDecoderFrameCache) -> Bool? {
        if frames.frameCount() == 0 {
            return false
        }
        if frames.frameStatus(0) == .invalid {
            if !frames.initialize(0, frames.size) {
                return nil
            }
            frames.setDecodingStatus(0, .partial)
            frames.setHasAlpha(0, false)
        }
        return true
    }

    private func rowAvailable(
        _ frames: inout ImageDecoderFrameCache, _ reader: PNGImageReader, _ rowIndex: Int
    ) -> PNGImageReaderReply {
        guard let hasBuffer = prepareFrameBuffer(&frames) else {
            return .fail
        }
        guard hasBuffer, let header = reader.header else {
            return .proceed
        }

        let width = header.width
        let channels = hasAlpha ? 4 : 3
        if header.interlaced && interlaceBuffer.isEmpty {
            interlaceBuffer = [UInt8](repeating: 0, count: channels * width * header.height)
        }

        // @cxx-comment Source/WebCore/platform/image-decoders/png/PNGImageDecoder.cpp:496-498
        if rowIndex >= header.height {
            return .proceed
        }

        let row = reader.transformedRow
        var rowStart = 0
        if header.interlaced {
            // png_progressive_combine_row in its blocky display mode: a pass's
            // pixels are written over their pass's block of the row.
            rowStart = rowIndex * channels * width
            let pass = reader.transformedRowPass
            let increment = pass < 6 ? PNGAdam7.increment[pass] : 1
            let start = pass < 6 ? PNGAdam7.start[pass] : 0
            for x in 0..<width where x % increment >= start {
                for channel in 0..<channels {
                    interlaceBuffer[rowStart + x * channels + channel] = row[x * channels + channel]
                }
            }
        }

        // @cxx-comment Source/WebCore/platform/image-decoders/png/PNGImageDecoder.cpp:534-534
        let premultiplyAlpha = frames.premultiplyAlpha
        let interlaced = header.interlaced
        let hasAlpha = hasAlpha
        let nonTrivialAlphaMask: UInt8 = frames.withPixels(0) { pixels in
            let destinationStart = rowIndex * width
            var nonTrivialAlphaMask: UInt8 = 0
            for x in 0..<width {
                let offset = x * channels
                let red = interlaced ? interlaceBuffer[rowStart + offset] : row[offset]
                let green = interlaced ? interlaceBuffer[rowStart + offset + 1] : row[offset + 1]
                let blue = interlaced ? interlaceBuffer[rowStart + offset + 2] : row[offset + 2]
                if hasAlpha {
                    let alpha = interlaced ? interlaceBuffer[rowStart + offset + 3] : row[offset + 3]
                    pixels[destinationStart + x] = ImageBackingStorePixels.pixelValue(
                        premultiplyAlpha: premultiplyAlpha, r: red, g: green, b: blue, a: alpha)
                    nonTrivialAlphaMask |= 255 - alpha
                } else {
                    pixels[destinationStart + x] =
                        0xFF00_0000 | UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue)
                }
            }

            #if USE_LCMS
            var destinationRow = pixels._mutatingExtracting(destinationStart..<(destinationStart + width))
            iccTransform?.transform(&destinationRow)
            #endif
            return nonTrivialAlphaMask
        }

        if nonTrivialAlphaMask != 0 && !frames.frameHasAlpha(0) {
            frames.setHasAlpha(0, true)
        }
        return .proceed
    }

    private func pngComplete(_ frames: inout ImageDecoderFrameCache) {
        if frames.frameCount() > 0 {
            frames.setDecodingStatus(0, .complete)
        }
    }
}

// MARK: - ImageDecoderCore's calls

extension PNGImageDecoderState {
    /// tryDecodeSize.
    func decodeSize(_ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>, allDataReceived: Bool) {
        decode(&frames, data, onlySize: true, haltAtFrame: 0, allDataReceived: allDataReceived)
    }

    /// frameBufferAtIndex: the index of the frame it decoded, or nil when the
    /// size is not known yet.
    @discardableResult
    func decodeFrame(_ frames: inout ImageDecoderFrameCache, _ data: Span<UInt8>, _ index: Int) -> Int? {
        if frames.encodedDataStatus < DecoderStatus.sizeAvailable {
            return nil
        }

        if frames.frameCount() == 0 {
            frames.setFrameCount(1)
        }

        // @cxx-comment Source/WebCore/platform/image-decoders/png/PNGImageDecoder.cpp:267-267
        let index = min(index, frames.frameCount() - 1)
        if !frames.isFrameComplete(index) {
            decode(&frames, data, onlySize: false, haltAtFrame: index, allDataReceived: frames.isAllDataReceived())
        }
        return index
    }

    /// The backing store of frame `index` (createFrameImageAtIndex).
    func frameBackingStore(_ frames: inout ImageDecoderFrameCache, _ data: [UInt8], _ index: Int) -> WebCore.ImageBackingStore? {
        guard let index = decodeFrame(&frames, data.span, index), index < frames.frameCount(),
            frames.frameStatus(index) != .invalid
        else {
            return nil
        }
        return frames.frameBackingStore(index)
    }
}
