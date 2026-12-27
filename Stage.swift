import AppKit
import SwiftUI

/// Draws the photo as one GPU layer. Zoom, pan and rotation only change its transform.
final class StageView: NSView {
    weak var lib: Library?
    /// Set while comparing.
    var link: Link?
    var focus: (() -> Void)?
    var contextMenu: (() -> NSMenu?)?
    let picture = CALayer()
    private var photo: Photo?
    private var id: String?
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private var dragged = CGPoint.zero
    private var swiped = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer!.masksToBounds = true
        picture.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        picture.contentsGravity = .resize
        layer!.addSublayer(picture)
    }
    required init?(coder: NSCoder) { nil }

    static func turn(_ orientation: Int) -> CGAffineTransform {
        let flip = CGAffineTransform(scaleX: -1, y: 1)
        switch orientation {
        case 2: return flip
        case 3: return CGAffineTransform(rotationAngle: .pi)
        case 4: return CGAffineTransform(scaleX: 1, y: -1)
        case 5: return flip.concatenating(CGAffineTransform(rotationAngle: .pi / 2))
        case 6: return CGAffineTransform(rotationAngle: -.pi / 2)
        case 7: return flip.concatenating(CGAffineTransform(rotationAngle: -.pi / 2))
        case 8: return CGAffineTransform(rotationAngle: .pi / 2)
        default: return .identity
        }
    }

    func show(_ new: Photo?, id: String?, zoom: CGFloat) {
        if self.id != id || zoom == 1 { offset = .zero }
        if zoom == 1 { link?.spot = .zero }
        if zoom != self.zoom && self.zoom > 1 && zoom > 1 { offset.x *= zoom / self.zoom; offset.y *= zoom / self.zoom }
        self.id = id
        self.zoom = zoom
        photo = new
        if new == nil { picture.contents = nil }
        place()
    }
    override func layout() { super.layout(); place() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); place() }

    private var fit: CGFloat {
        guard let size = photo?.size, size.width > 0, size.height > 0 else { return 1 }
        return min(bounds.width / size.width, bounds.height / size.height)
    }
    private func place() {
        guard let photo else { return }
        let scale = fit * zoom
        if let link { offset = CGPoint(x: link.spot.x * photo.size.width * scale, y: link.spot.y * photo.size.height * scale) }
        let x = max(0, (photo.size.width * scale - bounds.width) / 2), y = max(0, (photo.size.height * scale - bounds.height) / 2)
        offset = CGPoint(x: max(-x, min(x, offset.x)), y: max(-y, min(y, offset.y)))
        let level = photo.level(scale * (window?.backingScaleFactor ?? 2)) as AnyObject
        if level !== picture.contents as AnyObject? { picture.contents = level }
        picture.bounds = CGRect(x: 0, y: 0, width: CGFloat(photo.width) * scale, height: CGFloat(photo.height) * scale)
        picture.setAffineTransform(StageView.turn(photo.orientation))
        picture.position = CGPoint(x: bounds.midX + offset.x, y: bounds.midY + offset.y)
    }
    /// Shows the new zoom and offset here, and in any photos compared with this one.
    private func moved() {
        guard let link, let photo else { return place() }
        let w = photo.size.width * fit * zoom, h = photo.size.height * fit * zoom
        let x = max(0, (w - bounds.width) / 2), y = max(0, (h - bounds.height) / 2)
        link.spot = CGPoint(x: max(-x, min(x, offset.x)) / w, y: max(-y, min(y, offset.y)) / h)
        place()
        link.moved(by: self, to: zoom)
    }
    func follow(_ zoom: CGFloat) {
        self.zoom = zoom
        place()
    }
    /// Zooms while keeping the point under the cursor still.
    private func zoom(to new: CGFloat, at event: NSEvent) {
        let target = max(1, min(8, new)), point = convert(event.locationInWindow, from: nil)
        let from = CGPoint(x: point.x - bounds.midX, y: point.y - bounds.midY), ratio = target / zoom
        offset = CGPoint(x: from.x - (from.x - offset.x) * ratio, y: from.y - (from.y - offset.y) * ratio)
        zoom = target
        moved()
        lib?.zoom = target
    }
    override func magnify(with event: NSEvent) { zoom(to: zoom * (1 + event.magnification), at: event) }
    override func mouseDown(with event: NSEvent) {
        dragged = .zero
        focus?()
        if event.clickCount == 2 { zoom(to: zoom > 1 ? 1 : 2, at: event) }
    }
    override func mouseDragged(with event: NSEvent) {
        dragged.x += event.deltaX
        if zoom > 1 { offset.x += event.deltaX; offset.y -= event.deltaY; moved() }
    }
    override func mouseUp(with event: NSEvent) {
        if link == nil && zoom == 1 && abs(dragged.x) > 65 { lib?.step(dragged.x < 0 ? 1 : -1) }
        dragged = .zero
    }
    override func scrollWheel(with event: NSEvent) {
        if zoom > 1 {
            offset.x += event.scrollingDeltaX
            offset.y -= event.scrollingDeltaY
            return moved()
        }
        if link != nil { return }
        // One photo per trackpad swipe.
        if event.phase == .began { dragged = .zero; swiped = false }
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty, !swiped else { return }
        dragged.x += event.scrollingDeltaX
        dragged.y += event.scrollingDeltaY
        if abs(dragged.x) > 40 && abs(dragged.x) > abs(dragged.y) * 1.5 {
            swiped = true
            lib?.step(dragged.x < 0 ? 1 : -1)
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        focus?()
        return contextMenu?()
    }
}

struct StagePicture: NSViewRepresentable {
    @ObservedObject var lib: Library
    let photo: Photo?
    let item: Item?
    var link: Link?
    func makeNSView(context: Context) -> StageView {
        let view = StageView()
        view.lib = lib
        view.link = link
        link?.add(view)
        if let item, link != nil { view.focus = { [weak lib] in lib?.focus(item) } }
        view.contextMenu = { (NSApp.delegate as? StillApp)?.photoMenu() }
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        return view
    }
    func updateNSView(_ view: StageView, context: Context) {
        view.setAccessibilityLabel(item?.name)
        view.show(photo, id: item?.id, zoom: lib.zoom)
    }
}
