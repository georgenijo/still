import AppKit
import ImageIO
import UniformTypeIdentifiers

/// What a photo looks like in a few hundred bytes: enough to tell whether two show the same scene, and how sharp each is.
struct Look: Sendable, Equatable {
    /// Brightness on a 16 by 16 grid, and color on an 8 by 8 one.
    let light: [UInt8]
    let color: [Int8]
    let hash: UInt64
    let aspect: Float
    /// 0 to 1: how abrupt the sharpest edges are. Low when nothing in the photo is in focus. Nil when there is too little to judge by.
    let focus: Float?
    /// Fine detail compared with coarse. Only meaningful between photos of the same scene.
    let detail: Float
    /// Of the original file, so a small copy never looks better than the photo it came from.
    private(set) var pixels: Int

    static let limit = 2048
    static let hashLimit = 6

    init?(_ path: String) {
        let raw = UTType(filenameExtension: (path as NSString).pathExtension)?.conforms(to: .rawImage) == true
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                // Developing a RAW takes seconds. The camera's own preview shows the same picture.
                (raw ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways): true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: Look.limit
              ] as CFDictionary) else { return nil }
        self.init(image)
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        if let w = props?[kCGImagePropertyPixelWidth] as? Int, let h = props?[kCGImagePropertyPixelHeight] as? Int { pixels = w * h }
    }

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        guard w >= 32, h >= 32, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self), row = ctx.bytesPerRow
        aspect = Float(w) / Float(h)
        pixels = w * h

        // Brightness for every pixel, and totals for each cell of the grid.
        var gray = [UInt8](repeating: 0, count: w * h)
        var red = [Int](repeating: 0, count: 256), green = red, blue = red, count = red
        gray.withUnsafeMutableBufferPointer { gray in
            for y in 0..<h {
                let line = bytes + y * row, out = gray.baseAddress! + y * w, first = y * 16 / h * 16
                for cell in 0..<16 {
                    let from = (cell * w + 15) / 16, to = ((cell + 1) * w + 15) / 16
                    var r = 0, g = 0, b = 0
                    for x in from..<to {
                        let p = line + x * 4, pr = Int(p[0]), pg = Int(p[1]), pb = Int(p[2])
                        r &+= pr; g &+= pg; b &+= pb
                        out[x] = UInt8(truncatingIfNeeded: (pr &* 77 &+ pg &* 150 &+ pb &* 29) >> 8)
                    }
                    red[first + cell] += r; green[first + cell] += g; blue[first + cell] += b; count[first + cell] += to - from
                }
            }
        }
        let cells = (0..<256).map { UInt8((red[$0] * 77 + green[$0] * 150 + blue[$0] * 29) / 256 / max(1, count[$0])) }
        light = cells
        var tint = [Int8]()
        for y in 0..<8 {
            for x in 0..<8 {
                let four = [0, 1, 16, 17].map { y * 32 + x * 2 + $0 }
                func mean(_ sums: [Int]) -> Int { four.reduce(0) { $0 + sums[$1] } / max(1, four.reduce(0) { $0 + count[$1] }) }
                let g = mean(green)
                tint.append(Int8((mean(red) - g) / 2))
                tint.append(Int8((mean(blue) - g) / 2))
            }
        }
        color = tint
        // Whether each cell of an 8 by 8 grid is brighter than its neighbor.
        var bits: UInt64 = 0
        for y in 0..<8 {
            for x in 0..<8 {
                let a = y * 32 + x * 2, b = y * 32 + (x == 7 ? 0 : x * 2 + 2)
                func sum(_ i: Int) -> Int { Int(cells[i]) + Int(cells[i + 1]) + Int(cells[i + 16]) + Int(cells[i + 17]) }
                bits = bits << 1 | (sum(a) > sum(b) ? 1 : 0)
            }
        }
        hash = bits
        (focus, detail) = Look.sharpness(gray, w, h)
    }

    /// Compares brightness steps between adjacent pixels with steps four pixels apart. At a sharp edge they are almost
    /// the same size. Blur spreads the edge out, so the short step shrinks. Contrast cancels out.
    private static func sharpness(_ gray: [UInt8], _ w: Int, _ h: Int) -> (Float?, Float) {
        let side = 64, columns = w / side, rows = h / side
        guard columns > 0, rows > 0 else { return (nil, 0) }
        var scores = [Float](), smooth = 0, fine = 0.0, coarse = 0.0
        gray.withUnsafeBufferPointer { gray in
            var near = [Int32](repeating: 0, count: 256), far = near
            /// The mean of the largest 2% of steps.
            func top(_ steps: [Int32], _ total: Int) -> Float {
                var left = Int32(max(1, total / 50)), sum: Int32 = 0, i = 255
                let want = left
                while i > 0 && left > 0 { let n = min(left, steps[i]); sum += n * Int32(i); left -= n; i -= 1 }
                return Float(sum) / Float(want)
            }
            for ty in 0..<rows {
                for tx in 0..<columns {
                    var worst: Float?
                    for step in [1, w] {
                        for i in 0..<256 { near[i] = 0; far[i] = 0 }
                        var short = 0, long = 0
                        for y in 0..<(side - 4) {
                            let line = gray.baseAddress! + (ty * side + y) * w + tx * side
                            for x in 0..<(side - 4) {
                                let p = Int(line[x])
                                let a = abs(Int(line[x + step]) - p), b = abs(Int(line[x + 4 * step]) - p)
                                near[a] += 1
                                far[b] += 1
                                short += a * a
                                long += b * b
                            }
                        }
                        fine += Double(short)
                        coarse += Double(long)
                        let total = (side - 4) * (side - 4), big = top(far, total)
                        // Too faint to tell apart from noise.
                        if big < 30 { continue }
                        // A shaken photo is only soft in one direction, so the softer one counts.
                        let ratio = top(near, total) / big
                        worst = min(worst ?? 1, ratio)
                    }
                    if let worst { scores.append(worst); continue }
                    // Plenty of contrast but no edges at all, which is what heavy blur leaves behind.
                    var low = UInt8.max, high = UInt8.min
                    for y in stride(from: 0, to: side, by: 4) {
                        for x in stride(from: 0, to: side, by: 4) {
                            let p = gray[(ty * side + y) * w + tx * side + x]
                            low = min(low, p)
                            high = max(high, p)
                        }
                    }
                    if high - low > 50 { smooth += 1 }
                }
            }
        }
        let detail = coarse > 0 ? Float(fine / coarse) : 0
        guard scores.count >= 3 else { return (smooth >= 3 ? 0.2 : nil, detail) }
        // Judged by the sharpest few places, since a sharp subject often has a soft background.
        scores.sort(by: >)
        return (scores[min(scores.count - 1, max(2, scores.count / 50))], detail)
    }

    /// How alike the shapes are, from -1 to 1, whatever the exposure. Nil when either photo is nearly blank.
    private func match(_ other: Look) -> Float? {
        var sa = 0, sb = 0, aa = 0, bb = 0, ab = 0
        for i in 0..<256 {
            let a = Int(light[i]), b = Int(other.light[i])
            sa += a; sb += b; aa += a * a; bb += b * b; ab += a * b
        }
        let va = Float(aa * 256 - sa * sa), vb = Float(bb * 256 - sb * sb), least: Float = 9 * 65536
        return va < least || vb < least ? nil : Float(ab * 256 - sa * sb) / (va * vb).squareRoot()
    }
    private func tint(_ other: Look) -> Float {
        var sum = 0
        for i in 0..<128 { sum += abs(Int(color[i]) - Int(other.color[i])) }
        return Float(sum) / 64
    }
    /// `close` photos were taken moments apart, so they may differ a little more.
    func resembles(_ other: Look, close: Bool) -> Bool {
        guard abs(aspect / other.aspect - 1) < 0.03 else { return false }
        if !close && (hash ^ other.hash).nonzeroBitCount > Look.hashLimit { return false }
        guard let match = match(other) else { return false }
        return match > (close ? 0.93 : 0.99) && tint(other) < (close ? 12 : 5)
    }
}

