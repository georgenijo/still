import AppKit
import IOSurface

@MainActor
func runTests(_ lib: Library) {
    let fm = FileManager.default
    // STILL_TEST_DIR lets the same checks run on another file system.
    let base = ProcessInfo.processInfo.environment["STILL_TEST_DIR"] ?? fm.currentDirectoryPath + "/build"
    let folder = URL(fileURLWithPath: base).appendingPathComponent("Samples")
    try? fm.removeItem(at: folder)
    let sub = folder.appendingPathComponent("Set")
    try! fm.createDirectory(at: sub, withIntermediateDirectories: true)
    for i in 1...26 {
        let size = NSSize(width: 864, height: 648)
        let image = NSImage(size: size, flipped: false) { rect in
            let color = NSColor(calibratedHue: CGFloat(i)/28, saturation: 0.58, brightness: 0.87, alpha: 1)
            NSGradient(starting: color.blended(withFraction: 0.58, of: .white)!, ending: color)!.draw(in: rect, angle: 90)
            NSColor.white.withAlphaComponent(0.86).setFill()
            NSBezierPath(ovalIn: NSRect(x: 530, y: 305, width: 205, height: 205)).fill()
            for j in 0...2 {
                color.blended(withFraction: 0.34 + CGFloat(j)*0.20, of: .black)!.setFill()
                let path = NSBezierPath()
                path.move(to: .zero)
                for x in stride(from: 0, through: 865, by: 5) {
                    let y = 290 - Double(j)*89 + 75*sin(Double(x)/153 + Double(i+j)*0.9)
                    path.line(to: CGPoint(x:Double(x),y:y))
                }
                path.line(to: CGPoint(x:865,y:0))
                path.fill()
            }
            return true
        }
        let data = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .jpeg, properties: [:])!
        try! data.write(to: (i < 25 ? folder : sub).appendingPathComponent("Frame \(i).jpg"))
    }
    try! Data().write(to: folder.appendingPathComponent(".hidden.jpg"))
    try! Data().write(to: folder.appendingPathComponent("other.txt"))
    let app = NSApp.delegate as! StillApp
    let window = app.window!
    func snapshot(_ name: String) {
        let content = window.contentView!
        let rep = content.bitmapImageRepForCachingDisplay(in:content.bounds)!
        content.cacheDisplay(in: content.bounds,to:rep)
        try! rep.representation(using:.png,properties:[:])!.write(to: URL(fileURLWithPath: "build/\(name).png"))
    }
    lib.open(folder)
    Task { @MainActor in
        @MainActor func settle() async { try? await Task.sleep(for:.milliseconds(600)) }
        @MainActor func finish() async { while let work = lib.pending { await work.value; if lib.pending == work { lib.pending = nil } } }
        @MainActor func names() -> [String] { lib.files.map(\.name) }
        checkSorting()
        checkOrientation()
        await settle()
        precondition(lib.files.count == 26 && lib.photo != nil && lib.files[1].name == "Frame 2.jpg")
        _ = app.handle(123,"")
        precondition(lib.index == 25)
        _ = app.handle(124,"")
        for _ in 0..<33 { lib.step(1) }
        await settle()
        precondition(lib.index == 7 && lib.photo != nil)
        snapshot("single")
        _ = app.handle(49,"")
        await settle()
        precondition(lib.grid)
        snapshot("grid")
        window.setContentSize(NSSize(width: 710, height: 440))
        _ = app.handle(49,"")
        _ = app.handle(0,"z")
        _ = app.handle(0,"i")
        await settle()
        precondition(lib.info && lib.zoom == 2 && !lib.grid)
        snapshot("info")
        _ = app.handle(53,"")
        _ = app.handle(53,"")
        precondition(!lib.info && lib.zoom == 1)

        // Trash from the viewer: the next photo appears at once, and undo returns to the restored one.
        let all = names()
        lib.select(4)
        let victim = lib.current!
        let bytes = try! Data(contentsOf: victim.url)
        _ = app.handle(51, "")
        precondition(lib.files.count == 25 && lib.index == 4 && lib.current!.name == "Frame 6.jpg")
        await finish()
        precondition(!fm.fileExists(atPath: victim.path) && lib.undos.count == 1 && lib.toast?.undo == true, "\(String(describing: lib.toast))")
        await settle()
        snapshot("trash")
        lib.undo()
        await finish()
        precondition(names() == all && lib.current?.path == victim.path)
        precondition(try! Data(contentsOf: victim.url) == bytes)

        // Several at once from the grid, including one that disappeared behind our back.
        lib.select(0)
        _ = app.handle(49, "")
        _ = app.handle(124, "", shift: true)
        _ = app.handle(124, "", shift: true)
        precondition(lib.selected == IndexSet(0...2))
        await settle()
        snapshot("selection")
        let lost = lib.files[1].url
        try! fm.moveItem(at: lost, to: folder.appendingPathComponent("aside"))
        lib.trash()
        await finish()
        precondition(lib.files.count == 23 && lib.toast?.problem == true && lib.undos.last?.moves.count == 2)
        try! fm.moveItem(at: folder.appendingPathComponent("aside"), to: lost)
        lib.undo()
        await finish()
        precondition(lib.files.count == 25 && lib.selected.count == 2)
        lib.open(folder)
        await settle()
        precondition(names() == all && lib.grid)

        // Undo never overwrites a file that took the old name.
        lib.select(0)
        let first = lib.current!
        lib.trash()
        await finish()
        try! Data("new".utf8).write(to: first.url)
        lib.undo()
        await finish()
        precondition(lib.toast?.problem == true && lib.undos.count == 1 && (try! Data(contentsOf: first.url)).count == 3)
        try! fm.removeItem(at: first.url)
        lib.undo()
        await finish()
        precondition(names() == all && lib.undos.isEmpty)

        // Rename keeps the extension, refuses taken names, and undoes.
        lib.rename(lib.files[0], to: "Frame 2")
        await finish()
        precondition(names() == all && lib.toast?.problem == true)
        lib.rename(lib.files[0], to: "frame 1")
        await finish()
        precondition(lib.files[0].name == "frame 1.jpg", "\(String(describing: lib.toast))")
        lib.undo()
        await finish()
        lib.rename(lib.files[0], to: "Zebra")
        await finish()
        precondition(lib.current?.name == "Zebra.jpg" && lib.index > 0)
        lib.undo()
        await finish()
        precondition(names() == all)

        // Copy and move pick a free name rather than replacing anything.
        lib.select(0)
        lib.grid = false
        lib.send(to: folder.path, copy: true)
        await finish()
        precondition(lib.files.count == 27 && names().contains("Frame 1 2.jpg"))
        try! fm.removeItem(at: folder.appendingPathComponent("Frame 1 2.jpg"))
        lib.open(folder)
        await settle()
        try! fm.copyItem(at: folder.appendingPathComponent("Frame 2.jpg"), to: sub.appendingPathComponent("Frame 1.jpg"))
        lib.send(to: sub.path, copy: false)
        await finish()
        precondition(fm.fileExists(atPath: sub.path + "/Frame 1 2.jpg") && !fm.fileExists(atPath: folder.path + "/Frame 1.jpg"))
        lib.undo()
        await finish()
        try! fm.removeItem(at: sub.appendingPathComponent("Frame 1.jpg"))
        lib.open(folder)
        await settle()
        precondition(names() == all && lib.undos.isEmpty)
        lib.sort(by: .newest)
        precondition(zip(lib.files, lib.files.dropFirst()).allSatisfy { $0.date >= $1.date })
        lib.sort(by: .name)
        precondition(names() == all)

        // Real clicks and menu shortcuts.
        @MainActor func find<T: NSView>(_ type: T.Type, _ view: NSView) -> T? { view as? T ?? view.subviews.reduce(nil) { $0 ?? find(type, $1) } }
        @MainActor func click(_ view: NSView, _ point: CGPoint, count: Int = 1, _ flags: NSEvent.ModifierFlags = []) async {
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
            }
            NSApp.postEvent(event(.leftMouseDown), atStart: false)
            NSApp.postEvent(event(.leftMouseUp), atStart: false)
            try? await Task.sleep(for: .milliseconds(150))
        }
        @MainActor func shortcut(_ key: String, _ flags: NSEvent.ModifierFlags = .command) -> Bool {
            NSApp.mainMenu!.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!)
        }
        window.setContentSize(NSSize(width: 1100, height: 700))
        lib.select(0)
        lib.toggleGrid()
        await settle()
        let sheet = find(ThumbCollection.self, window.contentView!)!
        @MainActor func middle(_ i: Int) -> CGPoint { let f = (sheet.collectionViewLayout as! UniformLayout).frame(i); return CGPoint(x: f.midX, y: f.midY) }
        await click(sheet, middle(1))
        precondition(lib.selected == [1] && lib.index == 1 && lib.grid)
        await click(sheet, middle(3), .shift)
        precondition(lib.selected == IndexSet(1...3), "\(Array(lib.selected))")
        await click(sheet, middle(5), .command)
        precondition(lib.selected == [1, 2, 3, 5])
        precondition(shortcut("\u{8}"))
        await finish()
        precondition(lib.files.count == 22)
        precondition(shortcut("z"))
        await finish()
        precondition(names() == all && lib.selected == [1, 2, 3, 5])
        precondition(shortcut("a") && lib.selected.count == 26)
        await settle()
        await click(sheet, middle(2))
        await click(sheet, middle(2), count: 2)
        precondition(!lib.grid && lib.index == 2)
        await settle()
        let stage = find(StageView.self, window.contentView!)!
        await click(stage, CGPoint(x: 300, y: 300), count: 2)
        precondition(lib.zoom == 2)
        let strip = find(ThumbCollection.self, window.contentView!)!
        await click(strip, CGPoint(x: (strip.collectionViewLayout as! UniformLayout).frame(6).midX, y: 43))
        precondition(lib.index == 6 && lib.zoom == 1)

        lib.open(folder.appendingPathComponent("missing"))
        await settle()
        precondition(lib.files.isEmpty && lib.message != nil)
        print("Passed: clicks, shortcuts, scan, sorting, orientation, navigation, zoom, grid, trash, rename, copy, move, undo, unavailable folder.")
        NSApp.terminate(nil)
    }
}

