import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

typealias EditStore = Ledger<Edits>
extension Ledger where Value == Edits { static func standard() -> EditStore { EditStore(folder.appendingPathComponent("edits.json")) } }

extension Library {
    func edit(_ item: Item) -> Edits { edits[item] ?? .none }

    /// Saves new edits, undone in one step. A slider being dragged counts as a single step.
    func commit(_ changes: [(item: Item, edits: Edits)]) {
        let changes = changes.filter { !$0.item.isVideo && edit($0.item) != $0.edits }
        guard !changes.isEmpty else { return }
        if !(sliding && slideSaved) {
            undos.append(Undo(verb: "Edit", moves: [], edits: changes.map { ($0.item.path, edits.entries[$0.item.path]) }))
            // An older toast's Undo button would now undo this instead.
            if toast?.undo == true { toast = nil }
        }
        slideSaved = sliding
        for (item, new) in changes { edits.set(new == .none ? nil : new, item) }
        editVersion += 1
    }
    func restoreEdits(_ old: [(path: String, entry: EditStore.Entry?)]) {
        draft = nil
        old.forEach { edits.restore($0.entry, $0.path) }
        editVersion += 1
        let paths = Set(old.map(\.path))
        if let current, !paths.contains(current.path), let place = files.firstIndex(where: { paths.contains($0.path) }) { select(place) }
    }
    func slide(_ on: Bool) {
        sliding = on
        slideSaved = false
        // Thumbnails wait for the end of a drag.
        if !on { editVersion += 1 }
    }
    func adjust(_ part: WritableKeyPath<Edits, Float>, _ value: Float) {
        guard let item = current else { return }
        var new = edit(item)
        new[keyPath: part] = abs(value) < 0.02 ? 0 : max(-1, min(1, value))
        commit([(item, new)])
    }
    /// Sets light and contrast from the photo itself. Color, crop and rotation stay as they are.
    func autoAdjust() {
        if refusesEdits() { return }
        guard let item = current, let photo, !photo.preview, let auto = Auto.adjust(photo) else { return }
        var new = edit(item)
        new.exposure = auto.exposure; new.contrast = auto.contrast; new.highlights = auto.highlights; new.shadows = auto.shadows
        if new == edit(item) { return say("This one already looks balanced") }
        commit([(item, new)])
    }
    func rotate(_ by: Int) {
        if refusesEdits() { return }
        if let rect = draft { var turned = Edits(crop: rect); turned.turn(by); draft = turned.crop }
        commit(targets.map { item in var new = edit(item); new.turn(by); return (item, new) })
    }
    func resetEdits() {
        draft = nil
        commit(targets.map { ($0, .none) })
    }
    func copyEdits() {
        guard let item = current else { return }
        copiedEdits = edit(item)
        say("Copied edits")
    }
    /// Pastes the look. Each photo keeps its own crop and rotation.
    func pasteEdits() {
        guard let look = copiedEdits, !targets.isEmpty, !refusesEdits() else { return }
        let items = targets.filter { !$0.isVideo }
        commit(items.map { item in var new = look; let old = edit(item); new.turns = old.turns; new.crop = old.crop; new.tilt = old.tilt; return (item, new) })
        say("Pasted edits to \(photoCount(items.count))", undo: true)
    }
    func toggleEditing() {
        guard current != nil else { return }
        if !(editing && !grid) && refusesEdits() { return }
        stopPlaying()
        if grid { openSelected(); editing = true } else { if comparing { stopComparing(toGrid: false) }; editing.toggle() }
        draft = nil
        if editing { info = false }
    }

    // MARK: Crop

    func beginCrop() {
        guard let item = current, photo != nil, !refusesEdits() else { return }
        // A video can be the one on screen with photos selected too.
        if item.isVideo { return }
        stopPlaying()
        if grid { openSelected() }
        if comparing { stopComparing(toGrid: false) }
        editing = true
        info = false
        zoom = 1
        shape = .free
        draftTilt = edit(item).tilt
        draft = edit(item).crop
    }
    func endCrop(keep: Bool) {
        guard let rect = draft, let item = current else { return }
        if keep { var new = edit(item); new.crop = rect; new.tilt = draftTilt; commit([(item, new)]) }
        draft = nil
    }

    // MARK: Thumbnails and export

