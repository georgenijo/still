import SwiftUI

/// Remembers what photos look like, so the next search only reads new ones.
struct LookCache: Sendable {
    let file: URL
    static let standard: LookCache = {
        #if TESTING
        LookCache(file: URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/looks.plist"))
        #else
        LookCache(file: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("local.still.viewer/looks.plist"))
        #endif
    }()
    func read() -> [String: Look] {
        (try? Data(contentsOf: file)).flatMap { try? PropertyListDecoder().decode([String: Look].self, from: $0) } ?? [:]
    }
    func write(_ looks: [String: Look]) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(looks) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}

enum Similar {
    /// A RAW and its JPEG are one shot, not two similar ones.
    static func shot(_ path: String) -> String { (path as NSString).deletingPathExtension.lowercased() }

    /// Groups photos of the same scene taken moments apart, and copies of the same photo from any time.
    static func groups(_ items: [(item: Item, look: Look)]) -> [[String]] {
        var shots = [String: Int](), lead = [Int](), extra = [Int: [String]]()
        for (n, entry) in items.enumerated() {
            let shot = shot(entry.item.path)
            if let first = shots[shot] { extra[first, default: []].append(entry.item.path) } else { shots[shot] = n; lead.append(n) }
        }
        var parent = Array(items.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        func join(_ a: Int, _ b: Int) { let a = root(a), b = root(b); if a != b { parent[max(a, b)] = min(a, b) } }

        let byDate = lead.sorted { a, b in
            let a = items[a].item, b = items[b].item
            return a.date == b.date ? a.key < b.key : a.date < b.date
        }
        for (n, a) in byDate.enumerated() {
            for b in byDate[(n + 1)...].prefix(8) {
                if items[b].item.date - items[a].item.date > 120 { break }
                if root(a) != root(b) && items[a].look.resembles(items[b].look, close: true) { join(a, b) }
            }
        }
        // Every pair. The hashes alone rule out nearly all of them.
        let hashes = lead.map { items[$0].look.hash }, total = hashes.count
        nonisolated(unsafe) var found = [[(Int, Int)]](repeating: [], count: total)
        found.withUnsafeMutableBufferPointer { found in
            nonisolated(unsafe) let found = found
            hashes.withUnsafeBufferPointer { hashes in
                nonisolated(unsafe) let hashes = hashes
                DispatchQueue.concurrentPerform(iterations: total) { i in
                    for j in (i + 1)..<max(i + 1, total) where (hashes[i] ^ hashes[j]).nonzeroBitCount <= Look.hashLimit { found[i].append((i, j)) }
                }
            }
        }
        for (i, j) in found.joined() {
            let a = lead[i], b = lead[j]
            if root(a) != root(b) && items[a].look.resembles(items[b].look, close: false) { join(a, b) }
        }
        var members = [Int: [Int]]()
        for i in lead { members[root(i), default: []].append(i) }
        return members.filter { $0.value.count > 1 }.sorted { $0.key < $1.key }
            .map { $0.value.flatMap { [items[$0].item.path] + (extra[$0] ?? []) } }
    }

    /// The one worth keeping: full size before small copies, then the sharpest, then the least compressed.
    static func best(_ items: [(item: Item, look: Look)]) -> Item? {
        let most = items.map(\.look.pixels).max() ?? 0
        return items.filter { $0.look.pixels * 10 >= most * 9 }
            .max { a, b in a.look.detail == b.look.detail ? a.item.size < b.item.size : a.look.detail < b.look.detail }?.item
    }
}

extension Library {
    /// Photos below this have nothing in focus. Sharp ones score about 0.65, and mild softness 0.5.
    static let soft: Float = 0.38

