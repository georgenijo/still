import AppKit
import ImageIO

struct Toast: Equatable {
    var text: String
    var undo = false
    var problem = false
    /// Offers to stop what is running.
    var stop = false
}

/// A finished action, as the moves that would reverse it.
struct Undo: Sendable {
    let verb: String
    var moves: [Move]
    /// Set when the action changed marks instead of files.
    var marks: [(path: String, entry: MarkStore.Entry?)]?
    var edits: [(path: String, entry: EditStore.Entry?)]?
}
struct Move: Sendable {
    let from: String
    let to: String
    /// The file as it was after the move, so undo can't pick up a different one.
    var stamp: Stamp?
}
struct Outcome: Sendable {
    var moves = [Move]()
    var failed = [(path: String, reason: String)]()

    /// Everything but the files that only came along, such as edit files and the clips of Live Photos.
    var photos: [Move] {
        func base(_ move: Move) -> String { (move.from as NSString).deletingPathExtension.lowercased() }
        let images = Set(moves.filter { Scan.isImage(($0.from as NSString).pathExtension) }.map(base))
        return moves.filter { move in
            let ext = (move.from as NSString).pathExtension
            return Scan.isImage(ext) || Scan.isVideo(ext) && !(ext.lowercased() == "mov" && images.contains(base(move)))
        }
    }
    var summary: String {
        let extra = moves.count - photos.count
        return photoCount(photos.map(\.from)) + (extra == 0 ? "" : extra == 1 ? " and 1 matching file" : " and \(extra.formatted()) matching files")
    }
}
struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct Stamp: Sendable, Equatable {
    let device: Int32, inode: UInt64, size: Int64, seconds: Int, nanoseconds: Int
    let locked: Bool

    init?(_ path: String) {
        var s = stat()
        guard lstat(path, &s) == 0 else { return nil }
        device = s.st_dev
        inode = s.st_ino
        size = s.st_size
        seconds = s.st_mtimespec.tv_sec
        nanoseconds = s.st_mtimespec.tv_nsec
        locked = s.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0
    }
    func sameFile(_ other: Stamp) -> Bool { device == other.device && inode == other.inode }
    func sameContent(_ other: Stamp) -> Bool { size == other.size && seconds == other.seconds && nanoseconds == other.nanoseconds }
}

func photoCount(_ n: Int, videos: Int = 0) -> String {
    let photos = n - videos, clips = videos == 1 ? "1 video" : "\(videos.formatted()) videos"
    if videos > 0 && photos == 0 { return clips }
    return (photos == 1 ? "1 photo" : "\(photos.formatted()) photos") + (videos > 0 ? " and \(clips)" : "")
}
func photoCount(_ paths: [String]) -> String { photoCount(paths.count, videos: paths.count { Scan.isVideo(($0 as NSString).pathExtension) }) }
func photoCount(_ items: [Item]) -> String { photoCount(items.count, videos: items.count(where: \.isVideo)) }

