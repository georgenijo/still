import AppKit
import os

/// Finishing with a card: copying what's worth keeping, then ejecting it.
enum Keep: Int, Sendable { case picks, unrejected }

/// Lets the main thread stop a copy between photos.
final class Brake: Sendable {
    private let pulled = OSAllocatedUnfairLock(initialState: false)
    var on: Bool { pulled.withLock { $0 } }
    func pull() { pulled.withLock { $0 = true } }
}

extension FileWork {
    /// Whether two files are the same photo: equal size, time and samples of the content.
    static func same(_ a: String, _ b: String) -> Bool {
        // Some cards store times only to two seconds.
        guard let one = Stamp(a), let two = Stamp(b), one.size == two.size, abs(one.seconds - two.seconds) <= 2,
              let first = FileHandle(forReadingAtPath: a), let second = FileHandle(forReadingAtPath: b) else { return false }
        defer { try? first.close(); try? second.close() }
        let chunk = 1 << 16
        for start in [0, one.size / 2, max(0, one.size - Int64(chunk))] {
            guard (try? first.seek(toOffset: UInt64(start))) != nil, (try? second.seek(toOffset: UInt64(start))) != nil,
                  let x = try? first.read(upToCount: chunk), let y = try? second.read(upToCount: chunk) else { return one.size == 0 }
            if x != y { return false }
        }
        return true
    }
    static func day(_ path: String) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(Stamp(path)?.seconds ?? 0)))
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
    /// Free space where `path` is, or nil if the drive won't say.
    static func room(_ path: String) -> Int64? {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        let most = max(Int64(values?.volumeAvailableCapacity ?? 0), values?.volumeAvailableCapacityForImportantUsage ?? 0)
        return most > 0 ? most : nil
    }
}

extension Library {
    func keepers(_ keep: Keep) -> [Item] { all.filter { keep == .picks ? marks[$0] == .pick : marks[$0] != .reject } }

    func askKeep() {
        let picked = keepers(.picks), rest = keepers(.unrejected)
        guard !rest.isEmpty, !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Copy Here"
        panel.message = "Copy photos and videos from \(name) to…" + (rest.contains { edits[$0] != nil } ? "\nThese are the original files. Export a photo to include its edits." : "")
        let which = NSPopUpButton()
        which.addItem(withTitle: "Picks (\(picked.count.formatted()))")
        which.addItem(withTitle: "Everything not rejected (\(rest.count.formatted()))")
        which.autoenablesItems = false
        which.item(at: 0)!.isEnabled = !picked.isEmpty
        which.selectItem(at: picked.isEmpty ? 1 : 0)
        let days = NSButton(checkboxWithTitle: "Put each day in its own folder", target: nil, action: nil)
        #if !TESTING
        days.state = UserDefaults.standard.bool(forKey: "days") ? .on : .off
        #endif
        let row = NSStackView(views: [NSTextField(labelWithString: "Copy:"), which, days])
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        row.frame.size = row.fittingSize
        panel.accessoryView = row
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        #if !TESTING
        UserDefaults.standard.set(days.state == .on, forKey: "days")
        #endif
        keep(which.indexOfSelectedItem == 0 ? picked : rest, in: url.path, byDay: days.state == .on)
    }

    /// Copies photos, leaving out any that are already there from an earlier copy.
    func keep(_ items: [Item], in chosen: String, byDay: Bool) {
        let folder = FileWork.canonical(chosen), paths = items.map(\.path), brake = Brake()
        guard !paths.isEmpty else { return }
        let title = FileManager.default.displayName(atPath: folder)
        self.brake = brake
        toastTask?.cancel()
        toast = Toast(text: "Copying \(photoCount(paths))…", stop: true)
        let tick: @Sendable (Int) -> Void = { n in
            Task { @MainActor in
                guard self.brake === brake, !brake.on else { return }
                self.toastTask?.cancel()
                self.toast = Toast(text: "Copying \(n.formatted()) of \(photoCount(paths))…", stop: true)
            }
        }
        perform({ FileWork.keep(paths, in: folder, byDay: byDay, brake: brake, tick: tick) }) { [self] out, had in
            if self.brake === brake { self.brake = nil }
            insert(out.moves.map(\.to), focus: false)
            if let first = out.failed.first {
                let more = out.failed.count > 1 ? " (\(photoCount(out.failed.map(\.path))) not copied)" : ""
                return say(first.reason + more, problem: true)
            }
            let there = had == 0 ? "" : had == 1 ? " 1 was already there." : " \(had.formatted()) were already there."
            if brake.on { say("Stopped after copying \(photoCount(out.photos.map(\.from))) to \(title).\(there)") }
            else if out.moves.isEmpty { say(had == 1 ? "Already in \(title)" : "All \(had.formatted()) are already in \(title)") }
            else { say("Copied \(out.summary) to \(title)" + (there.isEmpty ? "" : "." + there)) }
        }
    }

    /// Lets go of the drive and ejects it. If something else is using it, the folder comes back.
    func eject() {
        guard let drive, let folder = root else { return }
        let title = FileManager.default.displayName(atPath: drive.path), place = current?.path
        // Any copy or move still running goes first.
        perform({}) { [self] _ in
            guard root == folder else { return }
            close()
            pending = Task {
                var problem: Error?
                // Reads that had already begun may need a moment to finish.
                for wait in [0, 400, 1200] {
                    try? await Task.sleep(for: .milliseconds(wait))
                    problem = await withCheckedContinuation { done in
                        FileManager.default.unmountVolume(at: drive, options: [.allPartitionsAndEjectDisk, .withoutUI]) { done.resume(returning: $0) }
                    }
                    if problem == nil { break }
                }
                refreshDrives()
                if problem == nil { return say("\(title) can be unplugged now") }
                if root == nil { open(folder, at: place) }
                say("Couldn’t eject \(title). Another app may be using it.", problem: true)
            }
        }
    }
}
