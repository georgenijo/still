import AppKit
import ImageIO
import IOSurface

@MainActor
func runTests(_ lib: Library) {
    let fm = FileManager.default
    // STILL_TEST_DIR lets the same checks run on another file system.
    let base = ProcessInfo.processInfo.environment["STILL_TEST_DIR"] ?? fm.currentDirectoryPath + "/build"
    let folder = URL(fileURLWithPath: base).appendingPathComponent("Samples")
    try? fm.removeItem(at: folder)
    precondition(lib.marks.entries.isEmpty, "Old test marks")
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
        checkDecoding()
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

        await checkSafety(app, lib, folder.appendingPathComponent("Safety"), finish)
        lib.open(folder)
        await settle()
        precondition(names() == all && !lib.failed)
        await checkMarks(app, lib, folder, finish, settle, snapshot)
        precondition(names() == all && lib.filter == .all)
        await checkCompare(app, lib, folder, finish, settle, snapshot)
        precondition(names() == all && !lib.comparing)
        await checkSimilar(app, lib, folder, finish, settle, snapshot)
        precondition(names() == all && lib.filter == .all)

        // Real clicks and menu shortcuts. These need the window on screen: STILL_TEST_WINDOW=1.
        if StillApp.showsTests {
        @MainActor func find<T: NSView>(_ type: T.Type, _ view: NSView) -> T? { view as? T ?? view.subviews.reduce(nil) { $0 ?? find(type, $1) } }
        @MainActor func click(_ view: NSView, _ point: CGPoint, count: Int = 1, _ flags: NSEvent.ModifierFlags = []) async {
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
            }
            precondition(NSApp.isActive && window.isKeyWindow, "Another app came to the front during the test. Try again.")
            NSApp.postEvent(event(.leftMouseDown), atStart: false)
            NSApp.postEvent(event(.leftMouseUp), atStart: false)
            try? await Task.sleep(for: .milliseconds(150))
        }
        @MainActor func shortcut(_ key: String, _ flags: NSEvent.ModifierFlags = .command) -> Bool {
            NSApp.mainMenu!.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!)
        }
        // macOS ignores the first click on a window that isn't in front.
        for _ in 0..<20 where !(NSApp.isActive && window.isKeyWindow) {
            NSRunningApplication.current.activate(options: .activateAllWindows)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .milliseconds(100))
        }
        precondition(NSApp.isActive && window.isKeyWindow, "The test window couldn't come to the front. Leave the Mac alone for a few seconds and try again.")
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
        precondition(lib.index == 6 && lib.zoom == 1, "index \(lib.index), zoom \(lib.zoom), in front \(NSApp.isActive && window.isKeyWindow)")

        // The mark button on the photo, and the filter shortcuts.
        // Pick is always the leftmost button, wherever the real pointer happens to be.
        lib.mark(.pick)
        lib.select(6)
        await settle()
        precondition(lib.picks == 1 && shortcut("2") && lib.filter == .picks && lib.files.count == 1)
        precondition(shortcut("1") && lib.filter == .all && lib.index == 6)
        await settle()
        await click(find(StageView.self, window.contentView!)!, CGPoint(x: 55, y: 30))
        precondition(lib.picks == 0 && lib.index == 6, "picks \(lib.picks), index \(lib.index)")
        precondition(shortcut("z"))
        await finish()
        precondition(lib.picks == 1)
        lib.mark(nil)

        // Comparing: a click chooses a photo, its button marks it, and a double-click zooms them all.
        lib.toggleGrid()
        lib.setSelection([3, 4, 5], focus: 3)
        lib.compare()
        await settle()
        // Two above one, in reading order.
        let tiles = findAll(StageView.self, window.contentView!).sorted { (a: StageView, b: StageView) -> Bool in
            let p = a.convert(CGPoint.zero, to: nil), q = b.convert(CGPoint.zero, to: nil)
            return p.y == q.y ? p.x < q.x : p.y > q.y
        }
        precondition(tiles.count == 3)
        await click(tiles[2], CGPoint(x: 150, y: 200))
        precondition(lib.comparing && lib.index == 5, "comparing \(lib.comparing), index \(lib.index), frames \(tiles.map { $0.convert($0.bounds, to: nil) })")
        await settle()
        await click(tiles[2], CGPoint(x: 45, y: 26))
        precondition(lib.picks == 1 && lib.marks[lib.files[5]] == .pick && lib.index == 5)
        lib.mark(nil)
        await click(tiles[0], CGPoint(x: 150, y: 200))
        await click(tiles[0], CGPoint(x: 150, y: 200), count: 2)
        precondition(lib.index == 3 && lib.zoom == 2)
        precondition(tiles.allSatisfy { abs(spot($0).x - spot(tiles[0]).x) < 0.001 && abs(spot($0).y - spot(tiles[0]).y) < 0.001 })
        lib.stopComparing(toGrid: false)

        }

        lib.open(folder.appendingPathComponent("missing"))
        await settle()
        precondition(lib.files.isEmpty && lib.message != nil)
        print("Passed\(StillApp.showsTests ? ", with clicks and shortcuts" : ""): similar, blurry, compare, picks and rejects, file safety, fast decoding, scan, sorting, orientation, navigation, zoom, grid, trash, rename, copy, move, undo, unavailable folder.")
        NSApp.terminate(nil)
    }
}