/// Nothing here replaces a file someone else made. An original is removed only once its copy is safely on the other drive.
enum FileWork {
    private static func name(_ path: String) -> String { (path as NSString).lastPathComponent }
    private static func folder(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
    private static func failure(_ path: String) -> Problem {
        Problem(errno == EEXIST ? "A file named “\(name(path))” already exists" : "“\(name(path))”: \(String(cString: strerror(errno)))")
    }
    static func canonical(_ path: String) -> String {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath ?? path
    }

    // MARK: One file

    static func trash(_ path: String) throws -> String {
        var result: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
        return result?.path ?? ""
    }

    /// Moves a file, failing if anything already has the new name.
    static func move(_ from: String, to: String) throws {
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return }
        switch errno {
        case EXDEV: try transfer(from, to: to)
        case ENOTSUP, EINVAL, ENOSYS: try reserve(from, to: to)
        default: throw failure(errno == EEXIST ? to : from)
        }
    }
    /// For drives without an exclusive rename, such as exFAT: claim the name first, then rename over our own placeholder.
    private static func reserve(_ from: String, to: String) throws {
        guard let source = Stamp(from) else { throw failure(from) }
        // Changing only capitals finds the same file under the new name.
        if let there = Stamp(to), there.sameFile(source), name(from).lowercased() == name(to).lowercased(), folder(from) == folder(to) {
            guard Darwin.rename(from, to) == 0 else { throw failure(from) }
            return
        }
        let claim = Darwin.open(to, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard claim >= 0 else { throw failure(to) }
        close(claim)
        guard Darwin.rename(from, to) == 0 else {
            let error = failure(from)
            if Stamp(to)?.size == 0 { unlink(to) }
            throw error
        }
    }
    /// Moves to another drive.
    private static func transfer(_ from: String, to: String) throws {
        guard let before = Stamp(from) else { throw failure(from) }
        if before.locked { throw Problem("“\(name(from))” is locked") }
        guard access(folder(from), W_OK) == 0 else { throw Problem("“\(name(from))” can’t be removed from its drive. Copy it instead.") }
        try copy(from, to: to)
        guard let after = Stamp(from), after == before, unlink(from) == 0 else {
            unlink(to)
            throw Problem("“\(name(from))” couldn’t be removed from its drive, so it was left where it was")
        }
    }
    /// Copies under a hidden temporary name, so an interrupted copy never looks like a finished photo.
    static func copy(_ from: String, to: String) throws {
        let temporary = (folder(to) as NSString).appendingPathComponent(".still-\(UUID().uuidString).partial")
        defer { chflags(temporary, 0); unlink(temporary) }
        do { try FileManager.default.copyItem(atPath: from, toPath: temporary) }
        catch { throw Problem("“\(name(from))”: \(error.localizedDescription)") }
        chflags(temporary, 0)
        try flush(temporary)
        guard let source = Stamp(from), let made = Stamp(temporary), source.size == made.size else {
            throw Problem("“\(name(from))” didn’t copy completely")
        }
        try move(temporary, to: to)
        try? flush(folder(to))
    }
    private static func flush(_ path: String) throws {
        let file = Darwin.open(path, O_RDONLY)
        guard file >= 0 else { throw failure(path) }
        defer { close(file) }
        if fcntl(file, F_FULLFSYNC) == -1 && fsync(file) == -1 { throw failure(path) }
    }

    // MARK: Photos with the files that belong to them

    private struct Unit { var photos: [String]; var extras: [String] = []; var all: [String] { photos + extras } }

    /// Groups photos that share a name and adds their edit files and Live Photo videos.
    /// A shared extra stays put if another photo that uses it isn't part of the action.
    private static func units(_ paths: [String], wholeName: Bool = false) -> [Unit] {
        var listings = [String: [String: [String]]]()
        func base(_ file: String) -> String { (file as NSString).deletingPathExtension.lowercased() }
        func neighbors(_ dir: String) -> [String: [String]] {
            if let hit = listings[dir] { return hit }
            let made = Dictionary(grouping: (try? FileManager.default.contentsOfDirectory(atPath: dir))?.filter { !$0.hasPrefix(".") } ?? [], by: base)
            listings[dir] = made
            return made
        }
        var order = [String](), groups = [String: Unit]()
        for path in paths {
            let key = folder(path) + "/" + base(name(path))
            if groups[key] == nil { order.append(key); groups[key] = Unit(photos: []) }
            groups[key]!.photos.append(path)
        }
        return order.map { key in
            var unit = groups[key]!
            let dir = folder(unit.photos[0]), near = neighbors(dir), mates = near[base(name(unit.photos[0]))] ?? []
            func full(_ file: String) -> String { (dir as NSString).appendingPathComponent(file) }
            let others = mates.map(full).filter { Scan.isImage(($0 as NSString).pathExtension) && !unit.photos.contains($0) }
            if wholeName { unit.photos += others }
            if wholeName || others.isEmpty {
                for file in mates {
                    let ext = (file as NSString).pathExtension.lowercased()
                    if ["xmp", "aae"].contains(ext) || (ext == "mov" && !unit.photos.contains(full(file)) && unit.photos.contains(where: isLive)) { unit.extras.append(full(file)) }
                }
            }
            // Edit files named after the whole file, as darktable writes them.
            for photo in unit.photos {
                unit.extras += (near[name(photo).lowercased()] ?? []).filter { ($0 as NSString).pathExtension.lowercased() == "xmp" }.map(full)
            }
            return unit
        }
    }
    /// Apple marks the still half of a Live Photo with an identifier. Other videos that share a name are left alone.
    private static func isLive(_ path: String) -> Bool {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let apple = props[kCGImagePropertyMakerAppleDictionary] as? [String: Any] else { return false }
        return apple["17"] != nil
    }

    static func trash(_ paths: [String]) -> Outcome {
        var out = Outcome()
        for unit in units(paths) {
            var whole = true
            for path in unit.photos + unit.extras {
                if !whole && unit.extras.contains(path) { continue }
                do {
                    let to = try trash(path)
                    out.moves.append(Move(from: path, to: to, stamp: Stamp(to)))
                } catch {
                    whole = false
                    out.failed.append((path, error.localizedDescription))
                }
            }
        }
        return out
    }

    /// Moves or copies each unit under one shared name. If part of it fails, the rest goes back.
    private static func place(_ units: [Unit], copying: Bool = false, _ target: (Unit) throws -> (String) -> String) -> Outcome {
        var out = Outcome()
        for unit in units {
            var done = [Move]()
            do {
                let to = try target(unit)
                for path in unit.all {
                    let new = to(path)
                    if copying { try copy(path, to: new) } else { try move(path, to: new) }
                    done.append(Move(from: path, to: new, stamp: Stamp(new)))
                }
                out.moves += done
            } catch {
                for step in done.reversed() {
                    if copying { unlink(step.to) }
                    else if (try? move(step.to, to: step.from)) == nil { out.moves.append(step) }
                }
                out.failed += unit.photos.map { ($0, error.localizedDescription) }
            }
        }
        return out
    }
    /// The path with its shared base name replaced, keeping ".jpg", ".jpg.xmp" and so on.
    private static func renamed(_ path: String, _ old: String, _ new: String, in dir: String) -> String {
        (dir as NSString).appendingPathComponent(new + name(path).dropFirst(old.count))
    }
    static func send(_ paths: [String], to dir: String, copying: Bool) -> Outcome {
        place(units(paths), copying: copying) { unit in
            let old = (name(unit.photos[0]) as NSString).deletingPathExtension
            var new = old, n = 2
            while unit.all.contains(where: { Stamp(renamed($0, old, new, in: dir)) != nil }) { new = "\(old) \(n)"; n += 1 }
            return { [new] in renamed($0, old, new, in: dir) }
        }
    }
    /// Copies into `root`, or a folder per day inside it. Returns what was copied and how many photos were already there.
    static func keep(_ paths: [String], in root: String, byDay: Bool, brake: Brake, tick: @Sendable (Int) -> Void) -> (Outcome, had: Int) {
        var out = Outcome(), had = 0, seen = 0, todo = [(Unit, [(from: String, to: String)])](), claimed = Set<String>()
        // Settle every name first, so the space needed is known before anything is written.
        for unit in units(paths) {
            if brake.on { return (out, had) }
            let dir = byDay ? (root as NSString).appendingPathComponent(day(unit.photos[0])) : root
            let old = (name(unit.photos[0]) as NSString).deletingPathExtension
            var new = old, n = 2, left = [(from: String, to: String)]()
            while true {
                let pairs = unit.all.map { (from: $0, to: renamed($0, old, new, in: dir)) }
                left = pairs.filter { Stamp($0.to) == nil }
                if pairs.allSatisfy({ pair in !claimed.contains(pair.to.lowercased()) && (left.contains { $0.to == pair.to } || same(pair.from, pair.to)) }) {
                    claimed.formUnion(pairs.map { $0.to.lowercased() })
                    break
                }
                new = "\(old) \(n)"
                n += 1
            }
            had += unit.photos.count { photo in !left.contains { $0.from == photo } }
            if !left.isEmpty { todo.append((unit, left)) }
        }
        let bytes = todo.reduce(Int64(0)) { $0 + $1.1.reduce(Int64(0)) { $0 + (Stamp($1.from)?.size ?? 0) } }
        if let free = room(root), bytes > free {
            func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
            out.failed = [(root, "Not enough space. This needs \(size(bytes)) and \(size(free)) is free.")]
            return (out, had)
        }
        for (at, (unit, files)) in todo.enumerated() {
            if brake.on { break }
            var done = [Move]()
            do {
                try FileManager.default.createDirectory(atPath: folder(files[0].to), withIntermediateDirectories: true)
                for file in files {
                    try copy(file.from, to: file.to)
                    done.append(Move(from: file.from, to: file.to))
                }
                out.moves += done
            } catch {
                done.forEach { unlink($0.to) }
                out.failed += unit.photos.map { ($0, error.localizedDescription) }
                // With a drive gone, the rest would only fail one by one.
                if Stamp(root) == nil || Stamp(unit.photos[0]) == nil {
                    out.failed += todo[(at + 1)...].flatMap(\.0.photos).map { ($0, error.localizedDescription) }
                    break
                }
            }
            seen += unit.photos.count
            tick(had + seen)
        }
        return (out, had)
    }
    static func rename(_ path: String, to new: String) -> Outcome {
        place(units([path], wholeName: true)) { unit in
            let old = (name(path) as NSString).deletingPathExtension
            // Check every name first, so a clash can't leave the group half renamed.
            for file in unit.all {
                let to = renamed(file, old, new, in: folder(file))
                if let there = Stamp(to), let source = Stamp(file), !there.sameFile(source) { throw Problem("A file named “\(name(to))” already exists") }
            }
            return { renamed($0, old, new, in: folder($0)) }
        }
    }

    /// Puts files back. `lost` are those that can never be restored.
    static func restore(_ moves: [Move]) -> (Outcome, lost: Set<String>) {
        var out = Outcome(), lost = Set<String>()
        for step in moves.reversed() {
            do {
                guard let now = Stamp(step.to) else {
                    guard Stamp(folder(step.to)) != nil else { throw Problem("Reconnect the drive to undo this") }
                    lost.insert(step.to)
                    throw Problem("“\(name(step.from))” is no longer where it was moved")
                }
                if let was = step.stamp, !now.sameFile(was), !now.sameContent(was) {
                    lost.insert(step.to)
                    throw Problem("“\(name(step.from))” was replaced by another file, so it was left alone")
                }
                try move(step.to, to: step.from)
                out.moves.append(Move(from: step.to, to: step.from))
            } catch { out.failed.append((step.to, error.localizedDescription)) }
        }
        return (out, lost)
    }
}

extension Library {
    /// Runs file work off the main thread, one action at a time and in order.
    func perform<T: Sendable>(_ work: @escaping @Sendable () -> T, then finish: @escaping @MainActor (T) -> Void) {
        let previous = pending
        pending = Task {
            await previous?.value
            finish(await Task.detached(priority: .userInitiated, operation: work).value)
        }
    }

