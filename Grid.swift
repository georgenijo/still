import AppKit
import SwiftUI

/// Every cell is the same size, so positions are arithmetic and a huge folder costs the same as a small one.
final class UniformLayout: NSCollectionViewLayout {
    let strip: Bool
    var cellWidth: CGFloat = 220
    var changedColumns: ((Int) -> Void)?
    private(set) var columns = 1
    private var cell = CGSize(width: 76, height: 55)
    private var gap: CGFloat = 13
    private var origin = CGPoint(x: 20, y: 20)
    private var content = CGSize.zero
    private var count = 0

    init(strip: Bool) { self.strip = strip; super.init() }
    required init?(coder: NSCoder) { nil }

    override func prepare() {
        guard let view = collectionView else { return }
        count = view.numberOfSections > 0 ? view.numberOfItems(inSection: 0) : 0
        let area = view.enclosingScrollView?.contentSize ?? view.bounds.size
        if strip {
            gap = 10
            columns = max(1, count)
            let used = CGFloat(count) * (cell.width + gap) - gap
            origin = CGPoint(x: max(18, (area.width - used) / 2), y: max(0, (area.height - cell.height) / 2))
            content = CGSize(width: max(area.width, used + 36), height: area.height)
        } else {
            let room = max(60, area.width - 40)
            columns = max(1, Int((room + gap) / (cellWidth + gap)))
            let width = ((room + gap) / CGFloat(columns) - gap).rounded(.down)
            cell = CGSize(width: width, height: (width * 0.75).rounded())
            let rows = (count + columns - 1) / columns
            content = CGSize(width: area.width, height: max(area.height, CGFloat(rows) * (cell.height + gap) - gap + 40))
        }
        changedColumns?(columns)
    }
    func frame(_ i: Int) -> CGRect {
        CGRect(x: origin.x + CGFloat(i % columns) * (cell.width + gap),
               y: origin.y + CGFloat(i / columns) * (cell.height + gap), width: cell.width, height: cell.height)
    }
    func items(in rect: CGRect) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        if strip {
            let a = Int((rect.minX - origin.x) / (cell.width + gap)), b = Int((rect.maxX - origin.x) / (cell.width + gap)) + 1
            let low = max(0, min(a, count))
            return low..<max(low, min(b, count))
        }
        let a = Int((rect.minY - origin.y) / (cell.height + gap)), b = Int((rect.maxY - origin.y) / (cell.height + gap)) + 1
        let low = max(0, min(a * columns, count))
        return low..<max(low, min(b * columns, count))
    }
    override var collectionViewContentSize: NSSize { content }
    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        items(in: rect).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }.filter { $0.frame.intersects(rect) }
    }
    override func layoutAttributesForItem(at path: IndexPath) -> NSCollectionViewLayoutAttributes? {
        let a = NSCollectionViewLayoutAttributes(forItemWith: path)
        a.frame = frame(path.item)
        return a
    }
    override func shouldInvalidateLayout(forBoundsChange new: NSRect) -> Bool { new.size != collectionView?.bounds.size }
}

final class Cell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("cell")
    private let picture = CALayer()
    private let ring = CALayer()
    private var ticket: Loader.Ticket?
    private weak var loader: Loader?
    var strip = false

    private final class Holder: NSView {
        var arrange: (() -> Void)?
        override func layout() { super.layout(); arrange?() }
    }
    override func loadView() {
        let holder = Holder()
        holder.wantsLayer = true
        holder.setAccessibilityElement(true)
        holder.setAccessibilityRole(.image)
        let still: [String: CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "borderColor": NSNull(), "hidden": NSNull()]
        picture.actions = still
        ring.actions = still
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        picture.cornerRadius = 5
        picture.backgroundColor = NSColor(white: 1, alpha: 0.05).cgColor
        ring.cornerRadius = 7
        ring.borderWidth = 2
        ring.borderColor = NSColor(honey).cgColor
        ring.isHidden = true
        holder.layer!.addSublayer(picture)
        holder.layer!.addSublayer(ring)
        holder.arrange = { [weak self, weak holder] in
            guard let self, let holder else { return }
            picture.frame = holder.bounds
            ring.frame = holder.bounds.insetBy(dx: -4, dy: -4)
        }
        view = holder
    }
    override var isSelected: Bool { didSet { ring.isHidden = !isSelected; view.setAccessibilitySelected(isSelected) } }

    func show(_ item: Item, _ loader: Loader) {
        loader.cancel(ticket)
        self.loader = loader
        view.toolTip = item.name
        view.setAccessibilityLabel(item.name)
        picture.contents = nil
        ticket = loader.load(item) { [weak self] photo in self?.picture.contents = photo?.levels[0] }
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        stop()
        picture.contents = nil
    }
    func stop() { loader?.cancel(ticket); ticket = nil }
}

final class ThumbCollection: NSCollectionView {
    weak var lib: Library?
    var contextMenu: (() -> NSMenu?)?
    override func selectAll(_ sender: Any?) { lib?.selectAll() }
    override func mouseDown(with event: NSEvent) {
        // NSCollectionView adds only the clicked item on Shift, not the range up to it.
        if let lib, lib.grid, event.modifierFlags.contains(.shift),
           let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) {
            return lib.extend(to: path.item)
        }
        super.mouseDown(with: event)
        guard let lib, lib.grid, event.clickCount == 2,
              let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return }
        lib.select(path.item)
        lib.openSelected()
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let lib, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        if !lib.grid || !lib.selected.contains(path.item) { lib.select(path.item) }
        return contextMenu?()
    }
}