@MainActor private func findAll<T: NSView>(_ type: T.Type, _ view: NSView) -> [T] { (view as? T).map { [$0] } ?? view.subviews.flatMap { findAll(type, $0) } }
/// Where the photo sits, as a share of its own size.
@MainActor private func spot(_ view: StageView) -> CGPoint {
    let p = view.picture
    return CGPoint(x: (p.position.x - view.bounds.midX) / p.bounds.width, y: (p.position.y - view.bounds.midY) / p.bounds.height)
}

@MainActor
private func checkCompare(_ app: StillApp, _ lib: Library, _ folder: URL, _ finish: @MainActor () async -> Void,
                          _ settle: @MainActor () async -> Void, _ snapshot: (String) -> Void) async {
    let wide = CGSize(width: 3, height: 2), tall = CGSize(width: 2, height: 3), space = CGSize(width: 1400, height: 900)
    precondition(Compare.columns([wide, wide], in: space) == 2 && Compare.columns([wide, wide, wide, wide], in: space) == 2)
    precondition(Compare.columns([tall, tall, tall], in: space) == 3 && Compare.columns([wide, wide], in: CGSize(width: 600, height: 900)) == 1)
    @MainActor func press(_ code: UInt16, _ text: String = "") { precondition(app.handle(code, text)) }
    @MainActor func views() -> [StageView] { findAll(StageView.self, app.window.contentView!) }
    app.window.setContentSize(NSSize(width: 1200, height: 760))

    // From one photo: this and the next. Marks and arrows stay inside the pair.
    lib.select(2)
    press(0, "c")
    precondition(lib.comparing && lib.selected == [2, 3] && lib.index == 2)
    await settle()
    precondition(lib.tiles.count == 2 && lib.tiles.values.allSatisfy { !$0.preview } && views().count == 2 && lib.photo != nil)
    press(0, "x")
    precondition(lib.index == 2 && lib.rejects == 1 && lib.comparing)
    lib.undo()
    await finish()
    precondition(lib.index == 2 && lib.rejects == 0 && lib.comparing)
    press(124); precondition(lib.index == 3)
    press(124); precondition(lib.index == 2)
    press(123); precondition(lib.index == 3)

    // Zoom and pan are shared, and moving past the edge doesn't build up.
    press(0, "z")
    await settle()
    let scroll = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 40, wheel2: 60, wheel3: 0)!)!
    let pair = views()
    pair[0].scrollWheel(with: scroll)
    precondition(abs(spot(pair[0]).x) > 0.01 && abs(spot(pair[0]).x - spot(pair[1]).x) < 0.001 && abs(spot(pair[0]).y - spot(pair[1]).y) < 0.001)
    for _ in 0..<40 { pair[1].scrollWheel(with: scroll) }
    precondition(abs(spot(pair[0]).x) <= 0.5 && abs(spot(pair[0]).x - spot(pair[1]).x) < 0.001)
    snapshot("compare-zoom")
    press(53)
    precondition(lib.zoom == 1 && lib.comparing)
    await settle()
    precondition(views().allSatisfy { abs(spot($0).x) < 0.001 })
    // Trashing one leaves the other on screen by itself. Undo brings it back.
    let kept = lib.files[2].path, gone = lib.current!.path
    press(51)
    precondition(!lib.comparing && lib.current?.path == kept && lib.tiles.isEmpty)
    await finish()
    lib.undo()
    await finish()
    precondition(lib.current?.path == gone && lib.files.count == 26 && !lib.comparing)
    lib.select(25)
    press(0, "c")
    precondition(lib.selected == [24, 25] && lib.index == 25)
    press(53)
    precondition(!lib.comparing && !lib.grid && lib.selected == [25])

    // From the grid, up to four. Leaving returns to the same selection.
    lib.toggleGrid()
    lib.setSelection(IndexSet(0...4), focus: 0)
    press(0, "c")
    precondition(!lib.comparing && lib.grid && lib.toast?.text.contains("4") == true)
    lib.setSelection([1, 4, 8, 12], focus: 4)
    press(0, "c")
    precondition(lib.comparing && !lib.grid && lib.index == 4)
    await settle()
    lib.mark(.pick)
    await settle()
    precondition(views().count == 4 && lib.tiles.count == 4)
    snapshot("compare")
    lib.mark(nil)
    press(51)
    precondition(lib.comparing && lib.selected == [1, 7, 11])
    await finish()
    lib.undo()
    await finish()
    precondition(lib.comparing && lib.selected == [1, 4, 8, 12] && lib.index == 4)
    await settle()
    precondition(lib.tiles.count == 4)
    // A rescan and a new order keep the same photos.
    let paths = Set(lib.compared.map(\.path))
    lib.sort(by: .newest)
    precondition(Set(lib.compared.map(\.path)) == paths)
    lib.sort(by: .name)
    lib.open(folder)
    await settle()
    precondition(lib.comparing && lib.selected == [1, 4, 8, 12])
    press(53)
    precondition(lib.grid && !lib.comparing && lib.selected == [1, 4, 8, 12])
    press(0, "c"); press(36)
    precondition(!lib.grid && !lib.comparing && lib.selected.count == 1)
    // Under a filter, a photo that stops matching drops out of the comparison.
    lib.show(.unmarked)
    lib.toggleGrid()
    lib.setSelection([0, 1, 2], focus: 0)
    press(0, "c"); press(0, "x")
    precondition(lib.comparing && lib.selected == [0, 1] && lib.current?.name == "Frame 2.jpg")
    press(0, "x")
    precondition(!lib.comparing && lib.current?.name == "Frame 3.jpg")
    lib.show(.all)

    // An unreadable file and one of another shape.
    let odd = folder.appendingPathComponent("Odd")
    try! FileManager.default.createDirectory(at: odd, withIntermediateDirectories: true)
    try! FileManager.default.copyItem(at: folder.appendingPathComponent("Frame 1.jpg"), to: odd.appendingPathComponent("1.jpg"))
    try! Data("not a photo".utf8).write(to: odd.appendingPathComponent("2.jpg"))
    lib.open(odd)
    await settle()
    lib.select(0)
    press(0, "c")
    await settle()
    precondition(lib.comparing && lib.unreadable == [lib.files[1].id] && lib.tiles.count == 1)
    press(124)
    precondition(lib.current?.name == "2.jpg" && lib.photo == nil)
    lib.open(folder)
    precondition(!lib.comparing)
    try! FileManager.default.removeItem(at: odd)
    for path in lib.marks.entries.keys { lib.marks.restore(nil, path) }
    lib.marks.flush()
    lib.undos = []
    lib.open(folder)
    await settle()
}