    func say(_ text: String, undo: Bool = false, problem: Bool = false, stay: Bool = false) {
        toastTask?.cancel()
        toast = Toast(text: text, undo: undo, problem: problem)
        if let window = NSApp.mainWindow {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        if stay { return }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(problem ? 9 : 5))
            if !Task.isCancelled { toast = nil }
        }
    }

    private func report(_ out: Outcome, _ done: String, undo: Bool) {
        if let first = out.failed.first {
            let more = out.failed.count > 1 ? " (\(out.failed.count.formatted()) files)" : ""
            say(first.reason + more, undo: undo && !out.moves.isEmpty, problem: true)
        } else {
            say(done, undo: undo)
        }
    }

    func trash(_ chosen: [Item]? = nil) {
        let items = chosen ?? targets
        guard !items.isEmpty else { return }
        let paths = items.map(\.path)
        // Leave the screen right away. Anything that fails comes back.
        drop(paths)
        let place = steps
        perform({
            let out = FileWork.trash(paths)
            let moved = Set(out.moves.map(\.from))
            for item in items where moved.contains(item.path) { DiskCache.standard.remove(item) }
            return out
        }) { [self] out in
            drop(out.moves.map(\.from))
            insert(out.failed.map(\.path), focus: steps == place)
            let back = out.moves.filter { !$0.to.isEmpty }
            if !back.isEmpty { undos.append(Undo(verb: "Trash", moves: back)) }
            report(out, "Moved \(out.summary) to the Trash", undo: !back.isEmpty)
        }
    }

