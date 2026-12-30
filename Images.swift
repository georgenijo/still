import AppKit
import CoreImage
import CryptoKit
import ImageIO
import IOSurface
import UniformTypeIdentifiers
import VideoToolbox

struct Photo: @unchecked Sendable {
    /// Layer contents, largest first, each half the size of the one before.
    private(set) var levels: [Any]
    let width: Int
    let height: Int
    private(set) var cost: Int
    /// How many of the largest levels were dropped to save memory.
    private var dropped = 0
    /// EXIF orientation still to be applied when drawing. Thumbnails are already upright.
    var orientation = 1
    var pixels: String?
    var taken: String?
    var shot: Shot?
    var preview = false
    var damaged = false
    /// Has several frames meant to be played.
    var moves = false
    /// How long a video runs.
    var seconds: Double?

    /// Size on screen, after orientation.
    var size: CGSize { orientation > 4 ? CGSize(width: height, height: width) : CGSize(width: width, height: height) }

    init(thumbnail image: CGImage) {
        levels = [image]
        width = image.width
        height = image.height
        cost = image.bytesPerRow * image.height
        preview = true
    }

    /// Copies pixels into surfaces the GPU can use directly. A plain CGImage would be copied on the main thread
    /// when shown, about 33 ms for 24 megapixels. Smaller levels keep large photos smooth when scaled down.
    init?(surfaces image: CGImage) {
        let width = image.width, height = image.height
        var space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        if space.model != .rgb || CGColorSpaceUsesExtendedRange(space) || CGColorSpaceUsesITUR_2100TF(space) {
            space = CGColorSpace(name: CGColorSpace.displayP3)!
        }
        guard let first = Photo.surface(width, height, space) else { return nil }
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        first.lock(options: [], seed: nil)
        let ctx = CGContext(data: first.baseAddress, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: first.bytesPerRow, space: space, bitmapInfo: info)
        ctx?.setBlendMode(.copy)
        ctx?.interpolationQuality = .none
        ctx?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        first.unlock(options: [], seed: nil)
        guard ctx != nil else { return nil }
        self.init(ready: first, space)
    }
    /// Takes a full-size surface that is already filled, and adds the smaller levels.
    private init?(ready first: IOSurface, _ space: CGColorSpace) {
        width = first.width
        height = first.height
        if let profile = space.copyPropertyList() { IOSurfaceSetValue(first, kIOSurfaceColorSpace, profile) }
        var all = [first]
        while all.count < 3, let last = all.last, max(last.width, last.height) > 1600, min(last.width, last.height) > 1,
              let next = Photo.surface(last.width / 2, last.height / 2, space) {
            Photo.halve(last, next)
            all.append(next)
        }
        levels = all
        cost = all.reduce(0) { $0 + $1.allocationSize }
    }
    /// Averages each 2 by 2 block, on several cores. About 15 times faster than a general resampler.
    private static func halve(_ from: IOSurface, _ to: IOSurface) {
        from.lock(options: .readOnly, seed: nil)
        to.lock(options: [], seed: nil)
        nonisolated(unsafe) let source = from.baseAddress, target = to.baseAddress
        let sourceRow = from.bytesPerRow, targetRow = to.bytesPerRow, w = to.width, h = to.height, parts = 4
        DispatchQueue.concurrentPerform(iterations: parts) { part in
            for y in h * part / parts ..< h * (part + 1) / parts {
                let a = source + y * 2 * sourceRow, b = a + sourceRow, out = target + y * targetRow
                var x = 0
                while x + 4 <= w {
                    let p = a.loadUnaligned(fromByteOffset: x * 8, as: SIMD32<UInt8>.self), q = b.loadUnaligned(fromByteOffset: x * 8, as: SIMD32<UInt8>.self)
                    let sum = unsafeBitCast(SIMD32<UInt16>(truncatingIfNeeded: p) &+ SIMD32<UInt16>(truncatingIfNeeded: q), to: SIMD8<UInt64>.self)
                    let even = unsafeBitCast(sum.evenHalf, to: SIMD16<UInt16>.self), odd = unsafeBitCast(sum.oddHalf, to: SIMD16<UInt16>.self)
                    out.storeBytes(of: SIMD16<UInt8>(truncatingIfNeeded: (even &+ odd &+ 2) &>> 2), toByteOffset: x * 4, as: SIMD16<UInt8>.self)
                    x += 4
                }
                while x < w {
                    for c in 0..<4 {
                        let i = x * 8 + c
                        func v(_ row: UnsafeMutableRawPointer, _ i: Int) -> Int { Int(row.load(fromByteOffset: i, as: UInt8.self)) }
                        out.storeBytes(of: UInt8((v(a, i) + v(a, i + 4) + v(b, i) + v(b, i + 4) + 2) / 4), toByteOffset: x * 4 + c, as: UInt8.self)
                    }
                    x += 1
                }
            }
        }
        to.unlock(options: [], seed: nil)
        from.unlock(options: .readOnly, seed: nil)
    }
    static func surface(_ width: Int, _ height: Int, _ space: CGColorSpace) -> IOSurface? {
        let surface = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA])
        if let surface, let profile = space.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, profile) }
        return surface
    }

    var isHuge: Bool { width * height > 60_000_000 }
    /// Half size for huge photos, for when several are on screen.
    var lighter: Photo {
        guard isHuge, dropped == 0, levels.count > 1, let first = levels[0] as? IOSurface else { return self }
        var copy = self
        copy.levels.removeFirst()
        copy.dropped = 1
        copy.cost -= first.allocationSize
        return copy
    }

    /// The smallest level that still has enough pixels when drawn at `scale` device pixels per image pixel.
    func level(_ scale: CGFloat) -> Any {
        var scale = scale * CGFloat(1 << dropped), i = 0
        while i + 1 < levels.count && scale <= 0.5 { i += 1; scale *= 2 }
        return levels[i]
    }

    private static func source(_ path: String) -> CGImageSource? {
        CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    private static func thumbnail(_ src: CGImageSource, _ limit: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: limit
        ] as CFDictionary)
    }

    /// Decodes at native resolution. Resampling costs several times more than the decode, so the GPU scales instead.
    static func full(_ path: String) -> Photo? {
        if Scan.isVideo((path as NSString).pathExtension) { return video(path) }
        // Reading common formats in one go is quicker than letting ImageIO fetch pieces.
        let ext = (path as NSString).pathExtension.lowercased()
        let whole = ["jpg", "jpeg", "heic", "heif", "png"].contains(ext) ? try? Data(contentsOf: URL(fileURLWithPath: path)) : nil
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = whole.flatMap({ CGImageSourceCreateWithData($0 as CFData, options) }) ?? source(path) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let raw = props?[kCGImagePropertyOrientation] as? Int ?? 1
        var orientation = (1...8).contains(raw) ? raw : 1
        let broken = whole.map { $0.starts(with: [0xFF, 0xD8]) ? !JPEG.isComplete($0) : ext.hasPrefix("hei") && !HEIF.isComplete($0) } ?? false
        let image: CGImage?
        var made: Photo?
        if max(w, h) > 16384 || w * h > 160_000_000 {
            image = thumbnail(src, 8192)
            orientation = 1
        } else {
            // Not decoded until drawn, so this is a cheap way to get the real color profile.
            image = CGImageSourceCreateImageAtIndex(src, 0, options)
            if !broken, let whole, let space = image?.colorSpace, space.model == .rgb, JPEG.suits(whole, w, h), let surface = JPEG.decode(whole, w, h) {
                made = Photo(ready: surface, space)
            } else if !broken, let whole, let image, ext != "png", CGImageSourceGetPrimaryImageIndex(src) == 0, let surface = Direct.decode(whole, image) {
                made = Photo(ready: surface, image.colorSpace!)
            }
        }
        guard let image, var photo = made ?? Photo(surfaces: image) else { return nil }
        let exif = props?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        photo.orientation = orientation
        photo.pixels = raw > 4 ? "\(h) × \(w)" : "\(w) × \(h)"
        photo.taken = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap(readable)
        photo.shot = Shot(props)
        photo.moves = ["gif", "png", "webp", "heics"].contains(ext) && CGImageSourceGetCount(src) > 1
        photo.damaged = broken || CGImageSourceGetStatusAtIndex(src, 0) != .statusComplete
        return photo
    }

    private static func readable(_ exif: String) -> String? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return parser.date(from: exif)?.formatted(date: .abbreviated, time: .shortened)
    }

    static func small(_ path: String, limit: Int) -> CGImage? {
        if Scan.isVideo((path as NSString).pathExtension) { return poster(path, limit: limit)?.image }
        return source(path).flatMap { thumbnail($0, limit) }
    }

    private static func hasPreview(_ src: CGImageSource) -> Bool {
        guard let file = CGImageSourceCopyProperties(src, nil) as? [CFString: Any],
              let contents = file[kCGImagePropertyFileContentsDictionary] as? [CFString: Any],
              let images = contents[kCGImagePropertyImages] as? [[CFString: Any]], let first = images.first else { return false }
        return (first[kCGImagePropertyThumbnailImages] as? [Any])?.isEmpty == false
    }

    /// The tiny preview cameras store in the file header. Reading it avoids the whole file, which matters on slow cards.
    static func embedded(_ path: String) -> Photo? {
        if Scan.isVideo((path as NSString).pathExtension) { return nil }
        // Without a real embedded preview ImageIO may decode the whole photo here, which `small` does and saves.
        let camera = UTType(filenameExtension: (path as NSString).pathExtension)?.conforms(to: .rawImage) == true
        guard let src = source(path), camera || hasPreview(src), let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 640
        ] as CFDictionary), max(image.width, image.height) >= 120 else { return nil }
        return Photo(thumbnail: image)
    }
}

