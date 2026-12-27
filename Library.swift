import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

struct Scan {
    var files = [URL]()
    var skipped = 0
    var error: String?

    static func read(_ root: URL) -> Scan {
        var scan = Scan()
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: root.path) else {
            scan.error = fm.fileExists(atPath: root.path)
                ? "Allow Still to read this folder, or choose another one."
                : "Reconnect the drive or choose another folder."
            return scan
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .isVolumeKey]
        guard let items = fm.enumerator(at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _,_ in
                scan.skipped += 1
                return true
            }) else { scan.error = "This folder couldn’t be opened."; return scan }
        var extensions: [String: Bool] = [:]
        for case let url as URL in items {
            if Task.isCancelled { return Scan() }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { scan.skipped += 1; continue }
            if values.isSymbolicLink == true || values.isVolume == true {
                if values.isDirectory == true { items.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true else { continue }
            let ext = url.pathExtension.lowercased()
            if extensions[ext] == nil {
                extensions[ext] = !ext.isEmpty && UTType(filenameExtension: ext)?.conforms(to: .image) == true
            }
            if extensions[ext] == true { scan.files.append(url) }
        }
        scan.files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return scan
    }
}

struct Photo {
    let image: CGImage
    let pixels: String
    let date: String?
    let size: String?

    static func decode(_ file: URL, limit: Int) -> Photo? {
        guard let src = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: limit
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? image.width
        let h = props?[kCGImagePropertyPixelHeight] as? Int ?? image.height
        let rotated = (props?[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        let fileInfo = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = fileInfo?.fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        let date = fileInfo?.contentModificationDate?.formatted(date: .abbreviated, time: .shortened)
        return Photo(image: image, pixels: "\(rotated ? h : w) × \(rotated ? w : h)", date: date, size: size)
    }
}

private final class Box: NSObject {
    let photo: Photo
    init(_ photo: Photo) { self.photo = photo }
}

// An operation writes its result once, before its completion block runs.
private final class DecodeResult: @unchecked Sendable {
    var photo: Photo?
}

final class Images: @unchecked Sendable {
    private let cache = NSCache<NSString, Box>()
    private let queue = OperationQueue()
    private let limit: Int
    init(_ limit: Int, megabytes: Int, workers: Int) {
        self.limit = limit
        cache.totalCostLimit = megabytes * 1024 * 1024
        queue.maxConcurrentOperationCount = workers
        queue.qualityOfService = .userInitiated
    }
    func cached(_ file: URL) -> Photo? { cache.object(forKey: file.path as NSString)?.photo }
    func load(_ file: URL, background: Bool = false) async -> Photo? {
        if let hit = cached(file) { return hit }
        let op = BlockOperation()
        op.queuePriority = background ? .low : .high
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                let result = DecodeResult()
                op.addExecutionBlock { [weak op, self] in
                    guard op?.isCancelled == false else { return }
                    autoreleasepool {
                        guard let photo = cached(file) ?? Photo.decode(file, limit: limit) else { return }
                        let box = Box(photo)
                        cache.setObject(box, forKey: file.path as NSString, cost: photo.image.bytesPerRow * photo.image.height)
                        result.photo = photo
                    }
                }
                op.completionBlock = { continuation.resume(returning: result.photo) }
                queue.addOperation(op)
            }
        }, onCancel: { op.cancel() })
    }
}

@MainActor
final class Library: ObservableObject {
    @Published var root: URL?
    @Published var files = [URL]()
    @Published var index = 0
    @Published var grid = false
    @Published var info = false
    @Published var zoom: CGFloat = 1
    @Published var offset = CGSize.zero
    @Published var busy = false
    @Published var message: String?
    @Published var skipped = 0
    @Published var photo: Photo?
    @Published var failed = false
    @Published var volumes = [URL]()
    @Published var cellWidth = 220.0
    private var scanTask: Task<Void,Never>?
    private var imageTask: Task<Void,Never>?
    var small = Images(540, megabytes: 96, workers: 3)
    var large = Images(5120, megabytes: 240, workers: 2)
    var current: URL? { files.indices.contains(index) ? files[index] : nil }
    var name: String { root.map { FileManager.default.displayName(atPath: $0.path) } ?? "Choose folder" }

    func refreshDrives() {
        volumes = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? [])
            .filter { $0.deletingLastPathComponent().path == "/Volumes" }
    }
    func start() {
        refreshDrives()
        #if TESTING
        runTests(self)
        #else
        if let path = UserDefaults.standard.string(forKey: "folder") {
            open(URL(fileURLWithPath: path, isDirectory: true))
        } else if let drive = volumes.first(where: { $0.lastPathComponent == "Untitled" }) {
            open(drive)
        } else if FileManager.default.fileExists(atPath: "/Volumes/Untitled") {
            open(URL(fileURLWithPath: "/Volumes/Untitled", isDirectory: true))
        }
        #endif
    }
    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.prompt = "View photos"
        panel.directoryURL = root ?? URL(fileURLWithPath: "/Volumes")
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }
    func open(_ folder: URL) {
        scanTask?.cancel()
        imageTask?.cancel()
        let keep = root == folder ? current : nil
        root = folder
        busy = true
        message = nil
        skipped = 0
        files = []
        index = 0
        photo = nil
        failed = false
        grid = false
        small = Images(540, megabytes: 96, workers: 3)
        large = Images(5120, megabytes: 240, workers: 2)
        let job = Task.detached(priority: .userInitiated) { Scan.read(folder) }
        scanTask = Task {
            let result = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
            guard !Task.isCancelled else { return }
            busy = false
            skipped = result.skipped
            message = result.error
            files = result.files
            if !files.isEmpty {
                #if !TESTING
                UserDefaults.standard.set(folder.path, forKey: "folder")
                #endif
                FileHandle.standardOutput.write(Data("Still scanned \(files.count) photos, skipped \(skipped) items.\n".utf8))
                select(keep.flatMap { files.firstIndex(of: $0) } ?? 0)
            }
        }
    }
    func select(_ position: Int) {
        guard files.indices.contains(position) else { return }
        imageTask?.cancel()
        zoom = 1
        offset = .zero
        index = position
        let file = files[position]
        failed = false
        photo = large.cached(file)
        let neighbors = [position+1, position-1].filter(files.indices.contains).map { files[$0] }
        imageTask = Task { [large] in
            let loaded = await large.load(file)
            guard !Task.isCancelled else { return }
            photo = loaded
            failed = loaded == nil
            if loaded != nil && position == 0 {
                FileHandle.standardOutput.write(Data("First photo ready.\n".utf8))
            }
            for nearby in neighbors {
                if Task.isCancelled { return }
                _ = await large.load(nearby, background: true)
            }
        }
    }
    func step(_ delta: Int) {
        if !files.isEmpty { select((index + delta + files.count) % files.count) }
    }
    func setZoom(_ z: CGFloat) {
        guard current != nil else { return }
        grid = false
        zoom = max(1, min(z, 8))
        offset = .zero
    }
    func toggleGrid() {
        if current != nil { grid.toggle() }
    }
    func reveal() {
        if let current { NSWorkspace.shared.activateFileViewerSelecting([current]) }
    }
}
