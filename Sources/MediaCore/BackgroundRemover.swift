import CoreGraphics
import CoreImage
import Foundation
import Vision

public struct BackgroundRemovalSettings: Equatable, Hashable, Sendable {
    /// Crop the result to the subject's bounding box.
    public var trimToSubject = false
    /// Colour to put behind the subject, or nil to leave it transparent.
    public var fill: RGBAColor?

    public init() {}
}

/// Removes the background using Apple's on-device subject detection
/// (the same technology as "Copy Subject" in Photos and Preview). Works offline.
public enum BackgroundRemover {
    private static let context = CIContext()

    /// The subject(s) of the picture on a transparent background.
    public static func cutout(_ image: CGImage, trimToSubject: Bool = false) throws -> CGImage {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
            throw MediaError.failed("No clear subject found")
        }
        let buffer = try observation.generateMaskedImage(ofInstances: observation.allInstances, from: handler,
                                                         croppedToInstancesExtent: trimToSubject)
        let masked = CIImage(cvPixelBuffer: buffer)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let result = context.createCGImage(masked, from: masked.extent, format: .RGBA8, colorSpace: space)
        else { throw MediaError.failed("Could not build the cut-out") }
        return result
    }

    /// Puts a solid colour behind a cut-out.
    public static func filled(_ cutout: CGImage, with color: RGBAColor) -> CGImage {
        guard let ctx = ImageEngine.makeContext(width: cutout.width, height: cutout.height, opaque: color.a >= 1) else { return cutout }
        let rect = CGRect(x: 0, y: 0, width: cutout.width, height: cutout.height)
        ctx.setFillColor(color.cgColor)
        ctx.fill(rect)
        ctx.draw(cutout, in: rect)
        return ctx.makeImage() ?? cutout
    }

    public static func apply(to image: CGImage, settings: BackgroundRemovalSettings) throws -> CGImage {
        let result = try cutout(image, trimToSubject: settings.trimToSubject)
        return settings.fill.map { filled(result, with: $0) } ?? result
    }
}