/// Saved compactly, since a plain list of numbers would take many times the space.
extension Look: Codable {
    private enum Key: String, CodingKey { case light = "l", color = "c", hash = "h", aspect = "a", focus = "f", detail = "d", pixels = "p" }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        light = [UInt8](try box.decode(Data.self, forKey: .light))
        color = try box.decode(Data.self, forKey: .color).map { Int8(bitPattern: $0) }
        hash = UInt64(bitPattern: try box.decode(Int64.self, forKey: .hash))
        aspect = try box.decode(Float.self, forKey: .aspect)
        focus = try box.decodeIfPresent(Float.self, forKey: .focus)
        detail = try box.decode(Float.self, forKey: .detail)
        pixels = try box.decode(Int.self, forKey: .pixels)
        // Everything else counts on these sizes.
        guard light.count == 256, color.count == 128 else { throw CocoaError(.coderReadCorrupt) }
    }
    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: Key.self)
        try box.encode(Data(light), forKey: .light)
        try box.encode(Data(color.map { UInt8(bitPattern: $0) }), forKey: .color)
        try box.encode(Int64(bitPattern: hash), forKey: .hash)
        try box.encode(aspect, forKey: .aspect)
        try box.encodeIfPresent(focus, forKey: .focus)
        try box.encode(detail, forKey: .detail)
        try box.encode(pixels, forKey: .pixels)
    }
}