/// Draws scenes that differ, bursts of the same scene, copies, and blurred versions, then checks what is found.
@MainActor
private func checkSimilar(_ app: StillApp, _ lib: Library, _ folder: URL, _ finish: @MainActor () async -> Void,
                          _ settle: @MainActor () async -> Void, _ snapshot: (String) -> Void) async {
    let fm = FileManager.default, dir = folder.appendingPathComponent("Alike")
    try! fm.createDirectory(at: dir.appendingPathComponent("Copies"), withIntermediateDirectories: true)
    let w = 1200, h = 800, space = CGColorSpace(name: CGColorSpace.sRGB)!
    func scene(_ seed: Int, shift: CGFloat = 0) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        var state = UInt64(seed * 7919 + 1)
        func random() -> CGFloat { state = state &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(state >> 33) / CGFloat(1 << 31) }
        for i in 0..<70 {
            ctx.setFillColor(CGColor(srgbRed: random(), green: random(), blue: random(), alpha: 1))
            let size = i < 12 ? 500 * random() + 200 : 130 * random() + 20
            ctx.fill(CGRect(x: random() * 1300 - 150 + shift, y: random() * 900 - 150, width: size, height: size * (0.4 + random())))
        }
        return ctx.makeImage()!
    }
    func blurred(_ image: CGImage, _ amount: Double) -> CGImage {
        let input = CIImage(cgImage: image)
        return CIContext().createCGImage(input.clampedToExtent().applyingGaussianBlur(sigma: amount), from: input.extent)!
    }
    func small(_ image: CGImage) -> CGImage {
        let ctx = CGContext(data: nil, width: 480, height: 320, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 480, height: 320))
        return ctx.makeImage()!
    }
    func save(_ image: CGImage, _ name: String, minute: Double) {
        let url = dir.appendingPathComponent(name)
        let out = CGImageDestinationCreateWithURL(url as CFURL, (name.hasSuffix("png") ? "public.png" : "public.jpeg") as CFString, 1, nil)!
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        CGImageDestinationFinalize(out)
        try! fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + minute * 60)], ofItemAtPath: url.path)
    }
    // Ten scenes, all shot in the same minute.
    for i in 0..<10 { save(scene(i), "A\(i).jpg", minute: Double(i) * 0.05) }
    // A burst with a little movement, where the middle one is sharpest. One shot has a second file, as RAW and JPEG pairs do.
    save(blurred(scene(20), 0.5), "B1.jpg", minute: 60)
    save(scene(20, shift: 6), "B2.jpg", minute: 60.05)
    save(scene(20, shift: 6), "B2.png", minute: 60.05)
    save(blurred(scene(20, shift: 12), 0.7), "B3.jpg", minute: 60.1)
    // A smaller copy made much later, and one badly out of focus.
    save(small(scene(3)), "Copies/A3 small.jpg", minute: 90000)
    save(blurred(scene(30), 14), "C.jpg", minute: 200)
    save(blurred(scene(31), 0.8), "D.jpg", minute: 300)

    try? fm.removeItem(at: LookCache.standard.file)
    lib.open(dir)
    await settle()
    let total = lib.all.count
    precondition(total == 17, "\(total)")
    @MainActor func search(_ filter: Filter) async {
        lib.show(filter)
        for _ in 0..<600 where lib.analysis != nil { try? await Task.sleep(for: .milliseconds(20)) }
        precondition(lib.analysis == nil)
    }
    @MainActor func shown() -> [String] { lib.files.map(\.name) }
    // Leaving part way through is harmless.
    lib.show(.similar)
    precondition(lib.analysis != nil && lib.files.isEmpty)
    lib.show(.all)
    await settle()
    precondition(lib.analysis == nil && lib.files.count == total)

    await search(.similar)
    precondition(shown() == ["A3.jpg", "A3 small.jpg", "B1.jpg", "B2.jpg", "B2.png", "B3.jpg"], "\(shown())")
    precondition(lib.groupCount == 2 && lib.grid && lib.shaded.count == 4)
    precondition(lib.sharpest.map { ($0 as NSString).lastPathComponent }.sorted().first == "A3.jpg" && lib.sharpest.count == 2)
    await settle()
    snapshot("similar")
    // Compare opens the whole group.
    lib.select(3)
    lib.compare()
    precondition(lib.selected == IndexSet(2...5))
    await settle()
    snapshot("similar-compare")
    lib.stopComparing()
    // Rejecting keeps the sharpest of each group, both files of its shot, and anything already marked.
    lib.keepSharpest()
    @MainActor func rejects() -> [String] { lib.all.filter { lib.marks[$0] == .reject }.map(\.name).sorted() }
    precondition(rejects() == ["A3 small.jpg", "B1.jpg", "B3.jpg"], "\(rejects())")
    precondition(lib.toast?.undo == true && lib.files.count == 6)
    await settle()
    snapshot("similar-kept")
    lib.undo()
    await finish()
    precondition(rejects().isEmpty)
    lib.marks.set(.pick, lib.files[2])
    lib.keepSharpest()
    precondition(rejects() == ["A3 small.jpg", "B2.jpg", "B2.png", "B3.jpg"], "\(rejects())")
    lib.undo()
    await finish()
    lib.marks.set(nil, lib.files[2])
    // With one of two gone, the other has nothing to match. Undo brings back both.
    lib.select(1)
    lib.trash()
    await finish()
    precondition(shown() == ["B1.jpg", "B2.jpg", "B2.png", "B3.jpg"] && lib.groupCount == 1)
    lib.undo()
    await finish()
    precondition(lib.files.count == 6)
    lib.rename(lib.files[0], to: "Renamed")
    await finish()
    precondition(lib.files.count == 6 && shown().contains("Renamed.jpg"))
    lib.undo()
    await finish()

    await search(.blurry)
    precondition(shown() == ["C.jpg"], "\(shown()) \(lib.all.map { ($0.name, lib.looks[$0.id]?.focus ?? -1) })")
    lib.show(.all)
    // The next launch reuses what was learned, and an unreadable cache is ignored.
    for _ in 0..<100 where LookCache.standard.read().count < total { try? await Task.sleep(for: .milliseconds(20)) }
    let saved = LookCache.standard.read()
    precondition(lib.all.allSatisfy { saved[$0.id] == lib.looks[$0.id] } && !saved.isEmpty)
    let junk = LookCache(file: URL(fileURLWithPath: "build/junk.plist"))
    try! Data("junk".utf8).write(to: junk.file)
    precondition(junk.read().isEmpty)
    // Nearly blank photos aren't all copies of each other.
    let ctx = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let blank = Look(ctx.makeImage()!)!
    precondition(!blank.resembles(blank, close: true) && blank.focus == nil)

    lib.undos = []
    for path in lib.marks.entries.keys { lib.marks.restore(nil, path) }
    lib.marks.flush()
    try! fm.removeItem(at: dir)
    lib.open(folder)
    await settle()
    await search(.similar)
    lib.show(.all)
    if lib.grid { lib.toggleGrid() }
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
    static func read(_ s: IOSurface, _ space: CFString = CGColorSpace.sRGB) -> CGImage {
        CGContext(data: s.baseAddress, width: s.width, height: s.height, bitsPerComponent: 8, bytesPerRow: s.bytesPerRow,
                  space: CGColorSpace(name: space)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
    }
}

