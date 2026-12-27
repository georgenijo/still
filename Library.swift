import AppKit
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
            guard values.isRegularFile == true, isImage(url.pathExtension) else { continue }
            scan.items.append(Item(path: url.path, root: root.path, values: values))
            if Date.timeIntervalSinceReferenceDate > due {
                var part = scan
                part.items = order.sorted(scan.items)
                report(part)
                wait *= 2
                due = Date.timeIntervalSinceReferenceDate + wait
            }
        }
        if Task.isCancelled { return }
        scan.items = order.sorted(scan.items)
        scan.done = true
        report(scan)
    }

    // NSCache does its own locking.
    nonisolated(unsafe) private static let known = NSCache<NSString, NSNumber>()
    static func isImage(_ ext: String) -> Bool {
        if ext.isEmpty { return false }
        if let hit = known.object(forKey: ext as NSString) { return hit.boolValue }
        let image = UTType(filenameExtension: ext)?.conforms(to: .image) == true
        known.setObject(image as NSNumber, forKey: ext as NSString)
        return image
    }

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
    @Published private(set) var files = [Item]()
    @Published private(set) var index = 0
    /// Grid selection, as positions in `files`.
    @Published private(set) var selected = IndexSet()
    @Published var grid = false
    @Published var info = false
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
    private var roughTicket: Loader.Ticket?
    private var shown: String?
    private var touched = false
    private var anchor = 0
    private var gone = Set<String>()

    // File actions, see Files.swift.
    var pending: Task<Void, Never>?
    var undos = [Undo]()
    var toastTask: Task<Void, Never>?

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
        if let path = UserDefaults.standard.string(forKey: "folder") {
            open(URL(fileURLWithPath: path, isDirectory: true))
        } else if let drive = volumes.first(where: { $0.lastPathComponent == "Untitled" }) {
            open(drive)
        }
        Task.detached(priority: .background) { DiskCache.standard.prune(limit: 1 << 30) }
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
    func open(_ picked: URL) {
        scanTask?.cancel()
        let path = (try? picked.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath ?? picked.path
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let rescan = root?.path == path && !files.isEmpty
        busy = true
        gone = []
        if !rescan {
            root = folder
            message = nil
            skipped = 0
            grid = false
            touched = false
            replace([], focus: 0)
        }
        scanTask = Task {
            for await scan in Scan.stream(folder, order: order) {
                if Task.isCancelled { return }
                if rescan && !scan.done { continue }
                var list = gone.isEmpty ? scan.items : scan.items.filter { !gone.contains($0.path) }
                if scan.done {
                    busy = false
                    skipped = scan.skipped
                    message = scan.error
                    list = order.sorted(list)
                    #if !TESTING
                    if !list.isEmpty { UserDefaults.standard.set(folder.path, forKey: "folder") }
                    #endif
                }
                let keep = touched || rescan ? current?.path : nil
                let chosen = Set(selected.map { files[$0].path })
                replace(list, focus: keep.flatMap { path in list.firstIndex { $0.path == path } } ?? (rescan ? index : 0),
                        selecting: touched || rescan ? chosen : [])
            }
        }
    }
    func sort(by new: Order) {
        order = new
        #if !TESTING
        UserDefaults.standard.set(new.rawValue, forKey: "order")
        #endif
        let path = current?.path
        let chosen = Set(selected.map { files[$0].path })
        let list = new.sorted(files)
        replace(list, focus: list.firstIndex { $0.path == path } ?? 0, selecting: chosen)
    }

    // MARK: The list

    private func replace(_ list: [Item], focus: Int, selecting: Set<String> = []) {
        files = list
        version += 1
        index = max(0, min(focus, list.count - 1))
        anchor = index
        selected = selecting.isEmpty ? [] : IndexSet(list.indices.filter { selecting.contains(list[$0].path) })
        if selected.isEmpty && !list.isEmpty { selected = [index] }
        if list.isEmpty { grid = false }
        show()
    }
    func drop(_ items: [Item]) {
        let paths = Set(items.map(\.path))
        gone.formUnion(paths)
        guard files.contains(where: { paths.contains($0.path) }) else { return }
        let before = files.prefix(index).reduce(0) { $0 + (paths.contains($1.path) ? 0 : 1) }
        replace(files.filter { !paths.contains($0.path) }, focus: before)
    }
    /// Adds files that belong to the open folder, and moves to the first of them when asked.
    func insert(_ paths: [String], focus: Bool) {
        guard let root else { return }
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        gone.subtract(paths)
        let have = Set(files.map(\.path))
        let new = Set(paths).filter { $0.hasPrefix(prefix) && !have.contains($0) && Scan.isImage(($0 as NSString).pathExtension) }
            .compactMap { Item(file: $0, root: root.path) }
        guard !new.isEmpty else { return }
        let list = order.sorted(files + new)
        let added = Set(new.map(\.path))
        let old = current?.path
        let position = list.firstIndex { focus ? added.contains($0.path) : $0.path == old } ?? 0
        replace(list, focus: position, selecting: focus ? added : [])
    }

    // MARK: Moving around

    /// Displays the current photo, keeping zoom if it is already on screen.
    private func show(direction: Int = 1) {
        guard let item = current else {
            shown = nil; photo = nil; failed = false; zoom = 1
            photos.pin([])
            cancelLoads()
            return
        }
        if shown == item.id && photo?.preview == false { return }
        if shown != item.id { zoom = 1 }
        shown = item.id
        failed = false
        let old = tickets, oldRough = roughTicket
        tickets = []
        roughTicket = nil
        let around = files.count > 1 ? [direction, 2 * direction, -direction].map { files[((index + $0) % files.count + files.count) % files.count] } : []
        photos.pin([item] + around)
        photo = photos.cached(item) ?? thumbs.cached(item)
        if photo == nil {
            roughTicket = thumbs.load(item) { [weak self] rough in
                guard let self, shown == item.id, let rough, photo == nil || photo?.preview == true else { return }
                photo = rough
            }
        }
        tickets.append(photos.load(item) { [weak self] full in
            guard let self, shown == item.id else { return }
            if let full { photo = full } else { photo = nil; failed = true }
        })
        for near in around where near != item { tickets.append(photos.load(near, urgent: false)) }
        // Cancelled last, so work that is still wanted carries over.
        old.forEach(photos.cancel)
        thumbs.cancel(oldRough)
    }
    private func cancelLoads() {
        tickets.forEach(photos.cancel)
        tickets = []
        thumbs.cancel(roughTicket)
        roughTicket = nil
    }
    func retry() { shown = nil; show() }

    func select(_ position: Int) {
        guard files.indices.contains(position) else { return }
        touched = true
        let back = position == index - 1 || (index == 0 && position == files.count - 1 && position > 1)
        index = position
        anchor = position
        selected = [position]
        show(direction: back ? -1 : 1)
    }
    func step(_ delta: Int) {
        if !files.isEmpty { select(((index + delta) % files.count + files.count) % files.count) }
    }
    /// Arrow keys in the grid. Stops at the ends, and Shift extends the selection.
    func move(_ delta: Int, extend: Bool) {
        let to = index + delta
        guard files.indices.contains(to) else { return }
        if extend { self.extend(to: to) } else { select(to) }
    }
    func extend(to: Int) {
        touched = true
        index = to
        selected = IndexSet(integersIn: min(anchor, to)...max(anchor, to))
    }
    /// Selection made with the mouse.
    func setSelection(_ new: IndexSet, focus: Int?) {
        touched = true
        selected = new
        if let focus, files.indices.contains(focus) {
            index = focus
            if new.count <= 1 { anchor = focus }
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
        guard current != nil else { return }
        if grid { openSelected() }
        zoom = max(1, min(z, 8))
    }
    func toggleGrid() {
        guard current != nil else { return }
        if grid { openSelected() } else { selected = [index]; anchor = index; grid = true }
    }
    func reveal() {
        if !targets.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(targets.map(\.url)) }
    }
}
