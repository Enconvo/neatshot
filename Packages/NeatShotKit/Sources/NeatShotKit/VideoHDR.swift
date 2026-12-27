import AVFoundation
import CoreImage.CIFilterBuiltins

/// How a frame's colors go out of the renderer: a standard recording as it is; an HDR one (PQ or HLG, as recorded with
/// Record in HDR) brought into standard range for H.264, GIFs and the preview; or kept HDR for an HEVC export.
enum VideoColorRange: Equatable {
    case standard, toneMapped, hdr

    /// For a recording that is HDR or not, exported keeping HDR or not.
    init(source hdr: Bool, keepsHDR: Bool = false) { self = !hdr ? .standard : keepsHDR ? .hdr : .toneMapped }
}

/// HDR recordings brought into standard range. Core Image reads a PQ or HLG frame into linear light with the
/// reference white (203 nits) at 1 and highlights above; a screen's white text and backgrounds sit at that white.
/// Apple's own conversion puts that white at about 0.78, so a recording's UI turns gray; here the colors up to `knee`
/// stay as they are, the white stays white (254 of 255), and only what's brighter is eased into what's left, short of
/// clipping.
enum VideoHDR {
    /// Where the curve would reach 1, over the reference white: PQ's brightest, 10,000 nits.
    static let headroom: CGFloat = 10_000.0 / 203
    /// Linear values up to here (reference white 1) are left as they are.
    static let knee: CGFloat = 0.99
    /// The color table covers 0…`tableTop`; anything brighter (over 1,600 nits) takes its last value.
    private static let tableTop: CGFloat = 8
    private static let samples = 4096

    /// Whether a video track's frames are HDR (PQ or HLG).
    static func isHDR(_ format: CMFormatDescription?) -> Bool {
        guard let format, let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String else {
            return false
        }
        return isHDR(transfer: transfer)
    }

    static func isHDR(transfer: String) -> Bool {
        transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) || transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
    }

    /// The standard-range value for a linear `value`: itself up to `knee`, then eased toward 1, which it reaches at
    /// `headroom`; the curve's slope stays 1 where the two parts meet.
    static func toneMapped(_ value: CGFloat) -> CGFloat {
        guard value > knee else { return max(0, value) }
        let bend = (headroom - knee) / (1 - knee) - 1, part = min(1, (value - knee) / (headroom - knee))
        return knee + (1 - knee) * (1 + bend) * part / (1 + bend * part)
    }

    /// The curve as Core Image's color table over 0…`tableTop` in linear light.
    private static let curve: Data = {
        var table: [Float] = []
        table.reserveCapacity(samples * 3)
        for index in 0..<samples {
            let value = Float(toneMapped(CGFloat(index) / CGFloat(samples - 1) * tableTop))
            table += [value, value, value]
        }
        return table.withUnsafeBufferPointer { Data(buffer: $0) }
    }()

    /// `image`, an HDR frame read by Core Image, in standard range.
    static func toneMapped(_ image: CIImage) -> CIImage {
        let filter = CIFilter.colorCurves()
        filter.inputImage = image
        filter.curvesData = curve
        filter.curvesDomain = CIVector(x: 0, y: tableTop)
        filter.colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        return filter.outputImage?.cropped(to: image.extent) ?? image
    }

    /// A frame of the recording from an image generator as it is (PQ for an HDR recording), so the renderer brings it
    /// into range the way the video is; before macOS 15, the generator's own standard-range frame.
    static func keepsRange(_ generator: AVAssetImageGenerator) {
        if #available(macOS 15.0, *) { generator.dynamicRangePolicy = .matchSource }
    }

    /// `image` from a generator that keeps the range, as a standard-range picture (the filmstrip's frames).
    static func standard(_ image: CGImage) -> CGImage {
        guard let space = image.colorSpace, CGColorSpaceUsesITUR_2100TF(space) else { return image }
        let extent = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return VideoSceneCompositor.context.createCGImage(toneMapped(CIImage(cgImage: image)), from: extent, format: .RGBA8,
                                                         colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) ?? image
    }

    /// What a standard-range video from an HDR recording is tagged: Rec. 709.
    static let standardColorProperties: [String: String] = [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
    ]

    /// Tags a frame the compositor drew in `range` (a standard one keeps the recording's own tags).
    static func tag(_ buffer: CVPixelBuffer, _ range: VideoColorRange) {
        let tags: [(CFString, CFString)]
        switch range {
        case .standard: return
        case .toneMapped:
            tags = [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2), (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
                    (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)]
        case .hdr:
            tags = [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020), (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ),
                    (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020)]
        }
        CVBufferRemoveAttachment(buffer, kCVImageBufferCGColorSpaceKey)
        // The recording's HDR display details don't belong on a standard-range frame.
        if range == .toneMapped {
            for key in [kCVImageBufferMasteringDisplayColorVolumeKey, kCVImageBufferContentLightLevelInfoKey, kCVImageBufferAmbientViewingEnvironmentKey] {
                CVBufferRemoveAttachment(buffer, key)
            }
        }
        for (key, value) in tags { CVBufferSetAttachment(buffer, key, value, .shouldPropagate) }
    }

    /// The space AVFoundation shows a frame tagged Rec. 709 in, so what's drawn shows as drawn. (Core Image's Rec. 709
    /// encodes for a display at gamma 2.4, and its darks then show lighter.)
    private static let standardSpace: CGColorSpace = {
        let tags = [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
                    kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2] as CFDictionary
        return CVImageBufferCreateColorSpaceFromAttachments(tags)?.takeRetainedValue() ?? CGColorSpace(name: CGColorSpace.itur_709)!
    }()

    /// The color space the compositor draws a frame of `range` in; nil keeps the recording's.
    static func space(_ range: VideoColorRange) -> CGColorSpace? {
        switch range {
        case .standard: nil
        case .toneMapped: standardSpace
        case .hdr: CGColorSpace(name: CGColorSpace.itur_2100_PQ)
        }
    }
}
