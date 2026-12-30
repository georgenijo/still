import AVFoundation
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum Order: String, CaseIterable, Sendable {
    case name = "Name", newest = "Newest First", oldest = "Oldest First"

    func sorted(_ items: [Item]) -> [Item] {
        func named(_ a: Item, _ b: Item) -> Bool { a.key == b.key ? a.path < b.path : a.key < b.key }
        switch self {
        case .name: return items.sorted(by: named)
        case .newest: return items.sorted { $0.date == $1.date ? named($0, $1) : $0.date > $1.date }
        case .oldest: return items.sorted { $0.date == $1.date ? named($0, $1) : $0.date < $1.date }
        }
    }
}

struct Item: Sendable, Equatable {
    let path: String
    let key: String
    let date: Double
    let size: Int
    let isVideo: Bool

    var id: String { "\(path)|\(date)|\(size)" }
    var url: URL { URL(fileURLWithPath: path, isDirectory: false) }
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }

    static let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .isVolumeKey,
                                            .fileSizeKey, .contentModificationDateKey]

    init(path: String, root: String, values: URLResourceValues) {
        self.path = path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        key = Item.sortKey(path.hasPrefix(prefix) ? path.dropFirst(prefix.count) : path[...])
        date = values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
        size = values.fileSize ?? 0
        isVideo = Scan.isVideo((path as NSString).pathExtension)
    }
    init?(file: String, root: String) {
        guard let values = try? URL(fileURLWithPath: file).resourceValues(forKeys: Item.keys), values.isRegularFile == true else { return nil }
        self.init(path: file, root: root, values: values)
    }

    /// Text that sorts naturally ("2" before "10") with a plain comparison. Far cheaper than comparing localized names.
    static func sortKey(_ text: Substring) -> String {
        let plain = text.utf8.allSatisfy { $0 < 128 } ? text
            : text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)[...]
        var out = [UInt8]()
        out.reserveCapacity(plain.utf8.count + 8)
        var digits = [UInt8]()
        func flush() {
            if digits.isEmpty { return }
            let value = digits.drop { $0 == 48 }
            out.append(48)
            out.append(UInt8(min(value.count, 100) + 1))
            out.append(contentsOf: value)
            digits.removeAll(keepingCapacity: true)
        }
        for byte in plain.utf8 {
            if (48...57).contains(byte) { digits.append(byte); continue }
            flush()
            out.append(byte == 47 ? 1 : (65...90).contains(byte) ? byte + 32 : byte)
        }
        flush()
        return String(decoding: out, as: UTF8.self)
    }
}

struct Scan: Sendable {
    var items = [Item]()
    var skipped = 0
    var error: String?
    var done = false

