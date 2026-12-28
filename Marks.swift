import AppKit

enum Mark: String, Codable, Sendable { case pick = "p", reject = "x" }

enum Filter: String, CaseIterable, Sendable {
    case all = "All", picks = "Picks", rejects = "Rejects", unmarked = "Unmarked", similar = "Similar", blurry = "Blurry"

    /// Found by looking at the photos, see Similar.swift.
    var searches: Bool { self == .similar || self == .blurry }

    func shows(_ mark: Mark?) -> Bool {
        switch self {
        case .all: return true
        case .picks: return mark == .pick
        case .rejects: return mark == .reject
        case .unmarked: return mark == nil
        // Marks don’t matter to these.
        case .similar, .blurry: return true
        }
    }
}

/// What Still remembers about photos, kept on this Mac so nothing is written to cards or drives.
@MainActor
final class Ledger<Value: Codable & Sendable & Equatable> {
    struct Entry: Codable, Sendable, Equatable {
        let value: Value
        let date: Double
        let size: Int
        // Marks came first, and their saved files use this name.
        private enum CodingKeys: String, CodingKey { case value = "mark", date, size }
    }
    /// By path. The date and size must also match, so a new card's photo never inherits an old one's mark.
    private(set) var entries = [String: Entry]()
    private let file: URL
    private var save: DispatchWorkItem?
    private let queue = DispatchQueue(label: "ledger", qos: .utility)

    static var folder: URL {
        #if TESTING
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build")
        #else
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("local.still.viewer")
        #endif
    }
    init(_ file: URL) {
        self.file = file
        guard let data = try? Data(contentsOf: file) else { return }
        if let saved = try? JSONDecoder().decode([String: Entry].self, from: data) { entries = saved }
        else {
            // Keep a damaged file for recovery instead of writing over it.
            let aside = file.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date.now.timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: file, to: aside)
        }
    }

    subscript(_ item: Item) -> Value? {
        guard let entry = entries[item.path], entry.date == item.date, entry.size == item.size else { return nil }
        return entry.value
    }
    func set(_ value: Value?, _ item: Item) { restore(value.map { Entry(value: $0, date: item.date, size: item.size) }, item.path) }
    func restore(_ entry: Entry?, _ path: String) {
        entries[path] = entry
        changed()
    }
    /// Follows photos that Still moved or renamed.
    func carry(_ moves: [Move]) {
        for move in moves {
            guard let entry = entries[move.from], let new = Item(file: move.to, root: ""), new.size == entry.size else { continue }
            entries[move.from] = nil
            entries[move.to] = Entry(value: entry.value, date: new.date, size: new.size)
            changed()
        }
    }

    private func changed() {
        save?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.write() } }
        save = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
    private func write() {
        save = nil
        let entries = entries, file = file
        queue.async {
            guard let data = try? JSONEncoder().encode(entries) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }
    /// Finishes saving before the app quits.
    func flush() {
        if save != nil { save?.cancel(); write() }
        queue.sync {}
    }
}

typealias MarkStore = Ledger<Mark>
extension Ledger where Value == Mark { static func standard() -> MarkStore { MarkStore(folder.appendingPathComponent("marks.json")) } }

extension Library {
    /// Marks and edits follow photos that Still moved or renamed.
    func carry(_ moves: [Move]) {
        marks.carry(moves)
        edits.carry(moves)
    }

    func count(_ filter: Filter) -> Int? {
        switch filter {
        case .all: return all.count
        case .picks: return picks
        case .rejects: return rejects
        case .unmarked: return all.count - picks - rejects
        case .similar, .blurry: return nil
        }
    }

    /// Marks the current photo, or the grid selection. Repeating a mark removes it.
    func mark(_ new: Mark?) {
        let items = targets
        guard !items.isEmpty else { return }
        let mark = new != nil && items.allSatisfy({ marks[$0] == new }) ? nil : new
        let last = index == files.count - 1, leaves = !filter.shows(mark)
        guard apply(mark, to: items) else { return }
        // In a filtered list the next photo has already slid into place.
        if !grid && !comparing && mark != nil && !leaves && !last { step(1) }
    }

    /// Undone in one step. Returns whether anything changed.
    @discardableResult
    func apply(_ mark: Mark?, to items: [Item]) -> Bool {
        let changed = items.filter { marks[$0] != mark }
        guard !changed.isEmpty else { return false }
        undos.append(Undo(verb: mark == nil ? "Unmark" : mark == .pick ? "Pick" : "Reject", moves: [],
                          marks: changed.map { ($0.path, marks.entries[$0.path]) }))
        // An older toast's Undo button would now undo this instead.
        if toast?.undo == true { toast = nil }
        changed.forEach { marks.set(mark, $0) }
        refreshMarks()
        return true
    }

    func restoreMarks(_ old: [(path: String, entry: MarkStore.Entry?)]) {
        old.forEach { marks.restore($0.entry, $0.path) }
        refreshMarks()
        let paths = Set(old.map(\.path))
        let back = IndexSet(files.indices.filter { paths.contains(files[$0].path) })
        guard let first = back.first else { return }
        select(first)
        if grid { setSelection(back, focus: first) }
    }

    func trashRejects(ask: Bool = true) {
        // Taken before the question appears, so only what was counted is moved.
        let items = all.filter { marks[$0] == .reject }
        guard !items.isEmpty, !busy else { return }
        if ask {
            let alert = NSAlert()
            alert.messageText = "Move \(items.count == 1 ? "1 reject" : "\(items.count.formatted()) rejects") to the Trash?"
            alert.informativeText = "This includes every reject in \(name) and its subfolders. You can undo it until you quit Still."
            alert.addButton(withTitle: "Move to Trash")
            alert.addButton(withTitle: "Cancel")
            if filter != .rejects || find != nil { alert.addButton(withTitle: "Show Rejects") }
            let answer = alert.runModal()
            if answer == .alertThirdButtonReturn { search(nil); show(.rejects) }
            guard answer == .alertFirstButtonReturn else { return }
        }
        trash(items)
    }
}