/// The filmstrip and the grid. Both recycle a screenful of native cells.
struct Thumbs: NSViewRepresentable {
    @ObservedObject var lib: Library
    let strip: Bool

    func makeCoordinator() -> Coordinator { Coordinator(lib, strip) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }
    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update() }
    static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) { coordinator.close() }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        let lib: Library
        let strip: Bool
        let scroll = NSScrollView()
        let view = ThumbCollection()
        let layout: UniformLayout
        private var version = -1
        private var index = -1
        private var width = 0.0
        private var size = CGSize.zero
        private var ahead = [Int: Loader.Ticket]()

        init(_ lib: Library, _ strip: Bool) {
            self.lib = lib
            self.strip = strip
            layout = UniformLayout(strip: strip)
            super.init()
            view.lib = lib
            view.contextMenu = { (NSApp.delegate as? StillApp)?.photoMenu() }
            view.collectionViewLayout = layout
            view.dataSource = self
            view.delegate = self
            view.isSelectable = true
            view.allowsMultipleSelection = !strip
            view.allowsEmptySelection = !strip
            view.backgroundColors = [.clear]
            view.register(Cell.self, forItemWithIdentifier: Cell.id)
            view.setDraggingSourceOperationMask(.copy, forLocal: false)
            view.setDraggingSourceOperationMask([], forLocal: true)
            scroll.documentView = view
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = !strip
            scroll.hasHorizontalScroller = false
            scroll.horizontalScrollElasticity = strip ? .allowed : .none
            scroll.automaticallyAdjustsContentInsets = false
            if !strip { layout.changedColumns = { [weak lib] in lib?.columns = $0 } }
            scroll.contentView.postsBoundsChangedNotifications = true
            scroll.contentView.postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            center.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        }

        func update() {
            var place = false
            if width != lib.cellWidth && !strip {
                width = lib.cellWidth
                layout.cellWidth = width
                layout.invalidateLayout()
                place = true
            }
            if version != lib.version {
                version = lib.version
                ahead.values.forEach(lib.thumbs.cancel)
                ahead = [:]
                view.reloadData()
                place = true
            }
            let want = strip ? (lib.files.isEmpty ? [] : IndexSet(integer: lib.index)) : lib.selected
            if view.selectionIndexes != want || place { view.selectionIndexes = want }
            if index != lib.index || place {
                index = lib.index
                reveal()
            }
            if place { moved() }
        }
        @objc func resized() {
            guard scroll.contentSize != size else { return }
            size = scroll.contentSize
            layout.invalidateLayout()
            reveal()
        }
        private func reveal() {
            guard lib.files.indices.contains(index), scroll.contentSize.width > 0 else { return }
            view.layoutSubtreeIfNeeded()
            layout.prepare()
            let target = layout.frame(index), seen = scroll.contentView.bounds
            let total = layout.collectionViewContentSize
            var to = seen.origin
            if strip {
                to.x = max(0, min(target.midX - seen.width / 2, total.width - seen.width))
            } else if target.minY < seen.minY || target.maxY > seen.maxY {
                let far = target.maxY < seen.minY - seen.height || target.minY > seen.maxY + seen.height || seen.minY == 0
                to.y = far ? target.midY - seen.height / 2 : target.minY < seen.minY ? target.minY - 20 : target.maxY + 20 - seen.height
                to.y = max(0, min(to.y, total.height - seen.height))
            }
            guard to != seen.origin else { return }
            if view.frame.height < total.height || view.frame.width < total.width { view.setFrameSize(total) }
            scroll.contentView.scroll(to: to)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        /// Loads a screen either side of what is visible, and forgets what has scrolled away.
        @objc func moved() {
            let seen = scroll.contentView.bounds
            let near = layout.items(in: seen.insetBy(dx: strip ? -seen.width : 0, dy: strip ? 0 : -seen.height))
            for (i, ticket) in ahead where !near.contains(i) { lib.thumbs.cancel(ticket); ahead[i] = nil }
            for i in near where ahead[i] == nil && lib.files.indices.contains(i) {
                ahead[i] = lib.thumbs.load(lib.files[i], urgent: false)
            }
        }
        func close() {
            NotificationCenter.default.removeObserver(self)
            ahead.values.forEach(lib.thumbs.cancel)
            for case let cell as Cell in view.visibleItems() { cell.stop() }
        }

        func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { lib.files.count }
        func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
            let cell = view.makeItem(withIdentifier: Cell.id, for: path) as! Cell
            if lib.files.indices.contains(path.item) { cell.show(lib.files[path.item], lib.thumbs) }
            return cell
        }
        func collectionView(_ view: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) {
            let focus = paths.map(\.item).max()
            if strip { if let focus { index = focus; lib.select(focus) } }
            else { index = focus ?? index; lib.setSelection(view.selectionIndexes, focus: focus) }
        }
        func collectionView(_ view: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) {
            if !strip { lib.setSelection(view.selectionIndexes, focus: nil) }
        }
        func collectionView(_ view: NSCollectionView, pasteboardWriterForItemAt path: IndexPath) -> NSPasteboardWriting? {
            strip || !lib.files.indices.contains(path.item) ? nil : lib.files[path.item].url as NSURL
        }
    }
}
