import AppKit

struct Toast: Equatable {
    var text: String
    var undo = false
    var problem = false
}

/// A finished action, as the moves that would reverse it.
struct Undo: Sendable {
    let verb: String
    var moves: [Move]
}
struct Move: Sendable {
    let from: String
    let to: String
}
struct Outcome: Sendable {
    var moves = [Move]()
    var failed = [(path: String, reason: String)]()
}

func photoCount(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n.formatted()) photos" }

/// Nothing here overwrites a file or deletes one permanently.
enum FileWork {
    static func run(_ paths: [String], _ action: (String) throws -> String) -> Outcome {
        var out = Outcome()
        for path in paths {
            do { out.moves.append(Move(from: path, to: try action(path))) }
            catch { out.failed.append((path, error.localizedDescription)) }
        }
        return out
    }
    static func trash(_ path: String) throws -> String {
        var result: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
        return result?.path ?? ""
    }
    static func move(_ path: String, to destination: String) throws -> String {
        try FileManager.default.moveItem(atPath: path, toPath: destination)
        return destination
    }
    /// A free name in `folder`: "Photo.jpg", then "Photo 2.jpg", and so on.
    static func place(_ path: String, in folder: String) -> String {
        let name = (path as NSString).lastPathComponent as NSString
        let base = name.deletingPathExtension, ext = name.pathExtension
        var candidate = (folder as NSString).appendingPathComponent(name as String)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate) {
            candidate = (folder as NSString).appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }
}

extension Library {
    /// Runs file work off the main thread, one action at a time and in order.
    private func perform(_ work: @escaping @Sendable () -> Outcome, then finish: @escaping @MainActor (Outcome) -> Void) {
        let previous = pending
        pending = Task {
            await previous?.value
            finish(await Task.detached(priority: .userInitiated, operation: work).value)
        }
    }

    func say(_ text: String, undo: Bool = false, problem: Bool = false, stay: Bool = false) {
        toastTask?.cancel()
        toast = Toast(text: text, undo: undo, problem: problem)
        if stay { return }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(problem ? 9 : 5))
            if !Task.isCancelled { toast = nil }
        }
    }

    private func report(_ out: Outcome, _ done: String, undo: Bool) {
        if let first = out.failed.first {
            let more = out.failed.count > 1 ? " (\(out.failed.count.formatted()) photos)" : ""
            say(first.reason + more, undo: undo && !out.moves.isEmpty, problem: true)
        } else {
            say(done, undo: undo)
        }
    }

    func trash() {
        let items = targets
        guard !items.isEmpty else { return }
        let paths = items.map(\.path)
        // Leave the screen right away. Anything that fails comes back.
        drop(items)
        perform({
            let out = FileWork.run(paths, FileWork.trash)
            let moved = Set(out.moves.map(\.from))
            for item in items where moved.contains(item.path) { DiskCache.standard.remove(item) }
            return out
        }) { [self] out in
            let moved = Set(out.moves.map(\.from))
            drop(items.filter { moved.contains($0.path) })
            insert(out.failed.map(\.path), focus: true)
            let back = out.moves.filter { !$0.to.isEmpty }
            if !back.isEmpty { undos.append(Undo(verb: "Trash", moves: back)) }
            report(out, "Moved \(photoCount(out.moves.count)) to the Trash", undo: !back.isEmpty)
        }
    }

    func undo() {
        perform({ Outcome() }) { [self] _ in
            guard let last = undos.popLast() else { return }
            perform({
                FileWork.run(last.moves.reversed().map(\.to)) { path in
                    try FileWork.move(path, to: last.moves.first { $0.to == path }!.from)
                }
            }) { [self] out in
                let undone = Set(out.moves.map(\.from))
                drop(files.filter { undone.contains($0.path) })
                insert(out.moves.map(\.to), focus: true)
                let left = last.moves.filter { !undone.contains($0.to) }
                if !left.isEmpty { undos.append(Undo(verb: last.verb, moves: left)) }
                report(out, "Restored \(photoCount(out.moves.count))", undo: false)
            }
        }
    }

    func rename(_ item: Item, to text: String) {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = (item.name as NSString).pathExtension
        if !name.isEmpty && !ext.isEmpty && (name as NSString).pathExtension.lowercased() != ext.lowercased() { name += "." + ext }
        guard !name.isEmpty, name != item.name else { return }
        guard !name.contains("/"), !name.contains(":"), !name.hasPrefix(".") else {
            return say("Names can’t start with a period or contain / or :", problem: true)
        }
        let destination = (item.folder as NSString).appendingPathComponent(name)
        let path = item.path
        perform({ FileWork.run([path]) { try FileWork.move($0, to: destination) } }) { [self] out in
            if !out.moves.isEmpty {
                drop([item])
                insert([destination], focus: true)
                undos.append(Undo(verb: "Rename", moves: out.moves))
            }
            report(out, "Renamed to \(name)", undo: true)
        }
    }
    func askRename() {
        guard targets.count == 1, let item = targets.first else { return }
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

    func send(to folder: String, copy: Bool) {
        let paths = targets.map(\.path).filter { copy || ($0 as NSString).deletingLastPathComponent != folder }
        guard !paths.isEmpty else { return say("Already in that folder") }
        let place = FileManager.default.displayName(atPath: folder)
        say("\(copy ? "Copying" : "Moving") \(photoCount(paths.count))…", stay: true)
        perform({
            FileWork.run(paths) { path in
                let destination = FileWork.place(path, in: folder)
                if copy { try FileManager.default.copyItem(atPath: path, toPath: destination); return destination }
                return try FileWork.move(path, to: destination)
            }
        }) { [self] out in
            if !copy {
                let moved = Set(out.moves.map(\.from))
                drop(files.filter { moved.contains($0.path) })
                if !out.moves.isEmpty { undos.append(Undo(verb: "Move", moves: out.moves)) }
            }
            insert(out.moves.map(\.to), focus: false)
            report(out, "\(copy ? "Copied" : "Moved") \(photoCount(out.moves.count)) to \(place)", undo: !copy)
        }
    }
    func askSend(copy: Bool) {
        guard !targets.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = copy ? "Copy Here" : "Move Here"
        panel.message = "\(copy ? "Copy" : "Move") \(photoCount(targets.count)) to…"
        if panel.runModal() == .OK, let url = panel.url { send(to: url.path, copy: copy) }
    }
    func copyFiles() {
        guard !targets.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(targets.map { $0.url as NSURL })
        say("Copied \(photoCount(targets.count))")
    }
}