    /// A thumbnail with the photo's edits applied.
    func finished(_ photo: Photo, _ item: Item) -> Any {
        let edits = edit(item)
        guard edits != .none, CFGetTypeID(photo.levels[0] as CFTypeRef) == CGImage.typeID else { return photo.levels[0] }
        let key = "\(item.id)|\(edits.hashValue)|\(photo.width)" as NSString
        if let hit = finishedThumbs.object(forKey: key) { return hit }
        guard let surface = Photo(surfaces: photo.levels[0] as! CGImage)?.levels[0] as? IOSurface,
              let image = Darkroom.shared?.finish(surface, edits, Darkroom.geometry(surface.width, surface.height, 1, edits)) else { return photo.levels[0] }
        finishedThumbs.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    func askExport(_ chosen: [Item]? = nil) {
        // Taken before the panel opens. The list can change behind it.
        let all = chosen ?? targets, items = all.filter { !$0.isVideo }
        if !all.isEmpty && items.isEmpty { return say("Videos can’t be exported. Copy them instead.") }
        guard !items.isEmpty else { return }
        let formats = NSPopUpButton()
        formats.addItems(withTitles: Export.Format.allCases.map(\.rawValue))
        let row = NSStackView(views: [NSTextField(labelWithString: "Format:"), formats])
        row.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.accessoryView = row
        panel.isAccessoryViewDisclosed = true
        panel.prompt = "Export Here"
        panel.message = "Save \(items.count == 1 ? "a new copy" : "new copies of \(photoCount(items.count))") with edits applied to…"
        if panel.runModal() == .OK, let url = panel.url {
            export(items, to: url.path, as: Export.Format.allCases[max(0, formats.indexOfSelectedItem)])
        }
    }
    func export(_ items: [Item], to picked: String, as format: Export.Format) {
        let folder = FileWork.canonical(picked), jobs = items.map { ($0.path, edit($0)) }
        say("Exporting \(photoCount(items.count))…", stay: true)
        perform({ jobs.map { path, edits in autoreleasepool { Result { try Export.write(path, edits, to: folder, as: format) } } } }) { [self] results in
            let made = results.compactMap { try? $0.get() }
            insert(made, focus: false)
            let problems = results.compactMap { result -> String? in if case .failure(let error) = result { error.localizedDescription } else { nil } }
            if let first = problems.first {
                say(first + (problems.count > 1 ? " (\(problems.count.formatted()) photos)" : ""), problem: true)
            } else {
                say("Exported \(photoCount(made.count)) to \(FileManager.default.displayName(atPath: folder))")
            }
        }
    }
}

enum Export {
    enum Format: String, CaseIterable, Sendable {
        case jpeg = "JPEG", heic = "HEIC", png = "PNG"
        var type: UTType { self == .jpeg ? .jpeg : self == .heic ? .heic : .png }
        var ending: String { self == .jpeg ? "jpg" : self == .heic ? "heic" : "png" }
    }
    /// Reads the original at full size and writes an edited copy under a name that isn't taken. Returns where it went.
    static func write(_ path: String, _ edits: Edits, to folder: String, as format: Format) throws -> String {
        let name = (path as NSString).lastPathComponent, fm = FileManager.default
        let props = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        guard let photo = Photo.full(path), let surface = photo.levels[0] as? IOSurface else { throw Problem("Couldn’t read “\(name)”.") }
        if let w = props?[kCGImagePropertyPixelWidth] as? Int, let h = props?[kCGImagePropertyPixelHeight] as? Int, w * h > photo.width * photo.height {
            throw Problem("“\(name)” is too large to export.")
        }
        guard let image = Darkroom.shared?.finish(surface, edits, Darkroom.geometry(photo.width, photo.height, photo.orientation, edits)) else {
            throw Problem("Couldn’t apply the edits to “\(name)”.")
        }
        // Camera, date and place carry over. The pixels are already upright.
        var keep: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.92, kCGImagePropertyOrientation: 1]
        for part in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] { keep[part] = props?[part] }
        if var tiff = props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any] { tiff[kCGImagePropertyTIFFOrientation] = 1; keep[kCGImagePropertyTIFFDictionary] = tiff }
        let dir = URL(fileURLWithPath: folder, isDirectory: true), draft = dir.appendingPathComponent(".still-export-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: draft) }
        let failure = Problem("Couldn’t save the copy of “\(name)”. Check that the folder can be written to and has space.")
        guard let out = CGImageDestinationCreateWithURL(draft as CFURL, format.type.identifier as CFString, 1, nil) else { throw failure }
        CGImageDestinationAddImage(out, image, keep as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw failure }
        let base = (name as NSString).deletingPathExtension + (edits == .none ? "" : " edited")
        for n in 1...9999 {
            let target = dir.appendingPathComponent(n == 1 ? "\(base).\(format.ending)" : "\(base) \(n).\(format.ending)").path
            if fm.fileExists(atPath: target) { continue }
            do { try FileWork.move(draft.path, to: target); return target }
            catch { if !fm.fileExists(atPath: target) { throw failure } }
        }
        throw failure
    }
}

