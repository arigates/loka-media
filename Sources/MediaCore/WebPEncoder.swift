import CoreGraphics
import CWebP
import Foundation

/// WebP output. macOS can decode WebP but not encode it, so this uses libwebp.
enum WebPEncoder {
    /// WebP's hard limit on either dimension.
    static let maxDimension = 16383

    /// `quality` is 0...1. At 1 the image is stored lossless.
    static func encode(_ image: CGImage, quality: Double) -> Data? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, w <= maxDimension, h <= maxDimension,
              let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }

        // libwebp wants straight (non-premultiplied) RGBA.
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        if ImageEngine.hasAlpha(image) {
            px.withUnsafeMutableBufferPointer { p in
                var i = 0
                while i < p.count {
                    let a = Int(p[i + 3])
                    if a > 0, a < 255 {
                        p[i] = UInt8(min(255, (Int(p[i]) * 255 + a / 2) / a))
                        p[i + 1] = UInt8(min(255, (Int(p[i + 1]) * 255 + a / 2) / a))
                        p[i + 2] = UInt8(min(255, (Int(p[i + 2]) * 255 + a / 2) / a))
                    }
                    i += 4
                }
            }
        }

        var output: UnsafeMutablePointer<UInt8>?
        let size = quality >= 0.995
            ? WebPEncodeLosslessRGBA(px, Int32(w), Int32(h), Int32(w * 4), &output)
            : WebPEncodeRGBA(px, Int32(w), Int32(h), Int32(w * 4), Float(max(0, quality) * 100), &output)
        guard size > 0, let output else { return nil }
        defer { WebPFree(output) }
        return Data(bytes: output, count: size)
    }
}