/// Situations where a photo could be lost, overwritten, or acted on by mistake.
@MainActor
private func checkSafety(_ app: StillApp, _ lib: Library, _ dir: URL, _ finish: @MainActor () async -> Void) async {
    let fm = FileManager.default
    let sample = try! Data(contentsOf: dir.deletingLastPathComponent().appendingPathComponent("Frame 1.jpg"))
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    func write(_ names: String...) { for name in names { try! sample.write(to: URL(fileURLWithPath: path(name))) } }
    func exists(_ name: String) -> Bool { fm.fileExists(atPath: path(name)) }
    @MainActor func names() -> [String] { lib.files.map(\.name) }
    @MainActor func reopen() async {
        lib.undos = []
        lib.open(dir.appendingPathComponent("none"))
        lib.open(dir)
        while lib.busy { try? await Task.sleep(for: .milliseconds(5)) }
    }
    try! fm.createDirectory(at: dir.appendingPathComponent("Other"), withIntermediateDirectories: true)
    write("1.jpg", "2.jpg", "3.jpg", "4.jpg", "5.jpg", "6.jpg")
    try! Data("<svg/>".utf8).write(to: URL(fileURLWithPath: path("drawing.svg")))
    await reopen()
    precondition(names() == ["1.jpg", "2.jpg", "3.jpg", "4.jpg", "5.jpg", "6.jpg"])

    // A finished rename or move leaves the user where they went.
    lib.rename(lib.files[0], to: "9")
    lib.select(4)
    await finish()
    precondition(lib.current?.name == "5.jpg" && names().last == "9.jpg")
    lib.undo()
    lib.select(2)
    await finish()
    precondition(lib.current?.name == "4.jpg" && names().first == "1.jpg")
    lib.select(0)
    lib.send(to: path("Other"), copy: false)
    precondition(lib.current?.name == "2.jpg")
    lib.toggleGrid()
    lib.setSelection([1, 2, 3], focus: 3)
    await finish()
    precondition(lib.targets.map(\.name) == ["3.jpg", "4.jpg", "5.jpg"], "\(lib.targets.map(\.name))")
    lib.undo()
    lib.setSelection([2, 3], focus: 3)
    await finish()
    precondition(lib.targets.map(\.name) == ["4.jpg", "5.jpg"] && exists("1.jpg"), "\(lib.targets.map(\.name))")
    // Shift extends from the last ⌘-clicked photo.
    lib.setSelection([0], focus: 0)
    lib.setSelection([0, 3], focus: 3)
    lib.extend(to: 5)
    precondition(lib.selected == [3, 4, 5])
    lib.openSelected()

    // Holding Delete, with or without ⌘, does nothing more. Keys with no use are passed on.
    func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], held: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: app.window.windowNumber, context: nil,
                         characters: "", charactersIgnoringModifiers: "", isARepeat: held, keyCode: code)!
    }
    precondition(app.key(press(51, .command, held: true)) && app.key(press(51, held: true)) && !app.key(press(51, .command)))
    precondition(!app.key(press(36)))
    await finish()
    precondition(lib.files.count == 6)

    // An undo that can no longer work doesn't block the ones before it.
    lib.rename(lib.files[0], to: "7")
    await finish()
    lib.select(0)
    lib.trash()
    await finish()
    try! fm.removeItem(atPath: lib.undos.last!.moves[0].to)
    lib.undo()
    await finish()
    precondition(lib.toast?.problem == true && lib.undos.count == 1)
    lib.undo()
    await finish()
    precondition(exists("1.jpg") && !exists("7.jpg") && lib.undos.isEmpty)
    // Undo leaves a different file alone.
    write("2.jpg")
    await reopen()
    lib.select(0)
    lib.send(to: path("Other"), copy: false)
    await finish()
    try! fm.removeItem(atPath: path("Other/1.jpg"))
    try! Data("else".utf8).write(to: URL(fileURLWithPath: path("Other/1.jpg")))
    lib.undo()
    await finish()
    precondition(!exists("1.jpg") && exists("Other/1.jpg") && lib.undos.isEmpty)
    try! fm.removeItem(atPath: path("Other/1.jpg"))

    // Files that belong to a photo go with it, unless another photo still needs them.
    write("P.jpg", "P.png", "P.xmp", "P.jpg.xmp", "P.mov", "Other/P.jpg")
    await reopen()
    lib.select(lib.files.firstIndex { $0.path == path("P.jpg") }!)
    lib.trash()
    await finish()
    precondition(!exists("P.jpg") && !exists("P.jpg.xmp") && exists("P.xmp") && exists("P.png") && exists("P.mov"))
    lib.undo()
    await finish()
    precondition(exists("P.jpg") && exists("P.jpg.xmp"))
    lib.rename(lib.files.first { $0.path == path("P.jpg") }!, to: "Q")
    await finish()
    precondition(["Q.jpg", "Q.png", "Q.xmp", "Q.jpg.xmp", "P.mov"].allSatisfy(exists) && !exists("P.jpg"))
    lib.undo()
    await finish()
    precondition(["P.jpg", "P.png", "P.xmp", "P.jpg.xmp"].allSatisfy(exists) && !exists("Q.jpg"))
    lib.send(lib.files.filter { $0.name.hasPrefix("P.") && !$0.path.contains("Other") }, to: path("Other"), copy: false)
    await finish()
    precondition(["P 2.jpg", "P 2.png", "P 2.xmp", "P 2.jpg.xmp", "P.jpg"].allSatisfy { exists("Other/" + $0) } && !exists("P.xmp") && exists("P.mov"))
    lib.undo()
    await finish()
    precondition(["P.jpg", "P.png", "P.xmp", "P.jpg.xmp", "Other/P.jpg"].allSatisfy(exists))

    // Never replace a file another program creates at the same moment.
    let trials = 400
    func race() -> Int {
        var lost = 0
        for i in 0..<trials {
            let from = dir.appendingPathComponent("from").path, to = dir.appendingPathComponent("race \(i)").path
            try! Data("mine".utf8).write(to: URL(fileURLWithPath: from))
            let group = DispatchGroup()
            nonisolated(unsafe) var theirs = false
            DispatchQueue.global().async(group: group) {
                let f = Darwin.open(to, O_CREAT | O_EXCL | O_WRONLY, 0o600)
                if f >= 0 { theirs = Darwin.write(f, "theirs", 6) == 6; close(f) }
            }
            try? FileWork.move(from, to: to)
            group.wait()
            if theirs && (try? String(contentsOfFile: to, encoding: .utf8)) != "theirs" { lost += 1 }
            unlink(from)
            unlink(to)
        }
        return lost
    }
    let lost = race()
    precondition(lost == 0, "\(lost) of \(trials) overwritten")

    // Changes made while a scan is running survive its results.
    for i in 0..<300 { write("many \(i).jpg") }
    lib.open(dir)
    for item in lib.files.prefix(3) { lib.rename(item, to: "early " + item.name) }
    await finish()
    while lib.busy { try? await Task.sleep(for: .milliseconds(5)) }
    precondition(names().count { $0.hasPrefix("early") } == 3 && Set(names()).count == lib.files.count - 1)

    // Moves to another drive: whole, undoable, and nothing left behind on failure.
    if let other = ProcessInfo.processInfo.environment["STILL_TEST_OTHER"] {
        let from = path("P.jpg")
        let there = FileWork.send([from], to: other, copying: false)
        precondition(there.failed.isEmpty && !exists("P.jpg") && (try! Data(contentsOf: URL(fileURLWithPath: other + "/P.jpg"))) == sample)
        precondition(FileWork.restore(there.moves).0.failed.isEmpty && (try! Data(contentsOf: URL(fileURLWithPath: from))) == sample)
        chflags(from, UInt32(UF_IMMUTABLE))
        precondition(FileWork.send([from], to: other, copying: false).failed.count == 1 && exists("P.jpg"))
        precondition(FileWork.send([from], to: other, copying: true).failed.isEmpty && fm.fileExists(atPath: other + "/P.jpg"))
        chflags(from, 0)
        unlink(other + "/P.jpg")
        unlink(other + "/P.jpg.xmp")
        chmod(dir.path, 0o555)
        // exFAT ignores permissions, so there is nothing to test when the folder is the source there.
        if access(dir.path, W_OK) != 0 {
            precondition(FileWork.send([from], to: other, copying: false).failed.count == 1 && exists("P.jpg"))
        }
        chmod(dir.path, 0o755)
        precondition(try! fm.contentsOfDirectory(atPath: other).allSatisfy { !$0.hasPrefix("P") && !$0.hasSuffix(".partial") })
        print("Passed: moves between drives.")
    }
    lib.open(dir.appendingPathComponent("none"))
    try! fm.removeItem(at: dir)
}