    /// Reports sorted partial results while a slow drive is still being read, then the full list.
    static func read(_ root: URL, order: Order, report: (Scan) -> Void) {
        var scan = Scan()
        let fm = FileManager.default
        func fail(_ text: String) { scan.error = text; scan.done = true; report(scan) }
        guard fm.isReadableFile(atPath: root.path) else {
            return fail(fm.fileExists(atPath: root.path)
                ? "Allow Still to read this folder, or choose another one."
                : "Reconnect the drive or choose another folder.")
        }
        guard let found = fm.enumerator(at: root, includingPropertiesForKeys: Array(Item.keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in
                scan.skipped += 1
                return true
            }) else { return fail("This folder couldn’t be opened.") }
        var wait = 0.15
        var due = Date.timeIntervalSinceReferenceDate + wait
        for case let url as URL in found {
            if Task.isCancelled { return }
            guard let values = try? url.resourceValues(forKeys: Item.keys) else { scan.skipped += 1; continue }
            if values.isSymbolicLink == true || values.isVolume == true {
                if values.isDirectory == true { found.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true, isMedia(url.pathExtension) else { continue }
            scan.items.append(Item(path: url.path, root: root.path, values: values))
            if Date.timeIntervalSinceReferenceDate > due {
                var part = scan
                part.items = order.sorted(hidingLive(scan.items))
                report(part)
                wait *= 2
                due = Date.timeIntervalSinceReferenceDate + wait
            }
        }
        if Task.isCancelled { return }
        scan.items = order.sorted(hidingLive(scan.items))
        scan.done = true
        report(scan)
    }

    /// Leaves out types ImageIO can't open, such as SVG.
    private static let readable = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
    // NSCache does its own locking.
    nonisolated(unsafe) private static let known = NSCache<NSString, NSNumber>()
    static func isImage(_ ext: String) -> Bool {
        if ext.isEmpty { return false }
        if let hit = known.object(forKey: ext as NSString) { return hit.boolValue }
        let type = UTType(filenameExtension: ext)
        let image = type?.conforms(to: .image) == true && (readable.contains(type!.identifier) || type!.conforms(to: .rawImage))
        known.setObject(image as NSNumber, forKey: ext as NSString)
        return image
    }

    nonisolated(unsafe) private static let films = NSCache<NSString, NSNumber>()
    private static let playable = Set(AVURLAsset.audiovisualTypes().map(\.rawValue))
    static func isVideo(_ ext: String) -> Bool {
        // Far more ".ts" files are source code than video.
        if ext.isEmpty || ext.lowercased() == "ts" { return false }
        if let hit = films.object(forKey: ext as NSString) { return hit.boolValue }
        let type = UTType(filenameExtension: ext), video = type?.conforms(to: .movie) == true && playable.contains(type!.identifier)
        films.setObject(video as NSNumber, forKey: ext as NSString)
        return video
    }
    static func isMedia(_ ext: String) -> Bool { isImage(ext) || isVideo(ext) }

    static func stream(_ root: URL, order: Order) -> AsyncStream<Scan> {
        AsyncStream { out in
            let job = Task.detached(priority: .userInitiated) {
                read(root, order: order) { out.yield($0) }
                out.finish()
            }
            out.onTermination = { _ in job.cancel() }
        }
    }
}

@MainActor
final class Library: ObservableObject {
    @Published var root: URL?
    /// Every photo in the folder. `files` is the part the filter lets through.
    private(set) var all = [Item]()
    @Published private(set) var files = [Item]()
    @Published private(set) var filter = Filter.all
    /// Text to find in names, or nil when not searching.
    @Published private(set) var find: String?
    private var beforeFind: String?
    /// Asks the search field to take the keyboard again.
    @Published var findAgain = 0
    /// Changes with every mark, so views can redraw badges.
    @Published private(set) var markVersion = 0
    private(set) var picks = 0
    private(set) var rejects = 0
    let marks = MarkStore.standard()

    // Slideshow, see Play.swift.
    @Published var playing = false
    @Published var paused = false
    /// Seconds each photo stays up.
    @Published var pace = 5.0
    var playTask: Task<Void, Never>?
    var activity: NSObjectProtocol?
    @Published private(set) var recents = [String]()

    /// The video playing on screen and the item it belongs to, see Video.swift.
    @Published var watching: AVPlayer?
    var watched: String?

    // Editing, see Editing.swift.
    let edits = EditStore.standard()
    /// Changes with every edit, so views can redraw.
    @Published var editVersion = 0
    @Published var editing = false
    /// The crop being chosen, or nil when not cropping.
    @Published var draft: CGRect?
    @Published var draftTilt: Float = 0
    @Published var shape = Shape.free
    /// Shows the photo without its adjustments while true.
    @Published var peeking = false
    var sliding = false
    var slideSaved = false
    var copiedEdits: Edits?
    let finishedThumbs = { let cache = NSCache<NSString, CGImage>(); cache.totalCostLimit = 128 << 20; return cache }()
    @Published private(set) var index = 0
    /// Grid selection, as positions in `files`.
    @Published private(set) var selected = IndexSet()
    @Published var grid = false
    @Published var info = false
    /// While true, `selected` holds the photos side by side and `index` the one keys act on.
    @Published private(set) var comparing = false
    @Published private(set) var tiles = [String: Photo]()
    @Published private(set) var unreadable = Set<String>()
    private(set) var link = Link()
    private var cameFromGrid = false
    @Published var zoom: CGFloat = 1
    @Published var busy = false
    @Published var message: String?
    @Published var skipped = 0
    @Published private(set) var photo: Photo?
    @Published private(set) var failed = false
    @Published var volumes = [URL]()
    @Published var cellWidth = 220.0
    @Published var order = Order.name
    @Published var toast: Toast?

    /// Changes whenever `files` does, so views can tell without comparing lists.
    private(set) var version = 0
    var columns = 1
    let thumbs = Loader.thumbnails()
    let photos = Loader.photos()

    private var scanTask: Task<Void, Never>?
    private var tickets = [Loader.Ticket?]()
    private var shown: String?
    /// Counts what the user does to move around, so a finished file action knows whether to leave them alone.
    private(set) var steps = 0
    private var anchor = 0
    // Changes made since the last scan began, which its results may not include.
    private var gone = Set<String>()
    private var fresh = [String: Item]()

    // Similar and blurry photos, see Similar.swift.
    @Published var analysis: Progress?
    var analysisTask: Task<Void, Never>?
    /// By item, for every photo looked at so far.
    var looks = [String: Look]()
    var unseen = Set<String>()
    var cameFrom: String?
    /// By path, so they last while photos are marked, moved and restored.
    private(set) var groups = [String: Int]()
    private(set) var sharpest = Set<String>()
    private(set) var blurry = Set<String>()
    /// Photos in every other group, to tell neighboring groups apart.
    private(set) var shaded = Set<String>()
    private(set) var groupCount = 0

    // File actions, see Files.swift.
    var pending: Task<Void, Never>?
    var undos = [Undo]()
    var toastTask: Task<Void, Never>?
    /// Stops the copy that is running, see Card.swift.
    var brake: Brake?
    /// The external drive the folder is on, if any.
    @Published private(set) var drive: URL?

    var current: Item? { files.indices.contains(index) ? files[index] : nil }
    var name: String { root.map { FileManager.default.displayName(atPath: $0.path) } ?? "Choose folder" }
    /// What a file action applies to.
    var targets: [Item] { grid ? selected.map { files[$0] } : current.map { [$0] } ?? [] }

    func refreshDrives() {
        volumes = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? [])
            .filter { $0.deletingLastPathComponent().path == "/Volumes" }
    }
    func start() {
        refreshDrives()
        #if TESTING
        runTests(self)
        #else
        order = UserDefaults.standard.string(forKey: "order").flatMap(Order.init) ?? .name
        recents = UserDefaults.standard.stringArray(forKey: "recent") ?? []
        let saved = UserDefaults.standard.double(forKey: "pace")
        if Library.paces.contains(saved) { pace = saved }
        if let path = UserDefaults.standard.string(forKey: "folder") {
            open(URL(fileURLWithPath: path, isDirectory: true), at: UserDefaults.standard.string(forKey: "photo"))
        } else if let drive = volumes.first(where: { $0.lastPathComponent == "Untitled" }) {
            open(drive)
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
    /// Remembers the photo on screen for next time.
    func savePlace() {
        #if !TESTING
        UserDefaults.standard.set(current?.path, forKey: "photo")
        #endif
    }
    func setPace(_ new: Double) {
        pace = new
        #if !TESTING
        UserDefaults.standard.set(new, forKey: "pace")
        #endif
    }
    func setRecents(_ list: [String]) {
        recents = list
        #if !TESTING
        UserDefaults.standard.set(list, forKey: "recent")
        #endif
    }
    /// `at` is a photo to start on, used unless the user has moved by the time it is found.
    func open(_ picked: URL, at start: String? = nil) {
        scanTask?.cancel()
        let path = (try? picked.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath ?? picked.path
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let rescan = root?.path == path && !all.isEmpty
        busy = true
        gone = []
        fresh = [:]
        if !rescan {
            root = folder
            drive = (try? folder.resourceValues(forKeys: [.volumeURLKey]))?.volume.flatMap { $0.path.hasPrefix("/Volumes/") ? $0 : nil }
            message = nil
            skipped = 0
            grid = false
            comparing = false
            steps += 1
            filter = .all
            find = nil
            stopAnalysis()
            groups = [:]
            sharpest = []
            blurry = []
            replace([], showing: nil)
            stopPlaying()
        }
        let began = steps
        var start = rescan ? nil : start
        #if !TESTING
        Task.detached(priority: .background) { DiskCache.standard.prune(limit: 1 << 30) }
        #endif
        scanTask = Task {
            for await scan in Scan.stream(folder, order: order) {
                if Task.isCancelled { return }
                if rescan && !scan.done { continue }
                var list = gone.isEmpty ? scan.items : scan.items.filter { !gone.contains($0.path) }
                if !fresh.isEmpty && scan.error == nil {
                    list = order.sorted(list.filter { fresh[$0.path] == nil } + fresh.values)
                }
                if scan.done {
                    busy = false
                    skipped = scan.skipped
                    message = scan.error
                    list = order.sorted(list)
                    #if !TESTING
                    if !list.isEmpty { UserDefaults.standard.set(folder.path, forKey: "folder") }
                    #endif
                    if !list.isEmpty { setRecents(Library.remembering(folder.path, in: recents)) }
                }
                // The photo on screen stays put as more arrive. Delete must never hit one that just slid in.
                if steps != began { start = nil }
                if let first = start, list.contains(where: { $0.path == first }) {
                    replace(list, showing: first)
                    start = nil
                } else { replace(list, showing: current?.path, selecting: chosen) }
            }
        }
    }
    /// Lets go of the folder and everything being read from it.
    func close() {
        scanTask?.cancel()
        stopAnalysis()
        stopPlaying()
        cancelLoads()
        steps += 1
        root = nil
        drive = nil
        busy = false
        message = nil
        skipped = 0
        grid = false
        comparing = false
        filter = .all
        find = nil
        groups = [:]
        sharpest = []
        blurry = []
        replace([], showing: nil)
    }
    func sort(by new: Order) {
        order = new
        #if !TESTING
        UserDefaults.standard.set(new.rawValue, forKey: "order")
        #endif
        replace(new.sorted(all), showing: current?.path, selecting: chosen)
    }
    func show(_ new: Filter) {
        guard new != filter else { return }
        // If the current photo is hidden, land on the next one that isn't.
        let place = current.flatMap { item in all.firstIndex { $0.path == item.path } } ?? 0
        filter = new
        let near = all.prefix(place).count(where: passes)
        steps += 1
        cameFrom = current?.path ?? cameFrom
        stopAnalysis()
        replace(all, showing: current?.path, near: near, selecting: grid ? chosen : [])
        if new.searches { analyze() }
    }
    /// Narrows the list to photos whose name or subfolder contains the text. Nil ends the search.
    func search(_ text: String?) {
        guard text != find else { return }
        if find == nil { beforeFind = current?.path }
        let was = current?.path ?? beforeFind
        find = text
        steps += 1
        replace(all, showing: was, near: 0, selecting: grid ? chosen : [])
    }
    private func matches(_ item: Item) -> Bool {
        guard let find, !find.isEmpty else { return true }
        let shown = item.path.dropFirst(root.map { $0.path.count } ?? 0)
        return shown.range(of: find, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
    func passes(_ item: Item) -> Bool { matches(item) && suits(item) }
    private func suits(_ item: Item) -> Bool {
        switch filter {
        case .all: return true
        case .similar: return groups[item.path] != nil
        case .blurry: return blurry.contains(item.path)
        default: return filter.shows(marks[item])
        }
    }
    /// The photos the filter lets through, with similar ones side by side.
    private func filtered(_ list: [Item]) -> [Item] {
        shaded = []
        groupCount = 0
        guard filter == .similar else { return filter == .all && find?.isEmpty != false ? list : list.filter(passes) }
        var order = [Int](), sets = [Int: [Item]]()
        for item in list {
            guard let group = groups[item.path], matches(item) else { continue }
            if sets[group] == nil { order.append(group) }
            sets[group, default: []].append(item)
        }
        // One left on its own no longer has anything to be similar to.
        let kept = order.compactMap { sets[$0] }.filter { $0.count > 1 }
        groupCount = kept.count
        for (n, items) in kept.enumerated() where n % 2 == 1 { shaded.formUnion(items.map(\.path)) }
        return kept.flatMap { $0 }
    }
    private func stopAnalysis() {
        analysisTask?.cancel()
        analysisTask = nil
        analysis = nil
    }
    func settle(groups: [String: Int], sharpest: Set<String>, blurry: Set<String>, showing path: String?) {
        analysis = nil
        analysisTask = nil
        self.groups = groups
        self.sharpest = sharpest
        self.blurry = blurry
        steps += 1
        replace(all, showing: path)
        if !files.isEmpty && !grid { toggleGrid() }
    }
    func refreshMarks() {
        steps += 1
        markVersion += 1
        if filter == .all { countMarks() } else {
            // Marked photos may leave the list, so land where the current one was.
            let near = files.prefix(index).count { filter.shows(marks[$0]) }
            replace(all, showing: current?.path, near: near, selecting: chosen)
        }
    }
    private func countMarks() {
        picks = 0
        rejects = 0
        if marks.entries.isEmpty { return }
        for item in all {
            switch marks[item] {
            case .pick: picks += 1
            case .reject: rejects += 1
            case nil: break
            }
        }
    }

    // MARK: The list

    /// Shows `path` if it is still in the list, and otherwise whatever is at `near`.
    private func replace(_ list: [Item], showing path: String?, near: Int? = nil, selecting: Set<String> = []) {
        all = list
        countMarks()
        files = filtered(list)
        version += 1
        index = path.flatMap { path in files.firstIndex { $0.path == path } } ?? max(0, min(near ?? index, files.count - 1))
        selected = selecting.isEmpty ? [] : IndexSet(files.indices.filter { selecting.contains(files[$0].path) })
        if selected.isEmpty && !files.isEmpty { selected = [index] }
        if let first = selected.first, !selected.contains(index) { index = selected.integerGreaterThan(index) ?? first }
        anchor = index
        if list.isEmpty { grid = false }
        if comparing && selected.count < 2 { comparing = false }
        show()
    }
    private var chosen: Set<String> { Set(selected.map { files[$0].path }) }

    func drop(_ list: [String]) {
        let paths = Set(list)
        gone.formUnion(paths)
        paths.forEach { fresh[$0] = nil }
        guard all.contains(where: { paths.contains($0.path) }) else { return }
        let before = files.prefix(index).reduce(0) { $0 + (paths.contains($1.path) ? 0 : 1) }
        replace(all.filter { !paths.contains($0.path) }, showing: current?.path, near: before, selecting: chosen.subtracting(paths))
    }
    private func items(_ paths: [String]) -> [Item] {
        guard let root else { return [] }
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return Set(paths).filter { $0.hasPrefix(prefix) && Scan.isMedia(($0 as NSString).pathExtension) }
            .compactMap { Item(file: $0, root: root.path) }
    }
    /// Adds files that belong to the open folder. Leaves the user where they are unless asked to focus.
    func insert(_ paths: [String], focus: Bool) {
        let have = Set(all.map(\.path))
        let found = items(paths).filter { !have.contains($0.path) }, shown = Set(Scan.hidingLive(all + found).map(\.path))
        let new = found.filter { shown.contains($0.path) }
        gone.subtract(paths)
        for item in new { fresh[item.path] = item }
        guard !new.isEmpty else { return }
        let list = order.sorted(all + new), added = Set(new.map(\.path))
        let first = focus ? list.first { added.contains($0.path) && passes($0) }?.path : nil
        replace(list, showing: first ?? current?.path, selecting: first == nil ? chosen : comparing && chosen.count + added.count <= Library.mostCompared ? chosen.union(added) : added)
    }
    /// Follows renamed files, keeping the same photos shown and selected.
    func relocate(_ moves: [Move]) {
        let names = Dictionary(moves.map { ($0.from, $0.to) }, uniquingKeysWith: { $1 })
        let found = items(moves.map(\.to)), new = Scan.hidingLive(found), arrived = Set(new.map(\.path))
        gone.formUnion(names.keys)
        gone.subtract(arrived)
        names.keys.forEach { fresh[$0] = nil }
        for item in new { fresh[item.path] = item }
        for (old, new) in names {
            if let group = groups.removeValue(forKey: old) { groups[new] = group }
            if sharpest.remove(old) != nil { sharpest.insert(new) }
            if blurry.remove(old) != nil { blurry.insert(new) }
        }
        guard !new.isEmpty else { return }
        let shown = current.map { names[$0.path] ?? $0.path }, keep = Set(chosen.map { names[$0] ?? $0 })
        let list = order.sorted(all.filter { names[$0.path] == nil && !arrived.contains($0.path) } + new)
        replace(list, showing: shown, selecting: keep)
    }

    // MARK: Moving around

    /// Displays the current photo, keeping zoom if it is already on screen.
    private func show(direction: Int = 1) {
        if comparing { draft = nil; stopWatching(); return showTiles() }
        if !tiles.isEmpty { tiles = [:] }
        if watched != current?.id { stopWatching() }
        guard let item = current else {
            shown = nil; photo = nil; failed = false; zoom = 1
            photos.pin([])
            cancelLoads()
            return
        }
        if shown == item.id && photo?.preview == false { return }
        if shown != item.id { zoom = 1; draft = nil; if peeking { peeking = false } }
        shown = item.id
        failed = false
        let old = tickets
        tickets = []
        let around = (files.count > 1 ? [direction, 2 * direction, -direction] : [])
            .map { files[((index + $0) % files.count + files.count) % files.count] }.filter { $0 != item }
        photos.pin([item] + around)
        photo = photos.cached(item) ?? thumbs.cached(item)
        if photo == nil {
            thumbs.glance(item) { [weak self] rough in
                guard let self, shown == item.id, !failed, photo == nil || photo?.preview == true else { return }
                photo = rough
            }
        }
        tickets.append(photos.load(item) { [weak self] full in
            guard let self, shown == item.id else { return }
            if let full { photo = full } else { photo = nil; failed = true }
            // Huge photos keep one neighbor, to limit memory.
            if let full, full.isHuge { photos.pin([item] + around.prefix(1)) }
        })
        // Started together. Waiting for the current photo first made HEIC slower, not faster.
        for near in around { tickets.append(photos.load(near, urgent: false)) }
        // Cancelled last, so work that is still wanted carries over.
        old.forEach(photos.cancel)
    }
    /// Loads every photo being compared.
    private func showTiles() {
        let items = compared, ids = Set(items.map(\.id))
        if !Set(tiles.keys).isSubset(of: ids) { tiles = tiles.filter { ids.contains($0.key) } }
        unreadable.formIntersection(ids)
        shown = nil
        failed = false
        let old = tickets
        tickets = []
        photos.pin(items.filter { tiles[$0.id].map { !$0.isHuge } ?? true })
        for item in items where tiles[item.id]?.preview != false && !unreadable.contains(item.id) {
            if tiles[item.id] == nil { tiles[item.id] = photos.cached(item)?.lighter ?? thumbs.cached(item) }
            if tiles[item.id]?.preview == false { continue }
            if tiles[item.id] == nil {
                thumbs.glance(item) { [weak self] rough in
                    guard let self, comparing, compared.contains(item), tiles[item.id] == nil, !unreadable.contains(item.id) else { return }
                    tiles[item.id] = rough
                    if item == current { photo = rough }
                }
            }
            tickets.append(photos.load(item) { [weak self] full in
                guard let self, comparing, compared.contains(item) else { return }
                if let full { tiles[item.id] = full.lighter } else { tiles[item.id] = nil; unreadable.insert(item.id) }
                // Several huge photos at full size would fill memory.
                if full?.isHuge == true { photos.pin(compared.filter { self.tiles[$0.id]?.isHuge != true }) }
                if item == current { photo = tiles[item.id] }
            })
        }
        photo = current.flatMap { tiles[$0.id] }
        old.forEach(photos.cancel)
    }
    func beginComparing(_ set: IndexSet) {
        steps += 1
        cameFromGrid = grid
        link = Link()
        tiles = [:]
        unreadable = []
        selected = set
        if !set.contains(index) { index = set.first! }
        anchor = index
        zoom = 1
        comparing = true
        grid = false
        show()
    }
    /// Back to the grid with the same selection, or to the single photo.
    func stopComparing(toGrid: Bool? = nil) {
        guard comparing else { return }
        steps += 1
        comparing = false
        if toGrid ?? cameFromGrid { grid = true } else { selected = [index] }
        anchor = index
        show()
    }
    func focus(_ item: Item) {
        if comparing, item != current, let place = selected.first(where: { files[$0] == item }) { select(place) }
    }
    private func cancelLoads() {
        tickets.forEach(photos.cancel)
        tickets = []
    }
    func retry() { shown = nil; show() }

    func select(_ position: Int) {
        guard files.indices.contains(position) else { return }
        steps += 1
        if comparing {
            if selected.contains(position) {
                index = position
                anchor = position
                photo = tiles[files[position].id]
                return
            }
            comparing = false
        }
        let back = position == index - 1 || (index == 0 && position == files.count - 1 && position > 1)
        index = position
        anchor = position
        selected = [position]
        show(direction: back ? -1 : 1)
    }
    func step(_ delta: Int) {
        if comparing {
            let places = Array(selected)
            guard let at = places.firstIndex(of: index) else { return }
            return select(places[((at + delta) % places.count + places.count) % places.count])
        }
        if !files.isEmpty { select(((index + delta) % files.count + files.count) % files.count) }
    }
    /// Arrow keys in the grid. Stops at the ends, and Shift extends the selection.
    func move(_ delta: Int, extend: Bool) {
        let to = index + delta
        guard files.indices.contains(to) else { return }
        if extend { self.extend(to: to) } else { select(to) }
    }
    func extend(to: Int) {
        steps += 1
        index = to
        selected = IndexSet(integersIn: min(anchor, to)...max(anchor, to))
    }
    /// Selection made with the mouse.
    func setSelection(_ new: IndexSet, focus: Int?) {
        steps += 1
        selected = new
        if let focus, files.indices.contains(focus) {
            index = focus
            anchor = focus
        }
    }
    func selectAll() {
        if grid { selected = IndexSet(files.indices) }
    }
    func openSelected() {
        grid = false
        select(index)
    }

    func setZoom(_ z: CGFloat) {
        guard current != nil, draft == nil else { return }
        if grid { openSelected() }
        zoom = max(1, min(z, 8))
    }
    func toggleGrid() {
        guard current != nil else { return }
        stopPlaying()
        stopWatching()
        draft = nil
        if comparing { stopComparing(toGrid: true) } else if grid { openSelected() } else { selected = [index]; anchor = index; grid = true }
    }
    func reveal(_ chosen: [Item]? = nil) {
        let items = chosen ?? targets
        if !items.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url)) }
    }
}