/// Core Image can decode HEIC and JPEG straight into a surface, about five times faster than drawing the image into one.
enum Direct {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// Nil when the picture needs the ordinary route.
    static func decode(_ data: Data, _ image: CGImage) -> IOSurface? {
        guard let space = image.colorSpace, space.model == .rgb, !CGColorSpaceUsesExtendedRange(space), !CGColorSpaceUsesITUR_2100TF(space),
              [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo),
              let picture = CIImage(data: data, options: [.colorSpace: space]),
              picture.extent == CGRect(x: 0, y: 0, width: image.width, height: image.height),
              let surface = Photo.surface(image.width, image.height, space) else { return nil }
        let target = CIRenderDestination(ioSurface: surface)
        target.colorSpace = space
        guard (try? context.startTask(toRender: picture, from: picture.extent, to: target, at: .zero).waitUntilCompleted()) != nil else { return nil }
        // A surface starts out clear, so clear pixels mean part of the picture was never drawn.
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        for y in stride(from: 0, to: surface.height, by: 32) {
            for x in stride(from: 0, to: surface.width, by: 32) where surface.baseAddress.load(fromByteOffset: y * surface.bytesPerRow + x * 4 + 3, as: UInt8.self) != 255 { return nil }
        }
        return surface
    }
}

enum HEIF {
    /// Whether every part of the file is as long as it says it is. The system decoders don't mention missing data.
    static func isComplete(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var at = 0
            while at < bytes.count {
                guard at + 8 <= bytes.count else { return false }
                var length = Int(UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
                if length == 0 { return true }
                if length == 1 {
                    guard at + 16 <= bytes.count else { return false }
                    length = Int(clamping: UInt64(bigEndian: bytes.loadUnaligned(fromByteOffset: at + 8, as: UInt64.self)))
                }
                guard length >= 8, length <= bytes.count - at else { return false }
                at += length
            }
            return true
        }
    }
}