enum Auto {
    /// Brightness at the given shares of the photo, from darkest to brightest, 0 to 1.
    static func levels(_ photo: Photo, _ shares: [Double]) -> [Float]? {
        guard let surface = photo.levels.last as? IOSurface else { return nil }
        var counts = [Int](repeating: 0, count: 256), total = 0
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let step = max(1, min(surface.width, surface.height) / 400)
        for y in stride(from: 0, to: surface.height, by: step) {
            let line = surface.baseAddress.advanced(by: y * surface.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: 0, to: surface.width, by: step) {
                let p = line + x * 4
                counts[(Int(p[2]) * 54 + Int(p[1]) * 183 + Int(p[0]) * 19) >> 8] += 1
                total += 1
            }
        }
        return shares.map { share in
            var left = Int(Double(total) * share), i = 0
            while i < 255 && left >= counts[i] { left -= counts[i]; i += 1 }
            return Float(i) / 255
        }
    }
    static func adjust(_ photo: Photo) -> Edits? {
        guard let found = levels(photo, [0.05, 0.1, 0.5, 0.95, 0.99]) else { return nil }
        let (low, dark, middle, high, top) = (found[0], found[1], found[2], found[3], found[4])
        // Nothing to go on in a blank frame.
        guard top - low > 0.04 else { return Edits.none }
        func light(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        var edits = Edits()
        // Move the middle most of the way to a normal brightness, without burning out what is already bright.
        let wanted = log2(light(0.46) / max(0.002, light(middle))) * 0.6, room = log2(light(0.98) / max(0.002, light(top))) + 0.25
        edits.exposure = max(-0.5, min(0.6, min(wanted, max(0, room)) / 2))
        // Close enough to balanced already.
        if abs(edits.exposure) < 0.1 { edits.exposure = 0 }
        edits.shadows = max(0, min(0.35, (0.12 - dark) * 3))
        edits.highlights = -max(0, min(0.4, (high - 0.93) * 6))
        edits.contrast = max(0, min(0.35, 0.6 - (high - low)))
        // Changes too small to see are left out.
        for part in [\Edits.exposure, \.shadows, \.highlights, \.contrast] { edits[keyPath: part] = abs(edits[keyPath: part]) < 0.05 ? 0 : (edits[keyPath: part] * 100).rounded() / 100 }
        return edits
    }
}

enum Crop {
    static let least: CGFloat = 0.05

    /// Moves the side or corner given by `x` and `y` (-1, 0 or 1), or the whole frame when both are 0. `ratio` is width over height in shares of the photo.
    static func drag(_ start: CGRect, x: Int, y: Int, by delta: CGSize, ratio: CGFloat?) -> CGRect {
        func hold(_ v: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { max(low, min(high, v)) }
        if x == 0 && y == 0 {
            return CGRect(x: hold(start.minX + delta.width, 0, 1 - start.width), y: hold(start.minY + delta.height, 0, 1 - start.height), width: start.width, height: start.height)
        }
        guard let ratio else {
            let left = x < 0 ? hold(start.minX + delta.width, 0, start.maxX - least) : start.minX
            let right = x > 0 ? hold(start.maxX + delta.width, start.minX + least, 1) : start.maxX
            let top = y < 0 ? hold(start.minY + delta.height, 0, start.maxY - least) : start.minY
            let bottom = y > 0 ? hold(start.maxY + delta.height, start.minY + least, 1) : start.maxY
            return CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }
        // The opposite side stays put. A side that isn't being dragged grows evenly from the middle.
        let wide = x == 0 ? 2 * min(start.midX, 1 - start.midX) : x > 0 ? 1 - start.minX : start.maxX
        let tall = y == 0 ? 2 * min(start.midY, 1 - start.midY) : y > 0 ? 1 - start.minY : start.maxY
        let wanted = x == 0 ? (start.height + CGFloat(y) * delta.height) * ratio : start.width + CGFloat(x) * delta.width
        let most = min(wide, tall * ratio), w = hold(wanted, min(most, max(least, least * ratio)), most), h = w / ratio
        return CGRect(x: x == 0 ? start.midX - w / 2 : x > 0 ? start.minX : start.maxX - w,
                      y: y == 0 ? start.midY - h / 2 : y > 0 ? start.minY : start.maxY - h, width: w, height: h)
    }
    /// The largest centered frame of this shape.
    static func largest(_ ratio: CGFloat) -> CGRect {
        let w = min(1, ratio), h = w / ratio
        return CGRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)
    }
}

enum Shape: String, CaseIterable {
    case free = "Any shape", original = "Original", square = "Square", classic = "3 : 2", wide = "16 : 9"
    /// Width over height in pixels, turned to suit the photo.
    func ratio(_ size: CGSize) -> CGFloat? {
        let across = size.width >= size.height
        switch self {
        case .free: return nil
        case .original: return size.width / size.height
        case .square: return 1
        case .classic: return across ? 1.5 : 1 / 1.5
        case .wide: return across ? 16.0 / 9 : 9.0 / 16
        }
    }
}

struct CropFrame: View {
    @ObservedObject var lib: Library
    let size: CGSize
    static let inset: CGFloat = 26
    @State private var start: (rect: CGRect, x: Int, y: Int)?