/// The fast JPEG path must match ImageIO, and hand anything unusual back to it.
private func checkDecoding() {
    func picture(_ w: Int, _ h: Int, _ space: CFString) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: space)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4, d = Double(x), e = Double(y)
            p[i] = UInt8(128 + 90 * sin(d / 61 + e / 90)); p[i + 1] = UInt8(128 + 90 * sin(d / 97 - e / 45)); p[i + 2] = UInt8(128 + 80 * cos(e / 70)) } }
        return ctx.makeImage()!
    }
    func difference(_ a: CGImage, _ b: CGImage) -> Double {
        func bytes(_ i: CGImage) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: i.width * i.height * 4)
            CGContext(data: &out, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
            return out
        }
        let x = bytes(a), y = bytes(b)
        return zip(x, y).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(x.count)
    }
    let file = URL(fileURLWithPath: "build/decode.jpg")
    for (w, h, space, progressive) in [(1600, 1200, CGColorSpace.sRGB, false), (1600, 1200, CGColorSpace.displayP3, false), (1601, 1203, CGColorSpace.sRGB, false), (1600, 1200, CGColorSpace.sRGB, true)] {
        let out = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(out, picture(w, h, space), [kCGImageDestinationLossyCompressionQuality: 0.9, kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: progressive]] as CFDictionary)
        CGImageDestinationFinalize(out)
        let data = try! Data(contentsOf: file)
        let expected = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil)!
        let plain = w % 16 == 0 && !progressive
        precondition(JPEG.suits(data, w, h) == plain, "\(w) \(progressive)")
        let photo = Photo.full(file.path)!
        let error = difference(CGImage.read(photo.levels[0] as! IOSurface, space), expected)
        precondition(error < (space == CGColorSpace.sRGB ? 0.05 : 1) && !photo.damaged, "\(w) \(space) off by \(error)")
        if plain {
            precondition(JPEG.decode(data, w, h) != nil, "decoder unavailable")
            try! data.prefix(data.count / 2).write(to: file)
            let cut = Photo.full(file.path); precondition(cut?.damaged ?? true, "truncated file not noticed")
        }
    }
}

