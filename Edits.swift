import AppKit
import IOSurface
import Metal

/// Changes to how a photo looks. The file itself is never touched.
struct Edits: Codable, Sendable, Hashable {
    /// Each runs from -1 to 1, with 0 as shot.
    var exposure: Float = 0
    var contrast: Float = 0
    var highlights: Float = 0
    var shadows: Float = 0
    var warmth: Float = 0
    var saturation: Float = 0
    /// Quarter turns clockwise, after the camera's own orientation.
    var turns = 0
    /// The part to keep, as shares of the turned photo measured from its top left corner.
    var crop = Edits.whole
    /// Degrees clockwise, to level a horizon. The photo is enlarged just enough to keep the frame full.
    var tilt: Float = 0

    static let steepest: Float = 20
    static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
    static let none = Edits()

    var isTonal: Bool { exposure != 0 || contrast != 0 || highlights != 0 || shadows != 0 || warmth != 0 || saturation != 0 }
    /// Without the crop, for choosing a new one.
    var uncropped: Edits { var e = self; e.crop = Edits.whole; return e }

    mutating func turn(_ by: Int) {
        turns = ((turns + by) % 4 + 4) % 4
        for _ in 0..<((by % 4 + 4) % 4) { crop = CGRect(x: 1 - crop.maxY, y: crop.minX, width: crop.height, height: crop.width) }
    }

    /// The camera's orientation combined with the quarter turns.
    static let turned: [Int] = (1...8).map { was in
        let want = StageView.turn(was).concatenating(CGAffineTransform(rotationAngle: -.pi / 2))
        return (1...8).first { now in
            let t = StageView.turn(now)
            return abs(t.a - want.a) + abs(t.b - want.b) + abs(t.c - want.c) + abs(t.d - want.d) < 0.01
        }!
    }
    func orientation(_ camera: Int) -> Int { (0..<turns).reduce(camera) { now, _ in Edits.turned[now - 1] } }

    /// Size of the finished photo in pixels.
    func size(_ photo: Photo) -> CGSize {
        let w = CGFloat(photo.width), h = CGFloat(photo.height)
        let full = orientation(photo.orientation) > 4 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        let grown = growth(full)
        return CGSize(width: full.width / grown * crop.width, height: full.height / grown * crop.height)
    }
    /// How much larger a tilted photo must be to cover its own frame. Output shrinks by the same amount, so no pixels are made up.
    func growth(_ full: CGSize) -> CGFloat {
        if tilt == 0 { return 1 }
        let angle = CGFloat(abs(tilt)) * .pi / 180
        // A touch more keeps the corners from blending with nothing.
        return (cos(angle) + sin(angle) * max(full.width / full.height, full.height / full.width)) * 1.002
    }
    /// All the turning there is, for a photo centered on the origin.
    func turning(_ camera: Int) -> CGAffineTransform {
        let turn = StageView.turn(orientation(camera))
        return tilt == 0 ? turn : turn.concatenating(CGAffineTransform(rotationAngle: -CGFloat(tilt) * .pi / 180))
    }
    /// The crop as a share of the stored pixels, before any turning, measured from the bottom left.
    func stored(_ camera: Int) -> CGRect {
        if crop == Edits.whole { return crop }
        let turn = orientation(camera)
        let middle = CGPoint(x: crop.midX - 0.5, y: 0.5 - crop.midY).applying(StageView.turn(turn).inverted())
        let size = turn > 4 ? CGSize(width: crop.height, height: crop.width) : crop.size
        return CGRect(x: middle.x + 0.5 - size.width / 2, y: middle.y + 0.5 - size.height / 2, width: size.width, height: size.height)
    }
}

/// Values missing from files saved by an earlier version keep their defaults.
extension Edits {
    private enum CodingKeys: String, CodingKey { case exposure, contrast, highlights, shadows, warmth, saturation, turns, crop, tilt }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        func read(_ key: CodingKeys) throws -> Float { try box.decodeIfPresent(Float.self, forKey: key) ?? 0 }
        exposure = try read(.exposure)
        contrast = try read(.contrast)
        highlights = try read(.highlights)
        shadows = try read(.shadows)
        warmth = try read(.warmth)
        saturation = try read(.saturation)
        turns = try box.decodeIfPresent(Int.self, forKey: .turns) ?? 0
        crop = try box.decodeIfPresent(CGRect.self, forKey: .crop) ?? Edits.whole
        tilt = try read(.tilt)
    }
}

