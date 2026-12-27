import SwiftUI
import AppKit

/// Keeps the photos being compared at the same zoom and the same spot.
@MainActor
final class Link {
    /// How far the photo is moved, as a share of its size on screen, so photos of different sizes stay in step.
    var spot = CGPoint.zero
    private let views = NSHashTable<StageView>.weakObjects()
    func add(_ view: StageView) { views.add(view) }
    func moved(by view: StageView, to zoom: CGFloat) {
        for other in views.allObjects where other !== view && other.window != nil { other.follow(zoom) }
    }
}

extension Library {
    static let mostCompared = 4
    var compared: [Item] { comparing ? selected.compactMap { files.indices.contains($0) ? files[$0] : nil } : [] }

    /// Compares the grid selection, or this photo with the next one.
    func compare() {
        if comparing { return stopComparing() }
        guard files.count > 1, current != nil else { return }
        stopPlaying()
        let set = grid && selected.count > 1 ? selected : alike ?? [index, index + 1 < files.count ? index + 1 : index - 1]
        guard set.count <= Library.mostCompared else { return say("Select up to \(Library.mostCompared) photos to compare.") }
        beginComparing(set)
    }
    /// While showing similar photos, the group this one belongs to, or the part of it around this one.
    private var alike: IndexSet? {
        guard filter == .similar, let group = groups[files[index].path] else { return nil }
        var from = index, to = index
        while from > 0 && groups[files[from - 1].path] == group { from -= 1 }
        while to + 1 < files.count && groups[files[to + 1].path] == group { to += 1 }
        let first = max(from, min(index - 1, to - Library.mostCompared + 1))
        return to > from ? IndexSet(first...min(to, first + Library.mostCompared - 1)) : nil
    }
}

struct Compare: View {
    @ObservedObject var lib: Library

    /// The number of columns that shows the photos largest.
    static func columns(_ sizes: [CGSize], in space: CGSize) -> Int {
        func shown(_ columns: Int) -> CGFloat {
            let rows = (sizes.count + columns - 1) / columns
            let w = space.width / CGFloat(columns), h = space.height / CGFloat(rows)
            return sizes.reduce(0) { sum, size in
                let scale = min(w / size.width, h / size.height)
                return sum + size.width * size.height * scale * scale
            }
        }
        // Slightly larger isn't worth a different arrangement, so ties go to fewer rows.
        return sizes.isEmpty ? 1 : (1...sizes.count).reversed().reduce(sizes.count) { shown($1) > shown($0) * 1.02 ? $1 : $0 }
    }

    var body: some View {
        let items = lib.compared
        GeometryReader { space in
            let sizes = items.map { lib.tiles[$0.id]?.size ?? CGSize(width: 3, height: 2) }
            let columns = Compare.columns(sizes, in: space.size), rows = max(1, (items.count + columns - 1) / columns)
            let gap: CGFloat = 4
            let w = (space.size.width - gap * CGFloat(columns - 1)) / CGFloat(columns), h = (space.size.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
            ZStack(alignment: .topLeading) {
                ForEach(Array(items.enumerated()), id: \.element.id) { n, item in
                    ComparedPhoto(lib: lib, item: item, focused: item == lib.current)
                        .frame(width: max(1, w), height: max(1, h))
                        .offset(x: CGFloat(n % columns) * (w + gap), y: CGFloat(n / columns) * (h + gap))
                }
            }
        }
    }
}

struct ComparedPhoto: View {
    @ObservedObject var lib: Library
    let item: Item
    let focused: Bool
    @State private var over = false
    var body: some View {
        let mark = lib.marks[item]
        ZStack(alignment: .bottom) {
            StagePicture(lib: lib, photo: lib.tiles[item.id], item: item, link: lib.link)
            if lib.unreadable.contains(item.id) {
                Text("Couldn’t read this photo.").frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false)
            }
            HStack(spacing: 8) {
                if over || focused || mark == .pick { Flag(mark: .pick, on: mark == .pick) { act(.pick) } }
                if over || focused || mark == .reject { Flag(mark: .reject, on: mark == .reject) { act(.reject) } }
                Spacer(minLength: 0)
                Text(lib.filter == .similar && lib.sharpest.contains(item.path) ? "\(item.name)  ·  Sharpest" : item.name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 10).padding(.vertical, 6).background(.black.opacity(0.6), in: Capsule()).allowsHitTesting(false)
            }.padding(12)
        }
        .overlay(Rectangle().strokeBorder(focused ? honey : .white.opacity(0.08), lineWidth: focused ? 2 : 1).allowsHitTesting(false))
        .contentShape(Rectangle()).onHover { over = $0 }
    }
    private func act(_ mark: Mark) {
        lib.focus(item)
        lib.mark(mark)
    }
}
