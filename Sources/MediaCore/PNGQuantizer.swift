import CoreGraphics
import Foundation
import zlib

/// Lossy PNG compression: reduces a 32-bit image to an optimised palette of up
/// to 256 colours (median cut + k-means refinement, optional Floyd–Steinberg
/// dithering) and writes an indexed PNG. This typically shrinks PNGs by 60–80%.
enum PNGQuantizer {
    private struct Entry {
        var r: Float, g: Float, b: Float, a: Float
        var w: Float
        var key: Int32
    }

    private struct Box {
        var lo: Int, hi: Int
        var score: Double
        var axis: Int
    }

    private static let bucketCount = 1 << 19

    @inline(__always)
    private static func key(_ r: Int, _ g: Int, _ b: Int, _ a: Int) -> Int {
        ((r >> 3) << 14) | ((g >> 3) << 9) | ((b >> 3) << 4) | (a >> 4)
    }

    @inline(__always)
    private static func channel(_ e: Entry, _ axis: Int) -> Float {
        switch axis {
        case 0: return e.r
        case 1: return e.g
        case 2: return e.b
        default: return e.a
        }
    }

    @inline(__always)
    private static func nearest(_ pal: UnsafePointer<Float>, _ n: Int, _ r: Float, _ g: Float, _ b: Float, _ a: Float) -> Int {
        var best = 0
        var bestDist = Float.greatestFiniteMagnitude
        for i in 0..<n {
            let p = pal + i * 4
            let dr = p[0] - r, dg = p[1] - g, db = p[2] - b, da = p[3] - a
            let d = dr * dr + dg * dg + db * db + da * da
            if d < bestDist {
                bestDist = d
                best = i
            }
        }
        return best
    }

    static func encode(_ image: CGImage, maxColors: Int, dither: Bool) -> Data? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let count = w * h
        let maxColors = min(256, max(2, maxColors))