    /// Looks at every photo it hasn't seen yet, then fills in the similar and blurry filters.
    func analyze() {
        analysisTask?.cancel()
        let start = current?.path ?? cameFrom
        analysis = Progress(done: 0, total: all.count)
        analysisTask = Task {
            if looks.isEmpty { looks = await Task.detached { LookCache.standard.read() }.value }
            var read = 0
            // More photos may arrive while a slow drive is still being scanned.
            while !Task.isCancelled {
                let missing = all.filter { !$0.isVideo && looks[$0.id] == nil && !unseen.contains($0.id) }
                if missing.isEmpty && !busy { break }
                if missing.isEmpty { try? await Task.sleep(for: .milliseconds(100)); continue }
                read += missing.count
                let before = all.count - missing.count
                analysis = Progress(done: before, total: all.count)
                var batch = [(Item, Look?)](), done = 0, due = Date.now.addingTimeInterval(0.1)
                await withTaskGroup(of: (Item, Look?).self) { group in
                    var next = missing.makeIterator()
                    func add() {
                        guard !Task.isCancelled, let item = next.next() else { return }
                        group.addTask(priority: .utility) { (item, autoreleasepool { Look(item.path) }) }
                    }
                    for _ in 0..<max(2, ProcessInfo.processInfo.activeProcessorCount - 2) { add() }
                    for await result in group {
                        batch.append(result)
                        done += 1
                        add()
                        if Date.now > due {
                            learn(batch, done: before + done)
                            batch = []
                            due = Date.now.addingTimeInterval(0.1)
                        }
                    }
                }
                learn(batch, done: before + done)
            }
            if read > 0 { saveLooks() }
            if Task.isCancelled { return }
            let known = all.compactMap { item in looks[item.id].map { (item: item, look: $0) } }
            let (found, best) = await Task.detached(priority: .userInitiated) {
                let found = Similar.groups(known)
                let byPath = Dictionary(known.map { ($0.item.path, $0) }, uniquingKeysWith: { a, _ in a })
                return (found, found.compactMap { Similar.best($0.compactMap { byPath[$0] })?.path })
            }.value
            if Task.isCancelled { return }
            var groups = [String: Int]()
            for (n, paths) in found.enumerated() { for path in paths { groups[path] = n } }
            settle(groups: groups, sharpest: Set(best), blurry: Set(known.filter { ($0.look.focus ?? 1) < Library.soft }.map(\.item.path)), showing: start)
        }
    }
    private func learn(_ batch: [(Item, Look?)], done: Int) {
        for (item, look) in batch { if let look { looks[item.id] = look } else { unseen.insert(item.id) } }
        if !Task.isCancelled { analysis = Progress(done: done, total: max(all.count, done)) }
    }
    private func saveLooks() {
        // Old entries go once there are far more than this folder needs.
        if looks.count > 60_000 {
            let here = Set(all.map(\.id))
            looks = looks.filter { here.contains($0.key) }
        }
        let looks = looks
        Task.detached(priority: .utility) { LookCache.standard.write(looks) }
    }

    /// Marks all but the best photo of each group. Never touches a photo that already has a mark, and never deletes.
    func keepSharpest() {
        guard filter == .similar else { return }
        var sets = [Int: [Item]]()
        for item in files { if let group = groups[item.path] { sets[group, default: []].append(item) } }
        var out = [Item]()
        for items in sets.values {
            let picked = items.filter { marks[$0] == .pick }
            let open = items.filter { marks[$0] != .reject }
            let keep = picked.isEmpty ? Similar.best(open.compactMap { item in looks[item.id].map { (item: item, look: $0) } }).map { [$0] } ?? [] : picked
            // Without a clear choice, leave the group alone.
            if keep.isEmpty { continue }
            let shots = Set(keep.map { Similar.shot($0.path) })
            out += open.filter { marks[$0] == nil && !shots.contains(Similar.shot($0.path)) }
        }
        guard !out.isEmpty else { return say("Nothing left to reject here.") }
        apply(.reject, to: out)
        say("Rejected \(photoCount(out.count)). Nothing was deleted.", undo: true)
    }
}

struct Progress: Equatable {
    var done: Int
    var total: Int
}

struct Searching: View {
    @ObservedObject var lib: Library
    let progress: Progress
    var body: some View {
        VStack(spacing: 16) {
            ProgressView(value: Double(min(progress.done, progress.total)), total: Double(max(1, progress.total))).frame(width: 260).tint(honey)
            Text("Looking at \(progress.done.formatted()) of \(photoCount(progress.total))").monospacedDigit().foregroundStyle(.secondary)
            Button("Cancel") { lib.show(.all) }.controlSize(.large)
        }
    }
}