    func undo() {
        let place = steps
        perform({}) { [self] _ in
            guard let last = undos.popLast() else { return }
            if let old = last.marks { return restoreMarks(old) }
            if let old = last.edits { return restoreEdits(old) }
            perform({ FileWork.restore(last.moves) }) { [self] out, lost in
                let undone = Set(out.moves.map(\.from))
                carry(out.moves)
                if last.verb == "Rename" { relocate(out.moves) }
                else {
                    drop(Array(undone))
                    insert(out.moves.map(\.to), focus: steps == place)
                }
                // Keep only what could still work later, so a lost file can't block earlier undos.
                let left = last.moves.filter { !undone.contains($0.to) && !lost.contains($0.to) }
                if !left.isEmpty { undos.append(Undo(verb: last.verb, moves: left)) }
                report(out, "Restored \(photoCount(out.moves.map(\.to).filter { Scan.isMedia(($0 as NSString).pathExtension) }))", undo: false)
            }
        }
    }

    func rename(_ item: Item, to text: String) {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = (item.name as NSString).pathExtension
        if !ext.isEmpty && name.lowercased().hasSuffix("." + ext.lowercased()) { name = String(name.dropLast(ext.count + 1)) }
        guard !name.isEmpty, name != (item.name as NSString).deletingPathExtension else { return }
        guard !name.contains("/"), !name.contains(":"), !name.hasPrefix(".") else {
            return say("Names can’t start with a period or contain / or :", problem: true)
        }
        let path = item.path, base = name
        perform({ FileWork.rename(path, to: base) }) { [self] out in
            carry(out.moves)
            relocate(out.moves)
            if !out.moves.isEmpty { undos.append(Undo(verb: "Rename", moves: out.moves)) }
            let extra = out.moves.count - 1
            report(out, "Renamed to \(base)" + (extra > 0 ? ", with \(extra) matching file\(extra == 1 ? "" : "s")" : ""), undo: true)
        }
    }
    func askRename(_ chosen: [Item]? = nil) {
        let items = chosen ?? targets
        guard items.count == 1, let item = items.first else { return }
        let alert = NSAlert()
        alert.messageText = "Rename photo"
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: (item.name as NSString).deletingPathExtension)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn { rename(item, to: field.stringValue) }
    }

    func send(_ chosen: [Item]? = nil, to picked: String, copy: Bool) {
        let folder = FileWork.canonical(picked)
        let paths = (chosen ?? targets).filter { copy || FileWork.canonical($0.folder) != folder }.map(\.path)
        guard !paths.isEmpty else { return say("Already in that folder") }
        let title = FileManager.default.displayName(atPath: folder)
        say("\(copy ? "Copying" : "Moving") \(photoCount(paths))…", stay: true)
        // Moved photos leave at once, so nothing shifts under the cursor when the move finishes.
        if !copy { drop(paths) }
        let place = steps
        perform({ FileWork.send(paths, to: folder, copying: copy) }) { [self] out in
            if !copy {
                carry(out.moves)
                drop(out.moves.map(\.from))
                insert(out.failed.map(\.path), focus: steps == place)
                if !out.moves.isEmpty { undos.append(Undo(verb: "Move", moves: out.moves)) }
            }
            insert(out.moves.map(\.to), focus: false)
            report(out, "\(copy ? "Copied" : "Moved") \(out.summary) to \(title)", undo: !copy)
        }
    }
    func askSend(_ chosen: [Item]? = nil, copy: Bool) {
        // Taken before the panel opens. The list can change behind it.
        let items = chosen ?? targets
        guard !items.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = copy ? "Copy Here" : "Move Here"
        panel.message = "\(copy ? "Copy" : "Move") \(photoCount(items)) to…"
        if panel.runModal() == .OK, let url = panel.url { send(items, to: url.path, copy: copy) }
    }
    func copyFiles(_ chosen: [Item]? = nil) {
        let items = chosen ?? targets
        guard !items.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(items.map { $0.url as NSURL })
        say("Copied \(photoCount(items))")
    }
}
