import AppKit
import ImageIO
import SwiftUI

/// Draws the photo as one GPU layer. Zoom, pan and rotation only change its transform.
final class StageView: NSView {
    weak var lib: Library?
    /// Set while comparing.
    var link: Link?
    var focus: (() -> Void)?
    var contextMenu: (() -> NSMenu?)?
    let picture = CALayer()
    /// The finished photo's outline. Hides the corners of a tilted photo.
    let holder = CALayer()
    private var photo: Photo?
    private var id: String?
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private var dragged = CGPoint.zero
    private var swiped = false
    private var edits = Edits.none
    /// Playing a GIF or similar: the frame on screen, and a way to stop.
    private(set) var frameShown: CGImage?
    private var player: Player?
    private var file: String?
    private final class Player { var stopped = false }
    /// Room left around the photo while cropping.
    private var inset: CGFloat = 0
    // The last edited version drawn, and the memory it cycles through.
    private var drawn: (source: AnyObject, edits: Edits, result: IOSurface)?
    private var spare = [IOSurface]()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer!.masksToBounds = true
        picture.actions = ["contents": NSNull(), "contentsRect": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        picture.contentsGravity = .resize
        holder.actions = picture.actions
        holder.addSublayer(picture)
        layer!.addSublayer(holder)
    }
    required init?(coder: NSCoder) { nil }

    nonisolated static func turn(_ orientation: Int) -> CGAffineTransform {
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

    func show(_ new: Photo?, id: String?, zoom: CGFloat, edits: Edits = .none, inset: CGFloat = 0, file: String? = nil) {
        if self.id != id || new?.moves != true { player?.stopped = true; player = nil; frameShown = nil }
        if self.id != id, self.id != nil, lib?.playing == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.duration = 0.6
            layer?.add(fade, forKey: "fade")
        }
        if self.id != id || zoom == 1 { offset = .zero }
        if zoom == 1 { link?.spot = .zero }
        if zoom != self.zoom && self.zoom > 1 && zoom > 1 { offset.x *= zoom / self.zoom; offset.y *= zoom / self.zoom }
        self.id = id
        self.zoom = zoom
        photo = new
        self.edits = edits
        self.inset = inset
        if new == nil { picture.contents = nil }
        if new == nil || !edits.isTonal { drawn = nil; spare = [] }
        place()
        self.file = file
        play()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { player?.stopped = true; player = nil } else { play() }
    }
    /// Plays a GIF once this view is on screen, if it isn't playing already.
    private func play() {
        guard player == nil, window != nil, photo?.moves == true, let file, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let player = Player()
        self.player = player
        let status = CGAnimateImageAtURLWithBlock(URL(fileURLWithPath: file) as CFURL, nil) { [weak self] _, image, stop in
            MainActor.assumeIsolated {
                guard let self, !player.stopped else { stop.pointee = true; return }
                self.frameShown = image
                self.place()
            }
        }
        if status != noErr { player.stopped = true }
    }
    override func layout() { super.layout(); place() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); place() }

    private var fit: CGFloat {
        let size = size
        guard size.width > 0, size.height > 0 else { return 1 }
        return max(0.0001, min((bounds.width - 2 * inset) / size.width, (bounds.height - 2 * inset) / size.height))
    }
    /// The finished photo's size in pixels.
    private var size: CGSize { photo.map(edits.size) ?? .zero }

    private func developed(_ level: AnyObject) -> AnyObject {
        guard edits.isTonal else { return level }
        if let drawn, drawn.source === level, drawn.edits == edits { return drawn.result }
        let source: IOSurface
        if let ready = level as? IOSurface { source = ready }
        else if CFGetTypeID(level) == CGImage.typeID, let made = Photo(surfaces: level as! CGImage)?.levels[0] as? IOSurface { source = made }
        else { return level }
        // The one on screen is never drawn into. The next one takes its place when it is complete.
        spare.removeAll { $0.width != source.width || $0.height != source.height || $0.colorSpace != source.colorSpace }
        guard let target = spare.isEmpty ? Photo.surface(source.width, source.height, source.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!) : spare.removeFirst(),
              Darkroom.shared?.develop(source, into: target, edits) == true else { return level }
        if let drawn { spare.append(drawn.result) }
        drawn = (level, edits, target)
        return target
    }
    private func place() {
        guard let photo else { return }
        let size = size, part = edits.stored(photo.orientation)
        let scale = fit * zoom
        if let link { offset = CGPoint(x: link.spot.x * size.width * scale, y: link.spot.y * size.height * scale) }
        let x = max(0, (size.width * scale - bounds.width) / 2), y = max(0, (size.height * scale - bounds.height) / 2)
        offset = CGPoint(x: max(-x, min(x, offset.x)), y: max(-y, min(y, offset.y)))
        let level = developed(frameShown ?? photo.level(scale * (window?.backingScaleFactor ?? 2)) as AnyObject)
        if level !== picture.contents as AnyObject? { picture.contents = level }
        let w = size.width * scale, h = size.height * scale, tilted = edits.tilt != 0
        holder.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        holder.position = CGPoint(x: bounds.midX + offset.x, y: bounds.midY + offset.y)
        holder.masksToBounds = tilted
        // A tilted crop can't be cut from the stored pixels as a rectangle, so the whole photo is drawn and the holder trims it.
        let cut = tilted ? Edits.whole : part, crop = edits.crop
        picture.bounds = CGRect(x: 0, y: 0, width: CGFloat(photo.width) * cut.width * scale, height: CGFloat(photo.height) * cut.height * scale)
        picture.contentsRect = cut
        picture.setAffineTransform(edits.turning(photo.orientation))
        picture.position = tilted ? CGPoint(x: w / 2 - (crop.midX - 0.5) * w / crop.width, y: h / 2 + (crop.midY - 0.5) * h / crop.height) : CGPoint(x: w / 2, y: h / 2)
    }
    /// Shows the new zoom and offset here, and in any photos compared with this one.
    private func moved() {
        guard let link, photo != nil else { return place() }
        let w = size.width * fit * zoom, h = size.height * fit * zoom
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
        // A click on the photo ends typing in the search field.
        if window?.firstResponder is NSText { window?.makeFirstResponder(nil) }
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
    var inset: CGFloat = 0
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
        var edits = item.map(lib.edit) ?? .none
        if lib.draft != nil { edits = edits.uncropped; edits.tilt = lib.draftTilt }
        if lib.peeking { edits = Edits(turns: edits.turns, crop: edits.crop, tilt: edits.tilt) }
        view.show(photo, id: item?.id, zoom: lib.zoom, edits: edits, inset: inset, file: item?.path)
    }
}
