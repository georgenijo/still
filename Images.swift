import Accelerate
import AppKit
import CryptoKit
import ImageIO
import IOSurface
import UniformTypeIdentifiers

struct Photo: @unchecked Sendable {
    /// Layer contents, largest first, each half the size of the one before.
    let levels: [Any]
    let width: Int
    let height: Int
    let cost: Int
    /// EXIF orientation still to be applied when drawing. Thumbnails are already upright.
    var orientation = 1
    var pixels: String?
    var taken: String?
    var preview = false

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
    private init?(surfaces image: CGImage) {
        width = image.width
        height = image.height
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
        var all = [first]
        while all.count < 3, let last = all.last, max(last.width, last.height) > 1600,
              let next = Photo.surface(max(1, last.width / 2), max(1, last.height / 2), space) {
            last.lock(options: .readOnly, seed: nil)
            next.lock(options: [], seed: nil)
            var from = vImage_Buffer(data: last.baseAddress, height: UInt(last.height), width: UInt(last.width), rowBytes: last.bytesPerRow)
            var to = vImage_Buffer(data: next.baseAddress, height: UInt(next.height), width: UInt(next.width), rowBytes: next.bytesPerRow)
            let status = vImageScale_ARGB8888(&from, &to, nil, vImage_Flags(kvImageEdgeExtend))
            next.unlock(options: [], seed: nil)
            last.unlock(options: .readOnly, seed: nil)
            guard status == kvImageNoError else { break }
            all.append(next)
        }
        levels = all
        cost = all.reduce(0) { $0 + $1.allocationSize }
    }
    private static func surface(_ width: Int, _ height: Int, _ space: CGColorSpace) -> IOSurface? {
        let surface = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA])
        if let surface, let profile = space.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, profile) }
        return surface
    }

    /// The smallest level that still has enough pixels when drawn at `scale` device pixels per image pixel.
    func level(_ scale: CGFloat) -> Any {
        var scale = scale, i = 0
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
        guard let src = source(path) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let raw = props?[kCGImagePropertyOrientation] as? Int ?? 1
        var orientation = (1...8).contains(raw) ? raw : 1
        let image: CGImage?
        if max(w, h) > 12000 || w * h > 80_000_000 {
            image = thumbnail(src, 8192)
            orientation = 1
        } else {
            image = CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        guard let image, var photo = Photo(surfaces: image) else { return nil }
        let exif = props?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        photo.orientation = orientation
        photo.pixels = raw > 4 ? "\(h) × \(w)" : "\(w) × \(h)"
        photo.taken = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap(readable)
        return photo
    }

    private static func readable(_ exif: String) -> String? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return parser.date(from: exif)?.formatted(date: .abbreviated, time: .shortened)
    }

    static func small(_ path: String, limit: Int) -> CGImage? {
        source(path).flatMap { thumbnail($0, limit) }
    }

    /// The tiny preview cameras store in the file header. Reading it avoids the whole file, which matters on slow cards.
    static func embedded(_ path: String) -> Photo? {
        guard let src = source(path), let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 640
        ] as CFDictionary), max(image.width, image.height) >= 120 else { return nil }
        return Photo(thumbnail: image)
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