/// The system video decoder also reads ordinary camera JPEGs, in under half the time ImageIO takes.
enum JPEG {
    /// Whether the picture data has its end marker. ImageIO fills in what is missing without saying so.
    static func isComplete(_ data: Data) -> Bool {
        var i = 2
        while i + 4 <= data.count, data[i] == 0xFF {
            let marker = data[i + 1]
            if marker == 0xFF { i += 1; continue }
            // Searching from here skips the end marker of an embedded thumbnail.
            if marker == 0xDA { return data.range(of: Data([0xFF, 0xD9]), options: .backwards, in: i..<data.count) != nil }
            i += 2 + (Int(data[i + 2]) << 8 | Int(data[i + 3]))
        }
        return false
    }
    /// Only the plain kind whose pixels match ImageIO's: baseline, 8-bit, 4:2:0 color, whole blocks, properly ended.
    static func suits(_ data: Data, _ w: Int, _ h: Int) -> Bool {
        guard w >= 1024, h >= 1024, w % 16 == 0, h % 16 == 0 else { return false }
        return data.withUnsafeBytes { bytes in
            guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return false }
            var i = 2, fits = false
            while i + 4 <= bytes.count, bytes[i] == 0xFF {
                let marker = bytes[i + 1], length = Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
                if marker == 0xFF { i += 1; continue }
                if marker == 0xDA { return fits }
                // Adobe's marker can mean the colors aren't stored the usual way.
                if marker == 0xEE { return false }
                if (0xC1...0xCF).contains(marker) && marker != 0xC4 && marker != 0xC8 && marker != 0xCC { return false }
                if marker == 0xC0 {
                    guard length == 17, i + 19 <= bytes.count else { return false }
                    let height = Int(bytes[i + 5]) << 8 | Int(bytes[i + 6]), width = Int(bytes[i + 7]) << 8 | Int(bytes[i + 8])
                    fits = bytes[i + 4] == 8 && width == w && height == h && bytes[i + 9] == 3
                        && bytes[i + 11] == 0x22 && bytes[i + 14] == 0x11 && bytes[i + 17] == 0x11
                }
                i += 2 + length
            }
            return false
        }
    }
    static func decode(_ data: Data, _ w: Int, _ h: Int) -> IOSurface? {
        let data = data as NSData
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_JPEG, width: Int32(w), height: Int32(h), extensions: nil, formatDescriptionOut: &format)
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: UnsafeMutableRawPointer(mutating: data.bytes), blockLength: data.length,
            blockAllocator: kCFAllocatorNull, customBlockSource: nil, offsetToData: 0, dataLength: data.length, flags: 0, blockBufferOut: &block)
        var sample: CMSampleBuffer?, size = data.length
        guard let format, let block,
              CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
                  sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return nil }
        let wanted: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()]
        var session: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: wanted as CFDictionary, outputCallback: nil, decompressionSessionOut: &session) == noErr, let session else { return nil }
        nonisolated(unsafe) var buffer: CVPixelBuffer?
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr { buffer = image }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        VTDecompressionSessionInvalidate(session)
        return withExtendedLifetime(data) {
            guard let buffer, CVPixelBufferGetWidth(buffer) == w, CVPixelBufferGetHeight(buffer) == h,
                  let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return nil }
            return unsafeBitCast(surface, to: IOSurface.self)
        }
    }
}