    var body: some View {
        GeometryReader { space in
            let scale = max(0.0001, min((space.size.width - 2 * CropFrame.inset) / size.width, (space.size.height - 2 * CropFrame.inset) / size.height))
            let w = size.width * scale, h = size.height * scale
            let photo = CGRect(x: (space.size.width - w) / 2, y: (space.size.height - h) / 2, width: w, height: h)
            let part = lib.draft ?? Edits.whole
            let frame = CGRect(x: photo.minX + part.minX * w, y: photo.minY + part.minY * h, width: part.width * w, height: part.height * h)
            ZStack {
                Path { $0.addRect(photo); $0.addRect(frame) }.fill(.black.opacity(0.6), style: FillStyle(eoFill: true))
                Path { p in
                    for n in [1, 2] {
                        let x = frame.minX + frame.width * CGFloat(n) / 3, y = frame.minY + frame.height * CGFloat(n) / 3
                        p.move(to: CGPoint(x: x, y: frame.minY)); p.addLine(to: CGPoint(x: x, y: frame.maxY))
                        p.move(to: CGPoint(x: frame.minX, y: y)); p.addLine(to: CGPoint(x: frame.maxX, y: y))
                    }
                }.stroke(.white.opacity(0.35), lineWidth: 0.5)
                Path { $0.addRect(frame) }.stroke(.white.opacity(0.9), lineWidth: 1)
                Path { p in
                    let arm = min(22, frame.width / 3, frame.height / 3)
                    for right in [false, true] {
                        for low in [false, true] {
                            let x = right ? frame.maxX : frame.minX, y = low ? frame.maxY : frame.minY
                            p.move(to: CGPoint(x: x + (right ? -arm : arm), y: y))
                            p.addLine(to: CGPoint(x: x, y: y))
                            p.addLine(to: CGPoint(x: x, y: y + (low ? -arm : arm)))
                        }
                    }
                }.stroke(.white, lineWidth: 4)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                if start == nil {
                    let p = drag.startLocation, near: CGFloat = 22
                    guard frame.insetBy(dx: -near, dy: -near).contains(p) else { return }
                    func side(_ v: CGFloat, _ low: CGFloat, _ high: CGFloat) -> Int { abs(v - low) < near && v - low < high - v ? -1 : abs(v - high) < near ? 1 : 0 }
                    start = (part, side(p.x, frame.minX, frame.maxX), side(p.y, frame.minY, frame.maxY))
                }
                guard let start else { return }
                lib.draft = Crop.drag(start.rect, x: start.x, y: start.y, by: CGSize(width: drag.translation.width / w, height: drag.translation.height / h),
                                      ratio: lib.shape.ratio(size).map { $0 * size.height / size.width })
            }.onEnded { _ in start = nil })
            .accessibilityElement().accessibilityLabel("Crop frame")
        }
    }
}

struct EditPanel: View {
    @ObservedObject var lib: Library