/// Applies edits on the GPU, reading and writing the same kind of memory the screen uses.
final class Darkroom: @unchecked Sendable {
    static let shared = Darkroom()
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Darkroom.code, options: nil), let kernel = library.makeFunction(name: "develop"),
              let pipeline = try? device.makeComputePipelineState(function: kernel) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
    }

    private func texture(_ surface: IOSurface, _ usage: MTLTextureUsage) -> MTLTexture? {
        let about = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: surface.width, height: surface.height, mipmapped: false)
        about.usage = usage
        about.storageMode = .shared
        return device.makeTexture(descriptor: about, iosurface: unsafeBitCast(surface, to: IOSurfaceRef.self), plane: 0)
    }
    /// Fills `to` with the edited photo and waits for it, so what is shown is always complete.
    func develop(_ from: IOSurface, into to: IOSurface, _ edits: Edits) -> Bool {
        guard let source = texture(from, .shaderRead), let target = texture(to, .shaderWrite),
              let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { return false }
        var values: [Float] = [edits.exposure, edits.contrast, edits.highlights, edits.shadows, edits.warmth, edits.saturation]
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(target, index: 1)
        encoder.setBytes(&values, length: values.count * 4, index: 0)
        encoder.dispatchThreads(MTLSize(width: from.width, height: from.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: pipeline.maxTotalThreadsPerThreadgroup / pipeline.threadExecutionWidth, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return commands.status == .completed
    }

    private static let code = """
    #include <metal_stdlib>
    using namespace metal;
    struct Edits { float exposure, contrast, highlights, shadows, warmth, saturation; };
    static float3 toLight(float3 v) { return select(pow((v + 0.055) / 1.055, 2.4), v / 12.92, v <= 0.04045); }
    static float3 fromLight(float3 v) { return select(1.055 * pow(v, 1 / 2.4) - 0.055, v * 12.92, v <= 0.0031308); }
    static float bright(float3 v) { return dot(v, float3(0.2126, 0.7152, 0.0722)); }

    kernel void develop(texture2d<float, access::read> from [[texture(0)]], texture2d<float, access::write> to [[texture(1)]],
                        constant Edits &e [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
        float4 pixel = from.read(at);
        float3 v = pixel.rgb;
        if (e.exposure != 0 || e.warmth != 0) {
            float3 light = toLight(v);
            // Warmer means more red and less blue at the same overall brightness.
            float3 balance = float3(exp2(e.warmth * 0.45), 1, exp2(-e.warmth * 0.65));
            light *= balance / bright(balance) * exp2(e.exposure * 2);
            // Colors that no longer fit fade toward white instead of shifting hue.
            float top = max(light.r, max(light.g, light.b));
            if (top > 1) light = mix(light / top, float3(1), min(1.0, (top - 1) * 0.35));
            v = fromLight(saturate(light));
        }
        if (e.shadows != 0 || e.highlights != 0) {
            float y = bright(v), rest = 1 - y;
            float lifted = y + e.shadows * (e.shadows > 0 ? 1.8 : 0.9) * y * rest * rest * rest
                             + e.highlights * (e.highlights < 0 ? 1.8 : 0.9) * rest * y * y * y;
            v = saturate(v * (lifted / max(y, 0.0001)));
        }
        if (e.contrast > 0) v = mix(v, v * v * (3 - 2 * v), e.contrast);
        else if (e.contrast < 0) v = mix(v, float3(0.5), -e.contrast * 0.5);
        if (e.saturation != 0) v = mix(float3(bright(v)), v, 1 + e.saturation);
        // A trace of noise, less than one step, hides banding in skies.
        float noise = fract(52.9829189 * fract(dot(float2(at), float2(0.06711056, 0.00583715)))) - 0.5;
        to.write(float4(min(saturate(v + noise / 255), float3(pixel.a)), pixel.a), at);
    }
    """

    /// The finished photo as an ordinary image, turned and cropped. For thumbnails and export.
    static func geometry(_ width: Int, _ height: Int, _ camera: Int, _ edits: Edits) -> (turn: CGAffineTransform, full: CGSize, part: CGRect) {
        let orientation = edits.orientation(camera)
        let whole = orientation > 4 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let grown = edits.growth(whole), full = CGSize(width: whole.width / grown, height: whole.height / grown)
        if edits.tilt != 0 {
            // Rounded inward, so the edges never reach past the photo.
            let left = (edits.crop.minX * full.width).rounded(.up), low = ((1 - edits.crop.maxY) * full.height).rounded(.up)
            let part = CGRect(x: left, y: low, width: max(1, (edits.crop.maxX * full.width).rounded(.down) - left), height: max(1, ((1 - edits.crop.minY) * full.height).rounded(.down) - low))
            return (edits.turning(camera), full, part)
        }
        let x = (edits.crop.minX * full.width).rounded(), y = (edits.crop.minY * full.height).rounded()
        let w = max(1, (edits.crop.maxX * full.width).rounded() - x), h = max(1, (edits.crop.maxY * full.height).rounded() - y)
        return (StageView.turn(orientation), full, CGRect(x: x, y: full.height - y - h, width: w, height: h))
    }
    func finish(_ surface: IOSurface, _ edits: Edits, _ shape: (turn: CGAffineTransform, full: CGSize, part: CGRect)) -> CGImage? {
        var surface = surface
        let space = surface.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        if edits.isTonal {
            guard let out = Photo.surface(surface.width, surface.height, space), develop(surface, into: out, edits) else { return nil }
            surface = out
        }
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let image = CGContext(data: surface.baseAddress, width: surface.width, height: surface.height, bitsPerComponent: 8,
                                    bytesPerRow: surface.bytesPerRow, space: space, bitmapInfo: info)?.makeImage() else { return nil }
        if shape.turn.isIdentity && shape.part.size == shape.full { return image }
        guard let ctx = CGContext(data: nil, width: Int(shape.part.width), height: Int(shape.part.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: info) else { return nil }
        // Without a tilt, whole pixels only move and nothing is resampled.
        ctx.interpolationQuality = edits.tilt == 0 ? .none : .high
        ctx.translateBy(x: shape.full.width / 2 - shape.part.minX, y: shape.full.height / 2 - shape.part.minY)
        ctx.concatenate(shape.turn)
        let w = CGFloat(image.width), h = CGFloat(image.height)
        ctx.draw(image, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        return ctx.makeImage()
    }
}

extension IOSurface {
    var colorSpace: CGColorSpace? {
        IOSurfaceCopyValue(unsafeBitCast(self, to: IOSurfaceRef.self), kIOSurfaceColorSpace).flatMap { CGColorSpace(propertyListPlist: $0) }
    }
}