        // 1. Decode to straight-alpha RGBA8 in sRGB.
        var px = [UInt8](repeating: 0, count: count * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        px.withUnsafeMutableBufferPointer { p in
            var i = 0
            while i < count * 4 {
                let a = Int(p[i + 3])
                if a == 0 {
                    p[i] = 0; p[i + 1] = 0; p[i + 2] = 0
                } else if a < 255 {
                    p[i] = UInt8(min(255, (Int(p[i]) * 255 + a / 2) / a))
                    p[i + 1] = UInt8(min(255, (Int(p[i + 1]) * 255 + a / 2) / a))
                    p[i + 2] = UInt8(min(255, (Int(p[i + 2]) * 255 + a / 2) / a))
                }
                i += 4
            }
        }

        // 2. Histogram into 5-5-5-4 bit buckets.
        var counts = [UInt32](repeating: 0, count: bucketCount)
        var sums = [UInt64](repeating: 0, count: bucketCount * 4)
        px.withUnsafeBufferPointer { p in
            counts.withUnsafeMutableBufferPointer { c in
                sums.withUnsafeMutableBufferPointer { s in
                    var i = 0
                    while i < count * 4 {
                        let r = Int(p[i]), g = Int(p[i + 1]), b = Int(p[i + 2]), a = Int(p[i + 3])
                        let k = key(r, g, b, a)
                        c[k] &+= 1
                        s[k * 4] &+= UInt64(r)
                        s[k * 4 + 1] &+= UInt64(g)
                        s[k * 4 + 2] &+= UInt64(b)
                        s[k * 4 + 3] &+= UInt64(a)
                        i += 4
                    }
                }
            }
        }

        var entries: [Entry] = []
        entries.reserveCapacity(1 << 16)
        for k in 0..<bucketCount where counts[k] > 0 {
            let n = Float(counts[k])
            entries.append(Entry(r: Float(sums[k * 4]) / n, g: Float(sums[k * 4 + 1]) / n,
                                 b: Float(sums[k * 4 + 2]) / n, a: Float(sums[k * 4 + 3]) / n,
                                 w: n, key: Int32(k)))
        }
        sums = []
        guard !entries.isEmpty else { return nil }

        // 3. Median cut.
        func stats(_ lo: Int, _ hi: Int) -> (score: Double, axis: Int) {
            var sw = 0.0
            var mean = [0.0, 0.0, 0.0, 0.0]
            for i in lo..<hi {
                let e = entries[i]
                let wt = Double(e.w)
                sw += wt
                mean[0] += Double(e.r) * wt; mean[1] += Double(e.g) * wt
                mean[2] += Double(e.b) * wt; mean[3] += Double(e.a) * wt
            }
            for c in 0..<4 { mean[c] /= sw }
            var variance = [0.0, 0.0, 0.0, 0.0]
            for i in lo..<hi {
                let e = entries[i]
                let wt = Double(e.w)
                let dr = Double(e.r) - mean[0], dg = Double(e.g) - mean[1]
                let db = Double(e.b) - mean[2], da = Double(e.a) - mean[3]
                variance[0] += dr * dr * wt; variance[1] += dg * dg * wt
                variance[2] += db * db * wt; variance[3] += da * da * wt
            }
            var axis = 0
            for c in 1..<4 where variance[c] > variance[axis] { axis = c }
            return (variance[axis], axis)
        }

        let first = stats(0, entries.count)
        var boxes = [Box(lo: 0, hi: entries.count, score: first.score, axis: first.axis)]
        while boxes.count < maxColors {
            var pick = -1
            var bestScore = 0.0
            for (i, box) in boxes.enumerated() where box.hi - box.lo >= 2 && box.score > bestScore {
                bestScore = box.score
                pick = i
            }
            guard pick >= 0 else { break }
            let box = boxes[pick]
            let axis = box.axis
            entries[box.lo..<box.hi].sort { channel($0, axis) < channel($1, axis) }
            var total = 0.0
            for i in box.lo..<box.hi { total += Double(entries[i].w) }
            var cum = 0.0
            var split = box.lo + 1
            for i in box.lo..<(box.hi - 1) {
                cum += Double(entries[i].w)
                split = i + 1
                if cum >= total / 2 { break }
            }
            let left = stats(box.lo, split), right = stats(split, box.hi)
            boxes[pick] = Box(lo: box.lo, hi: split, score: left.score, axis: left.axis)
            boxes.append(Box(lo: split, hi: box.hi, score: right.score, axis: right.axis))
        }

        var n = boxes.count
        var palette = [Float](repeating: 0, count: n * 4)
        for (i, box) in boxes.enumerated() {
            var sw = 0.0, r = 0.0, g = 0.0, b = 0.0, a = 0.0
            for j in box.lo..<box.hi {
                let e = entries[j]
                let wt = Double(e.w)
                sw += wt
                r += Double(e.r) * wt; g += Double(e.g) * wt; b += Double(e.b) * wt; a += Double(e.a) * wt
            }
            palette[i * 4] = Float(r / sw); palette[i * 4 + 1] = Float(g / sw)
            palette[i * 4 + 2] = Float(b / sw); palette[i * 4 + 3] = Float(a / sw)
        }

        // 4. K-means refinement over the histogram.
        for _ in 0..<3 {
            var acc = [Double](repeating: 0, count: n * 5)
            palette.withUnsafeBufferPointer { pal in
                for e in entries {
                    let i = nearest(pal.baseAddress!, n, e.r, e.g, e.b, e.a)
                    let wt = Double(e.w)
                    acc[i * 5] += Double(e.r) * wt; acc[i * 5 + 1] += Double(e.g) * wt
                    acc[i * 5 + 2] += Double(e.b) * wt; acc[i * 5 + 3] += Double(e.a) * wt
                    acc[i * 5 + 4] += wt
                }
            }
            for i in 0..<n where acc[i * 5 + 4] > 0 {
                let sw = acc[i * 5 + 4]
                for c in 0..<4 { palette[i * 4 + c] = Float(acc[i * 5 + c] / sw) }
            }
        }

        // 5. Round to 8-bit, drop duplicates, and put transparent colours first so
        //    the tRNS chunk can be truncated.
        var colors: [[UInt8]] = []
        var seen = Set<UInt32>()
        for i in 0..<n {
            let c = (0..<4).map { UInt8(min(255, max(0, palette[i * 4 + $0].rounded()))) }
            let packed = UInt32(c[0]) << 24 | UInt32(c[1]) << 16 | UInt32(c[2]) << 8 | UInt32(c[3])
            if seen.insert(packed).inserted { colors.append(c) }
        }
        colors.sort { $0[3] < $1[3] }
        n = colors.count
        palette = colors.flatMap { $0.map(Float.init) }
        let transparentCount = colors.filter { $0[3] < 255 }.count

        // 6. Map pixels to palette indices.
        var cache = [Int16](repeating: -1, count: bucketCount)
        palette.withUnsafeBufferPointer { pal in
            for e in entries {
                cache[Int(e.key)] = Int16(nearest(pal.baseAddress!, n, e.r, e.g, e.b, e.a))
            }
        }
        entries = []

        var indices = [UInt8](repeating: 0, count: count)
        px.withUnsafeBufferPointer { p in
            palette.withUnsafeBufferPointer { pal in
                cache.withUnsafeMutableBufferPointer { cache in
                    indices.withUnsafeMutableBufferPointer { out in
                        if !dither || n < 3 {
                            for i in 0..<count {
                                let o = i * 4
                                out[i] = UInt8(cache[key(Int(p[o]), Int(p[o + 1]), Int(p[o + 2]), Int(p[o + 3]))])
                            }
                            return
                        }
                        let strength: Float = 0.85
                        var cur = [Float](repeating: 0, count: (w + 2) * 3)
                        var next = [Float](repeating: 0, count: (w + 2) * 3)
                        for y in 0..<h {
                            for x in 0..<w {
                                let o = (y * w + x) * 4
                                let a = Int(p[o + 3])
                                if a == 0 {
                                    out[y * w + x] = UInt8(cache[key(0, 0, 0, 0)])
                                    continue
                                }
                                let e = (x + 1) * 3
                                let r = min(255, max(0, Float(p[o]) + cur[e]))
                                let g = min(255, max(0, Float(p[o + 1]) + cur[e + 1]))
                                let b = min(255, max(0, Float(p[o + 2]) + cur[e + 2]))
                                let k = key(Int(r), Int(g), Int(b), a)
                                var idx = Int(cache[k])
                                if idx < 0 {
                                    idx = nearest(pal.baseAddress!, n, r, g, b, Float(a))
                                    cache[k] = Int16(idx)
                                }
                                out[y * w + x] = UInt8(idx)
                                let er = (r - pal[idx * 4]) * strength
                                let eg = (g - pal[idx * 4 + 1]) * strength
                                let eb = (b - pal[idx * 4 + 2]) * strength
                                cur[e + 3] += er * 0.4375; cur[e + 4] += eg * 0.4375; cur[e + 5] += eb * 0.4375
                                next[e - 3] += er * 0.1875; next[e - 2] += eg * 0.1875; next[e - 1] += eb * 0.1875
                                next[e] += er * 0.3125; next[e + 1] += eg * 0.3125; next[e + 2] += eb * 0.3125
                                next[e + 3] += er * 0.0625; next[e + 4] += eg * 0.0625; next[e + 5] += eb * 0.0625
                            }
                            swap(&cur, &next)
                            for i in 0..<next.count { next[i] = 0 }
                        }
                    }
                }
            }
        }
        px = []

        return writePNG(width: w, height: h, indices: indices, colors: colors, transparentCount: transparentCount)
    }