@MainActor
private func checkMarks(_ app: StillApp, _ lib: Library, _ folder: URL, _ finish: @MainActor () async -> Void,
                        _ settle: @MainActor () async -> Void, _ snapshot: (String) -> Void) async {
    @MainActor func press(_ key: String) { precondition(app.handle(0, key)) }
    func mark(_ name: String) -> Mark? { MainActor.assumeIsolated { lib.marks[lib.all.first { $0.name == name }!] } }
    let total = lib.all.count
    // Marking moves on, repeating a mark clears it, and undo steps back.
    lib.select(0)
    press("p"); press("x"); press("x"); press("p")
    precondition(lib.index == 4 && lib.picks == 2 && lib.rejects == 2 && mark("Frame 1.jpg") == .pick && mark("Frame 2.jpg") == .reject)
    lib.undo()
    await finish()
    precondition(lib.index == 3 && lib.picks == 1 && mark("Frame 4.jpg") == nil)
    lib.select(0)
    press("p")
    precondition(lib.index == 0 && lib.picks == 0)
    press("p")
    precondition(lib.index == 1 && lib.picks == 1)
    lib.select(total - 1)
    press("p")
    precondition(lib.index == total - 1 && lib.picks == 2)
    press("u")
    precondition(lib.picks == 1)
    // A held key marks once.
    let held = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: app.window.windowNumber, context: nil,
                                characters: "x", charactersIgnoringModifiers: "x", isARepeat: true, keyCode: 7)!
    precondition(app.key(held) && lib.rejects == 2)
    lib.select(1)
    await settle()
    snapshot("marked")

    // Filters: a photo that stops matching leaves, and the next takes its place.
    lib.show(.unmarked)
    precondition(lib.files.count == total - 3 && lib.current?.name == "Frame 4.jpg")
    press("x")
    precondition(lib.current?.name == "Frame 5.jpg" && lib.rejects == 3)
    lib.show(.picks)
    precondition(lib.files.map(\.name) == ["Frame 1.jpg"])
    press("u")
    precondition(lib.files.isEmpty && lib.all.count == total && lib.targets.isEmpty)
    lib.trash()
    press("x")
    lib.step(1)
    await finish()
    precondition(lib.all.count == total && lib.rejects == 3)
    lib.undo()
    await finish()
    precondition(lib.current?.name == "Frame 1.jpg" && lib.picks == 1)
    lib.show(.all)
    // Several from the grid.
    lib.toggleGrid()
    lib.setSelection([6, 7, 8], focus: 8)
    press("p")
    precondition(lib.grid && lib.picks == 4 && lib.selected == [6, 7, 8])
    await settle()
    snapshot("marked-grid")
    lib.undo()
    await finish()
    precondition(lib.picks == 1 && lib.selected == [6, 7, 8])

    // Marks follow a rename and a trip to the Trash, and survive a restart.
    lib.openSelected()
    lib.rename(lib.all.first { $0.name == "Frame 1.jpg" }!, to: "Best")
    await finish()
    precondition(mark("Best.jpg") == .pick && lib.picks == 1)
    lib.undo()
    await finish()
    precondition(mark("Frame 1.jpg") == .pick)
    lib.show(.rejects)
    await settle()
    snapshot("rejects")
    lib.trashRejects(ask: false)
    await finish()
    precondition(lib.all.count == total - 3 && lib.rejects == 0 && lib.files.isEmpty && lib.picks == 1)
    lib.undo()
    await finish()
    precondition(lib.all.count == total && lib.rejects == 3 && lib.files.count == 3)
    lib.marks.flush()
    let saved = MarkStore.standard()
    precondition(saved.entries == lib.marks.entries && saved.entries.count >= 4)
    // A different photo with the same path doesn't inherit a mark.
    let item = lib.files[0]
    let data = try! Data(contentsOf: item.url)
    let date = try! FileManager.default.attributesOfItem(atPath: item.path)[.modificationDate]!
    try! (data + Data([0])).write(to: item.url)
    lib.show(.all)
    lib.open(folder)
    await settle()
    precondition(mark(item.name) == nil && lib.rejects == 2)
    try! data.write(to: item.url)
    try! FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: item.path)
    for path in lib.marks.entries.keys { lib.marks.restore(nil, path) }
    lib.marks.flush()
    // A damaged file is set aside, not overwritten.
    let bad = URL(fileURLWithPath: "build/marks-test.json")
    try! Data("oops".utf8).write(to: bad)
    precondition(MarkStore(bad).entries.isEmpty)
    let aside = try! FileManager.default.contentsOfDirectory(atPath: "build").filter { $0.hasPrefix("marks-test.damaged") }
    precondition(aside.count == 1)
    aside.forEach { try? FileManager.default.removeItem(atPath: "build/" + $0) }
    lib.undos = []
    lib.open(folder)
    await settle()
}