    private func slider(_ name: String, _ part: WritableKeyPath<Edits, Float>) -> some View {
        let value: Float = lib.current.map { (item: Item) -> Float in lib.edit(item)[keyPath: part] } ?? 0
        return VStack(spacing: 3) {
            HStack {
                Text(name)
                Spacer()
                Text(value == 0 ? "0" : String(format: "%+.0f", value * 100)).monospacedDigit().foregroundStyle(value == 0 ? Color.secondary : honey)
            }.font(.system(size: 12)).contentShape(Rectangle()).onTapGesture(count: 2) { lib.adjust(part, 0) }.help("Double-click to reset")
            Slider(value: Binding(get: { value }, set: { lib.adjust(part, $0) }), in: -1...1) { lib.slide($0) }
                .controlSize(.small).tint(honey).labelsHidden().accessibilityLabel(name)
        }
    }

    var body: some View {
        let edits = lib.current.map(lib.edit) ?? .none
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Edit").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Button("Auto") { lib.autoAdjust() }.controlSize(.small).help("Balance the light (A)")
                    Button("Reset") { lib.resetEdits() }.controlSize(.small).disabled(edits == .none)
                }
                slider("Exposure", \.exposure)
                slider("Contrast", \.contrast)
                slider("Highlights", \.highlights)
                slider("Shadows", \.shadows)
                slider("Warmth", \.warmth)
                slider("Saturation", \.saturation)
                Divider().padding(.vertical, 2)
                HStack(spacing: 4) {
                    Tool(symbol: "rotate.left", hint: "Rotate left ([)") { lib.rotate(-1) }
                    Tool(symbol: "rotate.right", hint: "Rotate right (])") { lib.rotate(1) }
                    Tool(symbol: "crop", hint: "Crop (K)", selected: lib.draft != nil) { if lib.draft == nil { lib.beginCrop() } else { lib.endCrop(keep: true) } }
                    Spacer()
                    Image(systemName: lib.peeking ? "eye.fill" : "eye").font(.system(size: 15, weight: .medium)).frame(width: 34, height: 32)
                        .foregroundStyle(lib.peeking ? honey : .white.opacity(edits.isTonal ? 0.87 : 0.3)).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in if !lib.peeking { lib.peeking = true } }.onEnded { _ in lib.peeking = false })
                        .help("Hold to see it without the adjustments (\\)").accessibilityLabel("Hold to see the original")
                }
                if lib.draft != nil {
                    VStack(spacing: 3) {
                        HStack {
                            Text("Straighten")
                            Spacer()
                            Text(lib.draftTilt == 0 ? "0°" : String(format: "%+.1f°", lib.draftTilt)).monospacedDigit().foregroundStyle(lib.draftTilt == 0 ? Color.secondary : honey)
                        }.font(.system(size: 12)).contentShape(Rectangle()).onTapGesture(count: 2) { lib.draftTilt = 0 }.help("Double-click to reset")
                        Slider(value: Binding(get: { lib.draftTilt }, set: { lib.draftTilt = abs($0) < 0.2 ? 0 : ($0 * 10).rounded() / 10 }), in: -Edits.steepest...Edits.steepest)
                            .controlSize(.small).tint(honey).labelsHidden().accessibilityLabel("Straighten")
                    }
                    Picker("Shape", selection: Binding(get: { lib.shape }, set: { lib.reshape($0) })) {
                        ForEach(Shape.allCases, id: \.self) { Text($0.rawValue) }
                    }.controlSize(.small)
                    HStack {
                        Button("Cancel") { lib.endCrop(keep: false) }
                        Spacer()
                        Button { lib.endCrop(keep: true) } label: {
                            Text("Crop").font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
                                .padding(.horizontal, 14).padding(.vertical, 5).background(honey, in: Capsule()).contentShape(Capsule())
                        }.buttonStyle(.plain).help("Crop (Return)")
                    }
                }
                Divider().padding(.vertical, 2)
                Button { lib.askExport() } label: { Text("Export a Copy…").frame(maxWidth: .infinity) }.controlSize(.large)
                Text("The original file stays as it is.").font(.system(size: 11)).foregroundStyle(.secondary)
            }.padding(18)
        }.frame(width: 236).background(Color(white: 0.105))
    }
}

extension Library {
    /// The whole photo as shown while cropping, in pixels.
    var uncroppedSize: CGSize? { photo.flatMap { photo in current.map { edit($0).uncropped.size(photo) } } }
    func reshape(_ new: Shape) {
        shape = new
        if draft != nil, let size = uncroppedSize, let ratio = new.ratio(size) { draft = Crop.largest(ratio * size.height / size.width) }
    }
}