private func checkSorting() {
    let want = ["a/1.jpg", "a 1.jpg", "IMG_2.jpg", "img_010.jpg", "IMG_100.jpg", "Zoë.jpg"]
    precondition(want.reversed().sorted { Item.sortKey($0[...]) < Item.sortKey($1[...]) } == want)
}

/// The layer transform must agree with ImageIO for all eight EXIF orientations.
@MainActor
private func checkOrientation() {
    func corners(_ draw: (CGContext) -> Void, _ size: CGSize) -> [[UInt8]] {
        let w = Int(size.width), h = Int(size.height)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        draw(ctx)
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return [(10, 10), (w - 10, 10), (10, h - 10), (w - 10, h - 10)].map { x, y in (0..<3).map { p[(y * w + x) * 4 + $0] > 127 ? 1 : 0 } }
    }
    let ctx = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 480,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for (i, c) in [(1.0, 0.0, 0.0), (0.0, 1.0, 0.0), (0.0, 0.0, 1.0), (1.0, 1.0, 1.0)].enumerated() {
        ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
        ctx.fill(CGRect(x: i % 2 * 60, y: i / 2 * 40, width: 60, height: 40))
    }
    for turn in 1...8 {
        let path = "build/turn.jpg"
        let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(out, ctx.makeImage()!, [kCGImagePropertyOrientation: turn] as CFDictionary)
        CGImageDestinationFinalize(out)
        let full = Photo.full(path)!, upright = Photo.small(path, limit: 120)!
        precondition(full.orientation == turn && full.size == CGSize(width: upright.width, height: upright.height))
        let surface = CGImage.read(full.levels[0] as! IOSurface)
        let mine = corners({ c in
            c.translateBy(x: full.size.width / 2, y: full.size.height / 2)
            c.concatenate(StageView.turn(turn))
            c.draw(surface, in: CGRect(x: -60, y: -40, width: 120, height: 80))
        }, full.size)
        precondition(mine == corners({ $0.draw(upright, in: CGRect(origin: .zero, size: full.size)) }, full.size), "orientation \(turn)")
    }
}

private extension CGImage {
    static func read(_ s: IOSurface) -> CGImage {
        CGContext(data: s.baseAddress, width: s.width, height: s.height, bitsPerComponent: 8, bytesPerRow: s.bytesPerRow,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
    }
}