/// Thumbnails kept between launches, keyed by path, date and size so an edited file gets a new one.
struct DiskCache: Sendable {
    let folder: URL

    init(_ folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    static let standard: DiskCache = {
        #if TESTING
        DiskCache(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/TestCache"))
        #else
        DiskCache(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("local.still.viewer/thumbnails"))
        #endif
    }()

    func file(_ item: Item) -> URL {
        let name = SHA256.hash(data: Data(item.id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name)
    }
    func read(_ item: Item) -> Photo? {
        guard let src = CGImageSourceCreateWithURL(file(item) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        return Photo(thumbnail: image)
    }
    func write(_ image: CGImage, _ item: Item) {
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, (opaque ? UTType.jpeg : .png).identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        if CGImageDestinationFinalize(out) { try? data.write(to: file(item), options: .atomic) }
    }
    func remove(_ item: Item) { try? FileManager.default.removeItem(at: file(item)) }

    /// Drops the oldest thumbnails once the cache passes `limit` bytes.
    func prune(limit: Int) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        let files = found.compactMap { url -> (URL, Int, Date)? in
            guard let v = try? url.resourceValues(forKeys: keys), let size = v.fileSize, let date = v.contentModificationDate else { return nil }
            return (url, size, date)
        }
        var total = files.reduce(0) { $0 + $1.1 }
        guard total > limit else { return }
        for (url, size, _) in files.sorted(by: { $0.2 < $1.2 }) where total > limit * 4 / 5 {
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }
}

/// Decodes off the main thread, sharing one job between everyone who wants the same photo.
@MainActor
final class Loader {
    typealias Decode = @Sendable (Item) -> Photo?
    private final class Box { let photo: Photo; init(_ photo: Photo) { self.photo = photo } }
    private final class Job {
        let op = BlockOperation()
        var waiters: [Int: (Photo?) -> Void] = [:]
    }
    struct Ticket { let key: String; let number: Int }

    private let cache = NSCache<NSString, Box>()
    private let queue = OperationQueue()
    private let quick: Decode?
    private let decode: Decode
    private var jobs: [String: Job] = [:]
    private var next = 0
    private var pinned: [String: Photo?] = [:]

    init(megabytes: Int, workers: Int, quick: Decode? = nil, decode: @escaping Decode) {
        cache.totalCostLimit = megabytes << 20
        queue.maxConcurrentOperationCount = workers
        queue.qualityOfService = .userInitiated
        self.quick = quick
        self.decode = decode
    }

    static func thumbnails() -> Loader {
        let disk = DiskCache.standard
        return Loader(megabytes: 256, workers: min(10, max(3, ProcessInfo.processInfo.activeProcessorCount - 3)),
                      quick: { disk.read($0) ?? Photo.embedded($0.path) }) { item in
            if let hit = disk.read(item) { return hit }
            guard let image = Photo.small(item.path, limit: 640) else { return nil }
            let photo = Photo(thumbnail: image)
            disk.write(image, item)
            return photo
        }
    }
    static func photos() -> Loader {
        let memory = Int(ProcessInfo.processInfo.physicalMemory >> 20)
        return Loader(megabytes: min(360, memory / 24), workers: 3) { Photo.full($0.path) }
    }

    func cached(_ item: Item) -> Photo? { (pinned[item.id] ?? nil) ?? cache.object(forKey: item.id as NSString)?.photo }

    /// Keeps these photos in memory whatever the cache decides, and releases the previous set.
    func pin(_ items: [Item]) {
        var new: [String: Photo?] = [:]
        for item in items { new.updateValue(cached(item), forKey: item.id) }
        pinned = new
    }

    /// Calls `done` on the main thread, possibly first with a rough preview. Nothing is called after `cancel`.
    @discardableResult
    func load(_ item: Item, urgent: Bool = true, done: @escaping (Photo?) -> Void = { _ in }) -> Ticket? {
        if let hit = cached(item) { done(hit); return nil }
        let key = item.id
        next += 1
        let ticket = Ticket(key: key, number: next)
        if let job = jobs[key] {
            job.waiters[next] = done
            if urgent { job.op.queuePriority = .veryHigh }
            return ticket
        }
        let job = Job()
        job.waiters[next] = done
        jobs[key] = job
        job.op.queuePriority = urgent ? .veryHigh : .low
        let op = job.op
        op.addExecutionBlock { [weak self, weak op, quick, decode] in
            autoreleasepool {
                if let quick, let rough = quick(item) {
                    let final = max(rough.width, rough.height) > 512
                    DispatchQueue.main.async { self?.deliver(rough, key, op, final: final) }
                    if final { return }
                }
                guard op?.isCancelled == false else { return }
                let photo = decode(item)
                DispatchQueue.main.async { self?.deliver(photo, key, op, final: true) }
            }
        }
        queue.addOperation(op)
        return ticket
    }

    /// Only what is ready almost at once: a saved thumbnail or the camera's embedded preview.
    /// Building a thumbnail here would compete with decoding the photo itself.
    func glance(_ item: Item, done: @escaping (Photo) -> Void) {
        guard let quick else { return }
        nonisolated(unsafe) let done = done
        let op = BlockOperation { autoreleasepool {
            if let photo = quick(item) { DispatchQueue.main.async { done(photo) } }
        } }
        op.queuePriority = .veryHigh
        queue.addOperation(op)
    }

    private func deliver(_ photo: Photo?, _ key: String, _ op: Operation?, final: Bool) {
        if final, let photo {
            cache.setObject(Box(photo), forKey: key as NSString, cost: photo.cost)
            if pinned.keys.contains(key) { pinned.updateValue(photo, forKey: key) }
        }
        guard let job = jobs[key], job.op === op else { return }
        if final { jobs[key] = nil }
        for done in job.waiters.values { done(photo) }
    }

    func cancel(_ ticket: Ticket?) {
        guard let ticket, let job = jobs[ticket.key] else { return }
        job.waiters[ticket.number] = nil
        if job.waiters.isEmpty {
            job.op.cancel()
            jobs[ticket.key] = nil
        }
    }
}