    private static func writePNG(width w: Int, height h: Int, indices: [UInt8], colors: [[UInt8]],
                                 transparentCount: Int) -> Data? {
        let n = colors.count
        let depth = n <= 2 ? 1 : n <= 4 ? 2 : n <= 16 ? 4 : 8
        let rowBytes = (w * depth + 7) / 8
        var raw = [UInt8](repeating: 0, count: (rowBytes + 1) * h)
        raw.withUnsafeMutableBufferPointer { raw in
            indices.withUnsafeBufferPointer { src in
                for y in 0..<h {
                    let rowStart = y * (rowBytes + 1) + 1 // byte 0 is filter type "none"
                    if depth == 8 {
                        for x in 0..<w { raw[rowStart + x] = src[y * w + x] }
                    } else {
                        for x in 0..<w {
                            let bit = x * depth
                            let shift = 8 - depth - (bit & 7)
                            raw[rowStart + (bit >> 3)] |= src[y * w + x] << UInt8(shift)
                        }
                    }
                }
            }
        }

        var destLen = compressBound(uLong(raw.count))
        var compressed = [UInt8](repeating: 0, count: Int(destLen))
        guard compress2(&compressed, &destLen, raw, uLong(raw.count), 9) == Z_OK else { return nil }

        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        func be32(_ v: Int) -> [UInt8] {
            [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        }
        func chunk(_ type: String, _ body: [UInt8]) {
            let typed = Array(type.utf8) + body
            png.append(contentsOf: be32(body.count))
            png.append(contentsOf: typed)
            png.append(contentsOf: be32(Int(crc32(0, typed, uInt(typed.count)))))
        }

        chunk("IHDR", be32(w) + be32(h) + [UInt8(depth), 3, 0, 0, 0])
        chunk("PLTE", colors.flatMap { [$0[0], $0[1], $0[2]] })
        if transparentCount > 0 {
            chunk("tRNS", colors.prefix(transparentCount).map { $0[3] })
        }
        chunk("IDAT", Array(compressed.prefix(Int(destLen))))
        chunk("IEND", [])
        return png
    }
}
