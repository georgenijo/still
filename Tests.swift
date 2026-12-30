import AVFoundation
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
    precondition(lib.marks.entries.isEmpty && lib.edits.entries.isEmpty, "Old test marks or edits")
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
        checkDirect()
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
        await settle()
        checkDarkroom(window)
        checkCrop()
        checkAuto()
        await checkFind(app, lib, folder, finish, settle, snapshot)
        await checkMoving(lib, folder, settle)
        checkShot()
        await checkPlaying(app, lib, folder, settle, snapshot)
        precondition(names() == all && lib.find == nil)
        await checkEditing(app, lib, folder, finish, settle, snapshot)
        precondition(names() == all && !lib.editing && lib.edits.entries.isEmpty)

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

        // The slideshow fills the screen and gives the window back.
        lib.select(2)
        lib.pace = 0.4
        app.startPlaying()
        for _ in 0..<100 where !window.styleMask.contains(.fullScreen) || lib.index < 3 { try? await Task.sleep(for: .milliseconds(50)) }
        precondition(lib.playing && window.styleMask.contains(.fullScreen) && lib.index >= 3)
        try? await Task.sleep(for: .seconds(1.5))
        app.endPlaying()
        for _ in 0..<100 where window.styleMask.contains(.fullScreen) { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .seconds(1))
        precondition(!lib.playing && !window.styleMask.contains(.fullScreen))
        // Stopped before it has finished opening, it still doesn't stay full screen.
        app.startPlaying()
        app.endPlaying()
        try? await Task.sleep(for: .seconds(3))
        precondition(!lib.playing && !window.styleMask.contains(.fullScreen), "stuck in full screen")
        lib.pace = 5
        window.makeKeyAndOrderFront(nil)
        await settle()

        // Typing a search: letters and ⌘Delete go to the text, never to the photos.
        @MainActor func type(_ text: String, _ code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) async {
            precondition(NSApp.isActive && window.isKeyWindow, "Another app came to the front during the test. Try again.")
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                NSApp.postEvent(NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
        lib.select(4)
        precondition(shortcut("f"))
        await settle()
        for key in ["x", "p"] { await type(key) }
        precondition(lib.find == "xp" && lib.files.isEmpty && lib.picks == 0 && lib.rejects == 0, "find \(lib.find ?? "nil"), rejects \(lib.rejects)")
        await type("\u{7f}", 51, .command)
        precondition(lib.all.count == 26 && lib.undos.last?.verb != "Trash" && fm.fileExists(atPath: folder.path + "/Frame 5.jpg"))
        lib.search("")
        await settle()
        for key in ["2", "4"] { await type(key) }
        precondition(names() == ["Frame 24.jpg"], "\(lib.find ?? "nil") \(names())")
        await type("\u{1b}", 53)
        precondition(lib.find == nil && lib.files.count == 26, "\(lib.find ?? "nil")")
        await settle()
        await type("x")
        precondition(lib.rejects == 1, "Keys should reach the photos again")
        lib.undo()
        await finish()

        // Dragging a slider is one undo step. Dragging a corner of the crop frame changes just that corner.
        @MainActor func drag(_ view: NSView, _ from: CGPoint, _ to: CGPoint) async {
            precondition(NSApp.isActive && window.isKeyWindow, "Another app came to the front during the test. Try again.")
            for step in 0...12 {
                let t = CGFloat(max(0, min(10, step - 1))) / 10, type: NSEvent.EventType = step == 0 ? .leftMouseDown : step == 12 ? .leftMouseUp : .leftMouseDragged
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: view.convert(CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t), to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
                try? await Task.sleep(for: .milliseconds(16))
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        lib.select(3)
        lib.toggleEditing()
        await settle()
        let undos = lib.undos.count, content = window.contentView!
        // The first slider: its panel is 236 wide with 18 of padding, under a 54 point header.
        let bar = CGPoint(x: content.bounds.width - 118, y: content.bounds.height - 54 - 81)
        let flip = content.isFlipped
        let knob = CGPoint(x: bar.x, y: flip ? content.bounds.height - bar.y : bar.y)
        await drag(content, knob, CGPoint(x: knob.x + 60, y: knob.y))
        precondition(lib.edit(lib.files[3]).exposure > 0.3 && lib.undos.count == undos + 1, "exposure \(lib.edit(lib.files[3]).exposure), undos \(lib.undos.count - undos)")
        precondition(shortcut("z"))
        await finish()
        precondition(lib.edits.entries.isEmpty)
        lib.beginCrop()
        await settle()
        let board = find(StageView.self, content)!, shape = lib.uncroppedSize!
        let fit = min((board.bounds.width - 52) / shape.width, (board.bounds.height - 52) / shape.height)
        let corner = CGPoint(x: board.bounds.midX + shape.width * fit / 2, y: board.bounds.midY + shape.height * fit / 2)
        await drag(board, corner, CGPoint(x: corner.x - shape.width * fit / 4, y: corner.y - shape.height * fit / 2))
        let cut = lib.draft!
        precondition(abs(cut.minX) < 0.01 && abs(cut.maxX - 0.75) < 0.02 && abs(cut.minY - 0.5) < 0.02 && abs(cut.maxY - 1) < 0.01, "\(cut)")
        // STILL_TEST_HOLD leaves a cropped, turned photo up for a moment, to look at on a real screen.
        if ProcessInfo.processInfo.environment["STILL_TEST_HOLD"] != nil {
            lib.endCrop(keep: true)
            try? await Task.sleep(for: .seconds(6))
            lib.rotate(1)
            lib.adjust(\.saturation, -1)
            try? await Task.sleep(for: .seconds(6))
            lib.resetEdits()
        }
        lib.endCrop(keep: false)
        precondition(lib.edits.entries.isEmpty)
        // Time from a slider change to the finished frame.
        var times = [Double]()
        lib.slide(true)
        for i in 1...60 {
            let began = Date.now
            lib.adjust(\.exposure, Float(i) / 100)
            content.layoutSubtreeIfNeeded()
            CATransaction.flush()
            times.append(Date.now.timeIntervalSince(began) * 1000)
            try? await Task.sleep(for: .milliseconds(8))
        }
        lib.slide(false)
        lib.resetEdits()
        lib.toggleEditing()
        times.sort()
        print(String(format: "Slider to frame: median %.1f ms, worst %.1f ms", times[30], times[59]))

        }

        await checkStrip(app, lib, folder, snapshot)
        await checkVideo(app, lib, folder, finish, snapshot)
        await checkCard(app, lib, folder, finish, snapshot)

        lib.open(folder.appendingPathComponent("missing"))
        await settle()
        precondition(lib.files.isEmpty && lib.message != nil)
        print("Passed\(StillApp.showsTests ? ", with clicks and shortcuts" : ""): straighten, slideshow, camera details, reopening, find, auto, moving pictures, filmstrip, videos, copying keepers, ejecting, editing, crop, export, similar, blurry, compare, picks and rejects, file safety, fast decoding, scan, sorting, orientation, navigation, zoom, grid, trash, rename, copy, move, undo, unavailable folder.")
        NSApp.terminate(nil)
    }
}

@MainActor private func findAll<T: NSView>(_ type: T.Type, _ view: NSView) -> [T] { (view as? T).map { [$0] } ?? view.subviews.flatMap { findAll(type, $0) } }
/// Where the photo sits, as a share of its own size.
@MainActor private func spot(_ view: StageView) -> CGPoint {
    let p = view.holder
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

private func canvas(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    draw(ctx)
    return ctx.makeImage()!
}
/// Colors at points given as shares from the top left.
private func sample(_ image: CGImage, _ points: [CGPoint], _ space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) -> [[Int]] {
    let w = image.width, h = image.height
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
    return points.map { point in
        let i = (min(h - 1, Int(point.y * CGFloat(h))) * w + min(w - 1, Int(point.x * CGFloat(w)))) * 4
        return (0..<3).map { Int(p[i + $0]) }
    }
}

/// Turning, cropping and color, on screen and in the finished image.
@MainActor
private func checkDarkroom(_ window: NSWindow) {
    // Sixteen patches, so every turn and crop looks different.
    let patches = canvas(320, 240) { ctx in
        for y in 0..<4 { for x in 0..<4 {
            ctx.setFillColor(CGColor(srgbRed: CGFloat(x) / 3, green: CGFloat(y) / 3, blue: (x + y) % 2 == 0 ? 0.2 : 0.8, alpha: 1))
            ctx.fill(CGRect(x: x * 80, y: y * 60, width: 80, height: 60))
        } }
    }
    // The app's own photo view, so this sees exactly what the app draws.
    let view = findAll(StageView.self, window.contentView!)[0]
    let crop = CGRect(x: 0.25, y: 0, width: 0.75, height: 0.5)
    for camera in 1...8 {
        let path = "build/turned.png"
        let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(out, patches, [kCGImagePropertyOrientation: camera] as CFDictionary)
        CGImageDestinationFinalize(out)
        let photo = Photo.full(path)!, upright = Photo.small(path, limit: 320)!
        for turns in 0..<4 {
            let edits = Edits(turns: turns, crop: crop)
            // What it should look like: the upright picture turned by hand, then sampled inside the crop.
            let points = [(0.2, 0.3), (0.5, 0.3), (0.85, 0.3), (0.2, 0.8), (0.5, 0.8), (0.85, 0.8)].map { CGPoint(x: $0.0, y: $0.1) }
            let want = sample(upright, points.map { p in
                var q = CGPoint(x: crop.minX + p.x * crop.width, y: crop.minY + p.y * crop.height)
                for _ in 0..<turns { q = CGPoint(x: q.y, y: 1 - q.x) }
                return q
            })
            let done = Darkroom.shared!.finish(photo.levels[0] as! IOSurface, edits, Darkroom.geometry(photo.width, photo.height, photo.orientation, edits))!
            func close(_ got: [[Int]], _ slack: Int) -> Bool { zip(got, want).allSatisfy { zip($0, $1).allSatisfy { abs($0 - $1) <= slack } } }
            precondition(close(sample(done, points), 3), "finished, camera \(camera), turns \(turns)")
            precondition(edits.size(photo) == CGSize(width: done.width, height: done.height))
            view.show(photo, id: "\(camera) \(turns)", zoom: 1, edits: edits)
            let content = window.contentView!, frame = view.convert(view.bounds, to: content), all = content.bounds.size
            let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
            content.cacheDisplay(in: content.bounds, to: rep)
            let size = edits.size(photo), scale = min(frame.width / size.width, frame.height / size.height), w = size.width * scale, h = size.height * scale
            let left = frame.midX - w / 2, top = (content.isFlipped ? frame.midY : all.height - frame.midY) - h / 2
            let seen = sample(rep.cgImage!, points.map { CGPoint(x: (left + $0.x * w) / all.width, y: (top + $0.y * h) / all.height) })
            precondition(close(seen, 12), "on screen, camera \(camera), turns \(turns): \(seen) not \(want)")
        }
    }
    // Straightening, on screen and finished, against the angle worked out by hand. No empty corners at any angle.
    let board = Photo(surfaces: patches)!
    for (tilt, turns, part) in [(Float(10), 0, Edits.whole), (-20, 0, Edits.whole), (7, 1, CGRect(x: 0.1, y: 0.2, width: 0.6, height: 0.5)), (-4, 2, CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)), (20, 3, Edits.whole)] {
        let edits = Edits(turns: turns, crop: part, tilt: tilt)
        let done = Darkroom.shared!.finish(board.levels[0] as! IOSurface, edits, Darkroom.geometry(board.width, board.height, 1, edits))!
        let whole = Darkroom.shared!.finish(board.levels[0] as! IOSurface, Edits(turns: turns), Darkroom.geometry(board.width, board.height, 1, Edits(turns: turns)))!
        let W = CGFloat(whole.width), H = CGFloat(whole.height), size = edits.size(board), angle = CGFloat(tilt) * .pi / 180
        precondition(abs(size.width - CGFloat(done.width)) <= 2 && abs(size.height - CGFloat(done.height)) <= 2 && size.width < W * part.width)
        let points = (0..<63).map { CGPoint(x: (CGFloat($0 % 9) + 0.5) / 9, y: (CGFloat($0 / 9) + 0.5) / 7) }
        // Straight back through the crop and the tilt. y runs down, so clockwise is positive.
        let c = cos(angle), n = sin(angle), wide = size.width / part.width, tall = size.height / part.height
        let origins: [CGPoint] = points.map { (p: CGPoint) -> CGPoint in
            let x: CGFloat = (part.minX + p.x * part.width - 0.5) * wide
            let y: CGFloat = (part.minY + p.y * part.height - 0.5) * tall
            let across: CGFloat = x * c + y * n, down: CGFloat = y * c - x * n
            return CGPoint(x: across / W + 0.5, y: down / H + 0.5)
        }
        precondition(origins.allSatisfy { $0.x > 0 && $0.x < 1 && $0.y > 0 && $0.y < 1 })
        // Points near the edge of a patch may fall either side of it.
        func inside(_ p: CGPoint) -> Bool {
            let x = turns % 2 == 0 ? p.x : p.y, y = turns % 2 == 0 ? p.y : p.x
            return [x, y].allSatisfy { let f = $0 * 4 - ($0 * 4).rounded(.down); return f > 0.12 && f < 0.88 }
        }
        let use = points.indices.filter { inside(origins[$0]) }, want = sample(whole, use.map { origins[$0] })
        func check(_ got: [[Int]], _ slack: Int, _ what: String) {
            precondition(use.count > 20 && zip(got, want).allSatisfy { zip($0, $1).allSatisfy { abs($0 - $1) <= slack } }, "\(what), tilt \(tilt), turns \(turns)")
        }
        check(sample(done, use.map { points[$0] }), 6, "finished")
        let edge = done.dataProvider!.data! as Data
        precondition((0..<done.height).allSatisfy { y in [0, done.width - 1].allSatisfy { edge[y * done.bytesPerRow + $0 * 4 + 3] == 255 } }, "empty corner at \(tilt)")
        view.show(board, id: "tilt \(tilt)", zoom: 1, edits: edits)
        let content = window.contentView!, frame = view.convert(view.bounds, to: content), all = content.bounds.size
        let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
        content.cacheDisplay(in: content.bounds, to: rep)
        let scale = min(frame.width / size.width, frame.height / size.height), w = size.width * scale, h = size.height * scale
        let left = frame.midX - w / 2, top = (content.isFlipped ? frame.midY : all.height - frame.midY) - h / 2
        // The arrows and mark buttons sit over the sides and the bottom left.
        let clear = use.indices.filter { let p = points[use[$0]]; return abs(p.x - 0.5) < 0.4 && p.y < 0.8 }
        let seen = sample(rep.cgImage!, clear.map { let p = points[use[$0]]; return CGPoint(x: (left + p.x * w) / all.width, y: (top + p.y * h) / all.height) })
        precondition(clear.count > 8 && zip(seen, clear.map { want[$0] }).allSatisfy { zip($0, $1).allSatisfy { abs($0 - $1) <= 14 } }, "on screen, tilt \(tilt), turns \(turns)")
    }
    // Edits saved before straightening existed still load.
    let old = Data(#"{"a.jpg":{"mark":{"exposure":0.5,"contrast":0,"highlights":0,"shadows":0,"warmth":0,"saturation":0,"turns":1,"crop":[[0,0],[0.5,1]]},"date":5,"size":6}}"#.utf8)
    let loaded = try! JSONDecoder().decode([String: EditStore.Entry].self, from: old)
    precondition(loaded["a.jpg"]?.value == Edits(exposure: 0.5, turns: 1, crop: CGRect(x: 0, y: 0, width: 0.5, height: 1)))
    let tilted = Edits(exposure: 0.1, tilt: 3.5)
    precondition(try! JSONDecoder().decode(Edits.self, from: JSONEncoder().encode(tilted)) == tilted)

    // Four quarter turns come back to the start.
    var spun = Edits(crop: crop)
    for _ in 0..<4 { spun.turn(1) }
    precondition(spun == Edits(crop: crop))
    spun.turn(-1); spun.turn(1)
    precondition(spun.turns == 0 && abs(spun.crop.minX - crop.minX) < 0.0001 && abs(spun.crop.minY - crop.minY) < 0.0001)

    // Tone, on a gray ramp and a few colors.
    let ramp = canvas(256, 8) { ctx in
        for x in 0..<256 { ctx.setFillColor(CGColor(srgbRed: CGFloat(x) / 255, green: CGFloat(x) / 255, blue: CGFloat(x) / 255, alpha: 1)); ctx.fill(CGRect(x: x, y: 0, width: 1, height: 8)) }
    }
    let across = (0..<256).map { CGPoint(x: (CGFloat($0) + 0.5) / 256, y: 0.5) }
    func develop(_ image: CGImage, _ change: (inout Edits) -> Void) -> CGImage {
        var edits = Edits()
        change(&edits)
        let surface = Photo(surfaces: image)!.levels[0] as! IOSurface, out = Photo.surface(surface.width, surface.height, surface.colorSpace!)!
        precondition(Darkroom.shared!.develop(surface, into: out, edits))
        return CGImage.read(out)
    }
    let plain = sample(ramp, across), same = sample(develop(ramp) { _ in }, across)
    precondition(zip(plain, same).allSatisfy { abs($0[0] - $1[0]) <= 1 })
    let parts: [(String, WritableKeyPath<Edits, Float>)] = [("exposure", \.exposure), ("contrast", \.contrast), ("highlights", \.highlights), ("shadows", \.shadows)]
    for (name, part) in parts {
        for amount: Float in [-1, -0.5, 0.5, 1] {
            let got = sample(develop(ramp) { $0[keyPath: part] = amount }, across)
            // Never reverses tones, and gray stays gray.
            precondition(zip(got, got.dropFirst()).allSatisfy { $1[0] >= $0[0] - 1 }, "\(name) \(amount) reverses tones")
            precondition(got.allSatisfy { abs($0[0] - $0[1]) <= 1 && abs($0[1] - $0[2]) <= 1 }, "\(name) \(amount) tints gray")
            if name != "contrast" {
                let change = got.map { $0[0] }.reduce(0, +) - plain.map { $0[0] }.reduce(0, +)
                precondition(amount > 0 ? change > 500 : change < -500, "\(name) \(amount) changed \(change)")
            }
        }
    }
    let shadows = sample(develop(ramp) { $0.shadows = 1 }, across), highlights = sample(develop(ramp) { $0.highlights = -1 }, across)
    precondition(shadows[50][0] > 75 && abs(shadows[230][0] - 230) < 4 && highlights[210][0] < 190 && abs(highlights[25][0] - 25) < 4)
    let warm = sample(develop(ramp) { $0.warmth = 1 }, across)[128], cool = sample(develop(ramp) { $0.warmth = -1 }, across)[128]
    precondition(warm[0] > 130 && warm[2] < 115 && cool[0] < 125 && cool[2] > 140, "\(warm) \(cool)")
    let color = canvas(8, 8) { $0.setFillColor(CGColor(srgbRed: 0.8, green: 0.4, blue: 0.2, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }
    let middle = [CGPoint(x: 0.5, y: 0.5)]
    let gray = sample(develop(color) { $0.saturation = -1 }, middle)[0], vivid = sample(develop(color) { $0.saturation = 1 }, middle)[0]
    precondition(gray.max()! - gray.min()! <= 1 && vivid[0] - vivid[2] > 200)
}

private func checkCrop() {
    var state: UInt64 = 7
    func random(_ low: CGFloat, _ high: CGFloat) -> CGFloat { state = state &* 6364136223846793005 &+ 1442695040888963407; return low + (high - low) * CGFloat(state >> 33) / CGFloat(1 << 31) }
    for n in 0..<4000 {
        let ratio: CGFloat? = n % 2 == 0 ? nil : random(0.3, 3)
        var start = CGRect(x: random(0, 0.4), y: random(0, 0.4), width: random(0.1, 0.6), height: random(0.1, 0.6))
        if let ratio { start = Crop.largest(ratio).applying(CGAffineTransform(scaleX: 0.7, y: 0.7)) }
        let x = Int(random(0, 2.999)) - 1, y = Int(random(0, 2.999)) - 1
        let got = Crop.drag(start, x: x, y: y, by: CGSize(width: random(-1.5, 1.5), height: random(-1.5, 1.5)), ratio: ratio)
        precondition(got.minX > -0.0001 && got.minY > -0.0001 && got.maxX < 1.0001 && got.maxY < 1.0001 && got.width > 0.01 && got.height > 0.01, "\(start) \(x) \(y) \(got)")
        if let ratio { precondition(abs(got.width / got.height - ratio) < 0.001) }
        if x > 0 { precondition(abs(got.minX - start.minX) < 0.0001) }
        if y < 0 { precondition(abs(got.maxY - start.maxY) < 0.0001) }
    }
}

@MainActor
private func checkEditing(_ app: StillApp, _ lib: Library, _ folder: URL, _ finish: @MainActor () async -> Void,
                          _ settle: @MainActor () async -> Void, _ snapshot: (String) -> Void) async {
    let fm = FileManager.default, dir = folder.appendingPathComponent("Edit"), exports = dir.appendingPathComponent("Exports")
    try! fm.createDirectory(at: exports, withIntermediateDirectories: true)
    // A portrait photo the way cameras store it: sideways, with a note to turn it.
    let scene = try! Data(contentsOf: folder.appendingPathComponent("Frame 7.jpg"))
    let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(scene as CFData, nil)!, 0, nil)!
    let shot = dir.appendingPathComponent("1.jpg")
    let out = CGImageDestinationCreateWithURL(shot as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(out, image, [kCGImagePropertyOrientation: 6, kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:06 07:08:09"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Camera"], kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"]] as CFDictionary)
    CGImageDestinationFinalize(out)
    for i in 2...4 { try! fm.copyItem(at: folder.appendingPathComponent("Frame \(i * 3).jpg"), to: dir.appendingPathComponent("\(i).jpg")) }
    let original = try! Data(contentsOf: shot)
    @MainActor func press(_ code: UInt16, _ text: String = "") { precondition(app.handle(code, text)) }
    app.window.setContentSize(NSSize(width: 1200, height: 760))
    lib.open(dir)
    await settle()
    lib.undos = []
    press(0, "e")
    precondition(lib.editing && lib.current?.name == "1.jpg" && lib.photo?.orientation == 6)

    // A whole drag is one step to undo. Tiny values snap to zero.
    lib.slide(true)
    for i in 1...20 { lib.adjust(\.exposure, Float(i) / 40) }
    lib.slide(false)
    precondition(lib.edit(lib.files[0]).exposure == 0.5 && lib.undos.count == 1)
    lib.slide(true); lib.adjust(\.warmth, 0.4); lib.slide(false)
    precondition(lib.undos.count == 2)
    lib.undo()
    await finish()
    precondition(lib.edit(lib.files[0]) == Edits(exposure: 0.5))
    lib.adjust(\.exposure, 0.01)
    precondition(lib.edits[lib.files[0]] == nil)
    lib.undo()
    await finish()
    precondition(lib.edit(lib.files[0]).exposure == 0.5)
    lib.adjust(\.saturation, 0.5)
    lib.adjust(\.shadows, 0.6)
    await settle()
    snapshot("edit")

    // Cropping: nothing changes until it is accepted, and moving away drops it.
    press(0, "k")
    lib.draftTilt = 6
    lib.reshape(.square)
    let square = lib.draft!, shape = lib.uncroppedSize!
    precondition(shape.height > shape.width && abs(square.width * shape.width - square.height * shape.height) < 0.5)
    await settle()
    snapshot("crop")
    press(53)
    precondition(lib.draft == nil && lib.editing && lib.edit(lib.files[0]).crop == Edits.whole && lib.edit(lib.files[0]).tilt == 0)
    // Straightening is saved with the crop, in one step.
    press(0, "k")
    lib.draftTilt = -3
    press(36)
    precondition(lib.edit(lib.files[0]).tilt == -3)
    press(0, "k")
    precondition(lib.draftTilt == -3)
    press(53)
    lib.undo()
    await finish()
    precondition(lib.edit(lib.files[0]).tilt == 0)
    press(0, "k")
    press(124)
    precondition(lib.draft == nil && lib.index == 1 && lib.edits[lib.files[0]]?.crop == Edits.whole)
    press(123)
    press(0, "k")
    lib.draft = CGRect(x: 0, y: 0, width: 0.5, height: 0.25)
    press(0, "]")
    precondition(lib.draft == CGRect(x: 0.75, y: 0, width: 0.25, height: 0.5))
    press(36)
    precondition(lib.draft == nil && lib.edit(lib.files[0]).turns == 1 && lib.edit(lib.files[0]).crop == CGRect(x: 0.75, y: 0, width: 0.25, height: 0.5))
    let final = lib.edit(lib.files[0])
    await settle()
    snapshot("edited")

    // Copying a look leaves each photo's own crop and rotation.
    lib.copyEdits()
    lib.toggleGrid()
    lib.setSelection([1, 2], focus: 1)
    press(0, "[")
    lib.pasteEdits()
    precondition(lib.edit(lib.files[1]).exposure == 0.5 && lib.edit(lib.files[2]).turns == 3 && lib.edit(lib.files[2]).crop == Edits.whole && lib.edits[lib.files[3]] == nil)
    await settle()
    snapshot("edited-grid")
    lib.undo()
    lib.undo()
    await finish()
    precondition(lib.edits[lib.files[1]] == nil && lib.edits[lib.files[2]] == nil && lib.edit(lib.files[0]) == final)

    // Edits survive a restart and follow a rename. The file never changes.
    lib.edits.flush()
    precondition(EditStore.standard().entries == lib.edits.entries && lib.edits.entries.count == 1)
    lib.rename(lib.files[0], to: "0")
    await finish()
    precondition(lib.edit(lib.files[0]) == final && lib.files[0].name == "0.jpg")
    lib.undo()
    await finish()
    precondition(lib.edit(lib.files[0]) == final && (try! Data(contentsOf: shot)) == original)

    // Export: a new file, never over an old one, with the camera's details and upright pixels.
    lib.export([lib.files[0], lib.files[3]], to: exports.path, as: .jpeg)
    await finish()
    lib.export([lib.files[0]], to: exports.path, as: .jpeg)
    lib.export([lib.files[0]], to: exports.path, as: .png)
    lib.export([lib.files[0]], to: exports.path, as: .heic)
    await finish()
    let made = try! fm.contentsOfDirectory(atPath: exports.path).sorted()
    precondition(made == ["1 edited 2.jpg", "1 edited.heic", "1 edited.jpg", "1 edited.png", "4.jpg"], "\(made) \(String(describing: lib.toast))")
    precondition(lib.all.count == 9 && lib.toast?.problem == false)
    let photo = Photo.full(shot.path)!
    let want = Darkroom.shared!.finish(photo.levels[0] as! IOSurface, final, Darkroom.geometry(photo.width, photo.height, photo.orientation, final))!
    let points = [(0.1, 0.1), (0.5, 0.5), (0.9, 0.2), (0.3, 0.9)].map { CGPoint(x: $0.0, y: $0.1) }
    for name in made where name != "4.jpg" {
        let src = CGImageSourceCreateWithURL(exports.appendingPathComponent(name) as CFURL, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any], got = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        // 864 by 648 stored sideways, turned upright and once more, keeping a quarter of the width and half the height.
        precondition(got.width == want.width && got.height == want.height && want.width == 216 && want.height == 324, "\(name) \(got.width) \(got.height)")
        precondition((props[kCGImagePropertyOrientation] as? Int ?? 1) == 1, name)
        precondition(zip(sample(got, points), sample(want, points)).allSatisfy { zip($0, $1).allSatisfy { abs($0 - $1) < 14 } }, name)
        precondition((props[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String == "2024:05:06 07:08:09", name)
        precondition((props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String == "Test Camera", name)
        precondition((props[kCGImagePropertyGPSDictionary] as? [CFString: Any])?[kCGImagePropertyGPSLatitude] as? Double == 12.5, name)
    }
    precondition((try! Data(contentsOf: shot)) == original)
    // Unreadable photos and folders say so and leave nothing behind.
    try! Data("not a photo".utf8).write(to: dir.appendingPathComponent("5.jpg"))
    lib.export([Item(file: dir.path + "/5.jpg", root: dir.path)!], to: exports.path, as: .jpeg)
    await finish()
    precondition(lib.toast?.problem == true)
    lib.export([lib.files[0]], to: dir.path + "/missing", as: .jpeg)
    await finish()
    precondition(lib.toast?.problem == true && (try! fm.contentsOfDirectory(atPath: exports.path)).count == 5)

    if lib.grid { lib.toggleGrid() }
    if lib.editing { lib.toggleEditing() }
    for path in lib.edits.entries.keys { lib.edits.restore(nil, path) }
    lib.edits.flush()
    lib.undos = []
    try! fm.removeItem(at: dir)
    lib.open(folder)
    await settle()
}

/// The fast route must show the same picture as ImageIO, for each format, orientation and color profile.
@MainActor
private func checkDirect() {
    let w = 1030, h = 770
    let points = (0..<48).map { CGPoint(x: (CGFloat($0 % 8) + 0.5) / 8, y: (CGFloat($0 / 8) + 0.5) / 6) }
    for name in [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.adobeRGB1998] {
        let space = CGColorSpace(name: name)!
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for i in 0..<48 {
            ctx.setFillColor(CGColor(colorSpace: space, components: [CGFloat(i % 8) / 7, CGFloat(i / 8) / 5, CGFloat(i * 5 % 8) / 7, 1])!)
            ctx.fill(CGRect(x: CGFloat(i % 8) * CGFloat(w) / 8, y: CGFloat(i / 8) * CGFloat(h) / 6, width: CGFloat(w) / 8 + 1, height: CGFloat(h) / 6 + 1))
        }
        for (ending, type) in [("jpg", "public.jpeg"), ("heic", "public.heic")] {
            for turn in name == CGColorSpace.sRGB ? Array(1...8) : [1] {
                let path = "build/direct.\(ending)"
                let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, type as CFString, 1, nil)!
                CGImageDestinationAddImage(out, ctx.makeImage()!, [kCGImagePropertyOrientation: turn, kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
                CGImageDestinationFinalize(out)
                let data = try! Data(contentsOf: URL(fileURLWithPath: path)), src = CGImageSourceCreateWithData(data as CFData, nil)!
                let plain = CGImageSourceCreateImageAtIndex(src, 0, nil)!
                precondition(!JPEG.suits(data, w, h) && Direct.decode(data, plain) != nil, "\(name) \(ending) \(turn) not decoded directly")
                let photo = Photo.full(path)!, surface = photo.levels[0] as! IOSurface
                precondition(photo.orientation == turn && !photo.damaged && photo.width == plain.width && photo.height == plain.height)
                let got = Darkroom.shared!.finish(surface, .none, Darkroom.geometry(photo.width, photo.height, 1, .none))!
                precondition(got.colorSpace == plain.colorSpace || got.colorSpace?.copyICCData() == plain.colorSpace?.copyICCData(), "\(name) \(ending) profile")
                let apart = zip(sample(got, points, plain.colorSpace!), sample(plain, points, plain.colorSpace!)).flatMap { zip($0, $1).map { abs($0 - $1) } }.max()!
                precondition(apart <= 3, "\(name) \(ending) \(turn) differs by \(apart)")
                // Cut short anywhere, it is still shown if possible, and called damaged.
                for part in [0.5, 0.98] where turn == 1 {
                    let cut = "build/cut.\(ending)"
                    try! data.prefix(Int(Double(data.count) * part)).write(to: URL(fileURLWithPath: cut))
                    precondition(Photo.full(cut)?.damaged ?? true, "\(ending) cut to \(part) not noticed")
                }
            }
        }
    }
    precondition(!HEIF.isComplete(Data([0, 0, 0])) && !HEIF.isComplete(Data([0, 0, 0, 1, 0, 0, 0, 0])) && !HEIF.isComplete(Data([0, 0, 0, 4, 1, 1, 1, 1])))
}

private func checkShot() {
    func shot(_ tiff: [CFString: Any], _ exif: [CFString: Any], _ gps: [CFString: Any] = [:]) -> Shot {
        Shot([kCGImagePropertyTIFFDictionary: tiff, kCGImagePropertyExifDictionary: exif, kCGImagePropertyGPSDictionary: gps])
    }
    let full = shot([kCGImagePropertyTIFFMake: "FUJIFILM", kCGImagePropertyTIFFModel: "X-T5 "],
                    [kCGImagePropertyExifLensModel: "XF35mmF1.4 R", kCGImagePropertyExifExposureTime: 0.004, kCGImagePropertyExifFNumber: 1.4, kCGImagePropertyExifISOSpeedRatings: [400], kCGImagePropertyExifFocalLength: 35.0],
                    [kCGImagePropertyGPSLatitude: 33.5, kCGImagePropertyGPSLatitudeRef: "S", kCGImagePropertyGPSLongitude: 70.25, kCGImagePropertyGPSLongitudeRef: "W"])
    precondition(full.camera == "FUJIFILM X-T5" && full.lens == "XF35mmF1.4 R" && full.settings == "1/250 s  ·  f/1.4  ·  ISO 400  ·  35 mm", "\(full)")
    precondition(full.latitude == -33.5 && full.longitude == -70.25 && full.map?.absoluteString == "maps://?ll=-33.500000,-70.250000&q=-33.500000,-70.250000", "\(String(describing: full.map))")
    precondition(shot([kCGImagePropertyTIFFMake: "Canon", kCGImagePropertyTIFFModel: "Canon EOS R5"], [kCGImagePropertyExifExposureTime: 2.5]).camera == "Canon EOS R5")
    precondition(shot([:], [kCGImagePropertyExifExposureTime: 2.5]).settings == "2.5 s")
    // Nonsense and missing values are left out.
    let odd = shot([kCGImagePropertyTIFFModel: "  "], [kCGImagePropertyExifExposureTime: 0.0, kCGImagePropertyExifFNumber: Double.infinity, kCGImagePropertyExifISOSpeedRatings: [Int]()],
                   [kCGImagePropertyGPSLatitude: 0.0, kCGImagePropertyGPSLongitude: 0.0])
    precondition(odd.camera == nil && odd.settings == nil && odd.map == nil)
    precondition(Shot(nil).camera == nil && shot([:], [:], [kCGImagePropertyGPSLatitude: 400.0, kCGImagePropertyGPSLongitude: 5.0]).map == nil)
}

@MainActor
private func checkPlaying(_ app: StillApp, _ lib: Library, _ folder: URL, _ settle: @MainActor () async -> Void, _ snapshot: (String) -> Void) async {
    lib.pace = 0.3
    lib.select(24)
    lib.play()
    precondition(lib.playing && lib.activity != nil)
    await settle()
    snapshot("playing")
    // Runs past the end and round to the start.
    for _ in 0..<100 where lib.index != 1 { try? await Task.sleep(for: .milliseconds(50)) }
    precondition(lib.playing && lib.index == 1)
    _ = app.handle(49, "")
    let held = lib.index
    await settle()
    await settle()
    precondition(lib.paused && lib.index == held)
    _ = app.handle(124, "")
    precondition(lib.playing && lib.index == held + 1)
    _ = app.handle(49, "")
    await settle()
    precondition(lib.index > held + 1)
    // Other keys stop it and then do their job.
    _ = app.handle(0, "g")
    precondition(!lib.playing && lib.grid && lib.activity == nil && lib.playTask == nil)
    lib.play()
    precondition(lib.playing && !lib.grid)
    _ = app.handle(53, "")
    precondition(!lib.playing)
    lib.play()
    lib.open(folder.appendingPathComponent("Set"))
    precondition(!lib.playing)
    await settle()
    lib.show(.picks)
    lib.play()
    precondition(!lib.playing)
    lib.show(.all)
    lib.pace = 5

    // Reopening returns to the same photo, unless it is gone or the user has already moved.
    lib.open(folder, at: folder.path + "/Frame 9.jpg")
    await settle()
    precondition(lib.current?.name == "Frame 9.jpg")
    lib.open(folder.appendingPathComponent("Set"), at: folder.path + "/Frame 9.jpg")
    await settle()
    precondition(lib.index == 0 && lib.files.count == 2)
    let sub = lib.root!.path
    precondition(Array(lib.recents.prefix(2)) == [sub, (sub as NSString).deletingLastPathComponent], "\(lib.recents)")
    precondition(Library.remembering("b", in: ["a", "b", "c"]) == ["b", "a", "c"] && Library.remembering("z", in: (0..<20).map(String.init)).count == 8)
    lib.open(folder)
    await settle()
}

private func checkAuto() {
    func photo(_ low: CGFloat, _ high: CGFloat) -> Photo {
        Photo(surfaces: canvas(512, 256) { ctx in
            for x in 0..<512 { let v = low + (high - low) * CGFloat(x) / 511; ctx.setFillColor(CGColor(srgbRed: v, green: v, blue: v, alpha: 1)); ctx.fill(CGRect(x: x, y: 0, width: 1, height: 256)) }
        })!
    }
    func middle(_ photo: Photo, _ edits: Edits) -> Float {
        let from = photo.levels[0] as! IOSurface, out = Photo.surface(from.width, from.height, from.colorSpace!)!
        precondition(Darkroom.shared!.develop(from, into: out, edits))
        return Float(sample(CGImage.read(out), [CGPoint(x: 0.5, y: 0.5)])[0][0]) / 255
    }
    let dark = photo(0, 0.4), bright = photo(0.55, 1), good = photo(0.12, 0.88)
    let lift = Auto.adjust(dark)!, lower = Auto.adjust(bright)!
    precondition(lift.exposure > 0.2 && middle(dark, lift) > 0.32 && middle(dark, lift) < 0.6, "\(lift) \(middle(dark, lift))")
    precondition(lower.exposure < 0 && middle(bright, lower) < 0.76 && middle(bright, lower) > 0.4, "\(lower) \(middle(bright, lower))")
    precondition(Auto.adjust(good) == Edits.none, "\(Auto.adjust(good)!)")
    precondition(Auto.adjust(photo(0.3, 0.3)) == Edits.none && Auto.adjust(photo(0, 0)) == Edits.none)
}

@MainActor
private func checkFind(_ app: StillApp, _ lib: Library, _ folder: URL, _ finish: @MainActor () async -> Void,
                       _ settle: @MainActor () async -> Void, _ snapshot: (String) -> Void) async {
    lib.select(10)
    let here = lib.current!
    lib.search("")
    precondition(lib.files.count == 26 && lib.current == here)
    lib.search("FRAME 2")
    precondition(lib.files.map(\.name) == ["Frame 2.jpg", "Frame 20.jpg", "Frame 21.jpg", "Frame 22.jpg", "Frame 23.jpg", "Frame 24.jpg", "Frame 25.jpg", "Frame 26.jpg"])
    await settle()
    snapshot("find")
    // The subfolder counts, and so does the filter.
    lib.search("set/")
    precondition(lib.files.map(\.name) == ["Frame 25.jpg", "Frame 26.jpg"])
    lib.select(0)
    _ = app.handle(0, "p")
    lib.show(.picks)
    precondition(lib.files.map(\.name) == ["Frame 25.jpg"])
    lib.search("Frame 1")
    precondition(lib.files.isEmpty && lib.targets.isEmpty)
    lib.trash()
    await settle()
    snapshot("find-none")
    lib.show(.all)
    precondition(lib.files.count == 11)
    // Emptying the results and closing the search returns to the photo from before.
    lib.search(nil)
    lib.select(10)
    lib.search("nothing like this")
    precondition(lib.files.isEmpty && lib.current == nil)
    lib.search(nil)
    precondition(lib.current == here && lib.files.count == 26)
    lib.search("Frame 3")
    _ = app.handle(53, "")
    precondition(lib.find == nil)
    lib.undo()
    await finish()
    precondition(lib.picks == 0)
    lib.undos = []
    lib.marks.flush()
}

@MainActor
private func checkMoving(_ lib: Library, _ folder: URL, _ settle: @MainActor () async -> Void) async {
    let dir = folder.appendingPathComponent("Moving")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let out = CGImageDestinationCreateWithURL(dir.appendingPathComponent("1.gif") as CFURL, "com.compuserve.gif" as CFString, 3, nil)!
    CGImageDestinationSetProperties(out, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    for n in 0..<3 {
        let frame = canvas(200, 100) { $0.setFillColor(CGColor(srgbRed: n == 0 ? 1 : 0, green: n == 1 ? 1 : 0, blue: n == 2 ? 1 : 0, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 200, height: 100)) }
        CGImageDestinationAddImage(out, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
    }
    CGImageDestinationFinalize(out)
    try! FileManager.default.copyItem(at: folder.appendingPathComponent("Frame 1.jpg"), to: dir.appendingPathComponent("2.jpg"))
    lib.open(dir)
    await settle()
    let window = (NSApp.delegate as! StillApp).window!
    precondition(lib.photo?.moves == true && lib.photo?.width == 200)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        var seen = Set<[Int]>()
        for _ in 0..<40 {
            if let frame = findAll(StageView.self, window.contentView!).first?.frameShown { seen.insert(sample(frame, [CGPoint(x: 0.5, y: 0.5)])[0].map { $0 > 127 ? 1 : 0 }) }
            try? await Task.sleep(for: .milliseconds(25))
        }
        precondition(seen.count == 3, "saw \(seen)")
    }
    lib.step(1)
    await settle()
    precondition(lib.photo?.moves == false && findAll(StageView.self, window.contentView!)[0].frameShown == nil)
    try! FileManager.default.removeItem(at: dir)
    lib.open(folder)
    await settle()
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
        // Core Image blends color edges slightly differently from ImageIO.
        precondition(error < (space == CGColorSpace.sRGB && plain ? 0.05 : 1) && !photo.damaged, "\(w) \(space) off by \(error)")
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
    let frame = app.window.frame
    app.window.setFrame(CGRect(origin: frame.origin, size: CGSize(width: 1000, height: 650)), display: true)
    await settle()
    snapshot("marked-wide")
    app.window.setFrame(frame, display: true)
    await settle()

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

/// The filmstrip keeps the current photo in view in a folder much longer than the window is wide.
@MainActor private func checkStrip(_ app: StillApp, _ lib: Library, _ samples: URL, _ snapshot: (String) -> Void) async {
    func nap(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    let many = samples.deletingLastPathComponent().appendingPathComponent("Many")
    try? FileManager.default.removeItem(at: many)
    try! FileManager.default.createDirectory(at: many, withIntermediateDirectories: true)
    for i in 1...213 {
        try! FileManager.default.copyItem(at: samples.appendingPathComponent("Frame \(i % 24 + 1).jpg"), to: many.appendingPathComponent(String(format: "DSC%05d.JPG", i)))
    }
    func check(_ what: String, line: UInt = #line) {
        let strip = findAll(ThumbCollection.self, app.window.contentView!).first!, scroll = strip.enclosingScrollView!
        let seen = scroll.contentView.bounds, cell = (strip.collectionViewLayout as! UniformLayout).frame(lib.index)
        precondition(seen.minX <= cell.minX && seen.maxX >= cell.maxX, "\(what): photo \(lib.index) at \(cell.minX), strip shows \(seen.minX) to \(seen.maxX)", line: line)
        precondition(!scroll.hasHorizontalScroller && !scroll.hasVerticalScroller, "\(what): scroll bar", line: line)
    }
    let size = app.window.contentView!.frame.size
    app.window.setContentSize(CGSize(width: 1000, height: 559))
    lib.open(many)
    for _ in 0..<50 where lib.files.count != 213 || lib.busy { await nap(100) }
    precondition(lib.files.count == 213)
    lib.select(0)
    await nap(200)
    check("start")
    for i in 1...18 {
        _ = i % 3 == 0 ? app.handle(0, "x") : app.handle(124, "")
        await nap(30)
        check("step \(i)")
    }
    // A mouse wheel moves along the strip without changing the photo.
    let scroll = findAll(ThumbScroll.self, app.window.contentView!).first { $0.bare }!, before = scroll.contentView.bounds.minX
    func wheel(_ lines: Int32) { scroll.scrollWheel(with: NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)!)!) }
    wheel(-5)
    precondition(scroll.contentView.bounds.minX > before && lib.index == 18, "wheel \(before) to \(scroll.contentView.bounds.minX)")
    wheel(500)
    precondition(scroll.contentView.bounds.minX == 0)
    lib.step(1)
    await nap(100)
    lib.step(-1)
    await nap(100)
    check("after the wheel")
    precondition(lib.index == 18 && lib.rejects == 6)
    await nap(300)
    snapshot("strip")
    _ = app.handle(123, "")
    await nap(100)
    check("back")
    lib.select(212)
    await nap(200)
    check("last")
    _ = app.handle(124, "")
    await nap(200)
    check("around to the first")
    lib.select(100)
    lib.toggleGrid()
    await nap(300)
    lib.toggleGrid()
    await nap(300)
    check("from the grid")
    app.window.setContentSize(CGSize(width: 1100, height: 600))
    await nap(300)
    check("resized")
    lib.show(.unmarked)
    await nap(300)
    check("filtered")
    lib.show(.all)
    await nap(300)
    check("all again")
    for path in lib.marks.entries.keys { lib.marks.restore(nil, path) }
    lib.marks.flush()
    app.window.setContentSize(size)
}

@MainActor private func checkCard(_ app: StillApp, _ lib: Library, _ samples: URL, _ finish: @MainActor () async -> Void, _ snapshot: (String) -> Void) async {
    let fm = FileManager.default, base = samples.deletingLastPathComponent()
    let card = base.appendingPathComponent("Card"), kept = base.appendingPathComponent("Kept")
    for folder in [card, kept] { try? fm.removeItem(at: folder) }
    try! fm.createDirectory(at: card.appendingPathComponent("B"), withIntermediateDirectories: true)
    try! fm.createDirectory(at: kept, withIntermediateDirectories: true)
    let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 12))!
    func put(_ name: String, _ frame: Int, _ days: Double) {
        let to = card.appendingPathComponent(name)
        try! fm.copyItem(at: samples.appendingPathComponent("Frame \(frame).jpg"), to: to)
        try! fm.setAttributes([.modificationDate: noon.addingTimeInterval(days * 86400)], ofItemAtPath: to.path)
    }
    // Two photos share a name, as when a camera's counter starts over.
    put("1.jpg", 1, 0); put("2.jpg", 2, 0); put("3.jpg", 3, 1); put("4.jpg", 4, 1); put("B/1.jpg", 5, 1)
    try! Data("edit".utf8).write(to: card.appendingPathComponent("2.xmp"))
    func list(_ folder: URL) -> [String] { (fm.enumerator(atPath: folder.path)!.allObjects as! [String]).filter { $0.contains(".") && !$0.hasPrefix("._") }.sorted() }
    func data(_ url: URL) -> Data { try! Data(contentsOf: url) }
    func open(_ folder: URL) async {
        lib.open(folder)
        for _ in 0..<100 where lib.busy { try? await Task.sleep(for: .milliseconds(50)) }
    }
    await open(card)
    precondition(lib.all.count == 5)
    func item(_ name: String) -> Item { lib.all.first { $0.path.hasSuffix("/Card/" + name) }! }
    lib.apply(.pick, to: [item("1.jpg"), item("2.jpg")])
    lib.apply(.reject, to: [item("4.jpg")])
    precondition(lib.keepers(.picks).count == 2 && lib.keepers(.unrejected).count == 4)

    lib.keep(lib.keepers(.picks), in: kept.path, byDay: false)
    precondition(lib.toast?.stop == true)
    await finish()
    precondition(list(kept) == ["1.jpg", "2.jpg", "2.xmp"], "\(list(kept))")
    precondition(lib.toast?.text.hasPrefix("Copied 2 photos and 1 matching file to Kept") == true && lib.toast?.stop == false, lib.toast?.text ?? "")
    // Again, with more this time: only what's missing is copied, and the shared name gets a number.
    lib.keep(lib.keepers(.unrejected), in: kept.path, byDay: false)
    await finish()
    precondition(list(kept) == ["1 2.jpg", "1.jpg", "2.jpg", "2.xmp", "3.jpg"], "\(list(kept))")
    precondition(data(kept.appendingPathComponent("1 2.jpg")) == data(card.appendingPathComponent("B/1.jpg")))
    precondition(data(kept.appendingPathComponent("1.jpg")) == data(card.appendingPathComponent("1.jpg")))
    precondition(lib.toast?.text.hasSuffix("2 were already there.") == true, lib.toast?.text ?? "")
    lib.keep(lib.keepers(.unrejected), in: kept.path, byDay: false)
    await finish()
    precondition(list(kept).count == 5 && lib.toast?.text == "All 4 are already in Kept", lib.toast?.text ?? "")
    // Same name, size and time but different content is a different photo.
    var changed = data(kept.appendingPathComponent("3.jpg"))
    changed[changed.count / 2] ^= 1
    let date = try! fm.attributesOfItem(atPath: kept.appendingPathComponent("3.jpg").path)[.modificationDate]!
    try! changed.write(to: kept.appendingPathComponent("3.jpg"))
    try! fm.setAttributes([.modificationDate: date], ofItemAtPath: kept.appendingPathComponent("3.jpg").path)
    lib.keep([item("3.jpg")], in: kept.path, byDay: false)
    await finish()
    precondition(data(kept.appendingPathComponent("3.jpg")) == changed && data(kept.appendingPathComponent("3 2.jpg")) == data(card.appendingPathComponent("3.jpg")))

    let days = kept.appendingPathComponent("Days")
    try! fm.createDirectory(at: days, withIntermediateDirectories: true)
    lib.keep(lib.keepers(.unrejected), in: days.path, byDay: true)
    await finish()
    precondition(list(days) == ["2026-03-09/1.jpg", "2026-03-09/2.jpg", "2026-03-09/2.xmp", "2026-03-10/1.jpg", "2026-03-10/3.jpg"], "\(list(days))")
    // Stopped before it starts, nothing is written.
    let none = kept.appendingPathComponent("None")
    try! fm.createDirectory(at: none, withIntermediateDirectories: true)
    lib.keep(lib.keepers(.unrejected), in: none.path, byDay: false)
    lib.brake?.pull()
    await finish()
    precondition(list(none).isEmpty || lib.toast?.text.hasPrefix("Stopped after") == true, "\(list(none)) \(lib.toast?.text ?? "")")
    precondition(lib.brake == nil && lib.all.count == 5 && list(card).count == 6)
    lib.show(.picks)
    try? await Task.sleep(for: .milliseconds(300))
    snapshot("picks")
    lib.show(.all)
    for path in lib.marks.entries.keys { lib.marks.restore(nil, path) }
    lib.marks.flush()

    // Only when the tests run on a drive of their own.
    if base.path.hasPrefix("/Volumes/") {
        precondition(lib.drive?.path == base.path, "drive \(lib.drive?.path ?? "none")")
        // A video that is playing lets go of its file.
        try! await film(card.appendingPathComponent("9.mov"), noon)
        await open(card)
        lib.select(lib.files.firstIndex(where: \.isVideo)!)
        lib.watch()
        try? await Task.sleep(for: .milliseconds(500))
        let held = FileHandle(forReadingAtPath: card.appendingPathComponent("1.jpg").path)!
        lib.eject()
        await finish()
        for _ in 0..<100 where lib.busy { try? await Task.sleep(for: .milliseconds(50)) }
        precondition(lib.all.count == 6 && lib.watching == nil && lib.toast?.problem == true, "still in use: \(lib.toast?.text ?? "")")
        try! held.close()
        lib.select(lib.files.firstIndex(where: \.isVideo)!)
        lib.watch()
        precondition(lib.watching != nil)
        try? await Task.sleep(for: .milliseconds(500))
        lib.eject()
        await finish()
        precondition(lib.root == nil && lib.all.isEmpty && lib.toast?.problem == false && !fm.fileExists(atPath: card.path), "eject: \(lib.toast?.text ?? "")")
        print("Ejected the test drive")
    } else {
        precondition(lib.drive == nil)
    }
}

/// Writes a two second video, stored sideways like one from a phone.
private func film(_ url: URL, _ date: Date) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360])
    input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 360, ty: 0)
    let feed = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    for n in 0..<48 {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, feed.pixelBufferPool!, &made)
        let buffer = made!
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)!, row = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<360 { for x in 0..<640 { base.storeBytes(of: UInt32(0xFF00_0000) | UInt32(x * 255 / 640) << 16 | UInt32(y * 255 / 360) << 8 | UInt32(n * 4), toByteOffset: y * row + x * 4, as: UInt32.self) } }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        feed.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 24))
    }
    input.markAsFinished()
    await writer.finishWriting()
    if let error = writer.error { throw error }
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
}

@MainActor private func checkVideo(_ app: StillApp, _ lib: Library, _ samples: URL, _ finish: @MainActor () async -> Void, _ snapshot: (String) -> Void) async {
    let fm = FileManager.default, clips = samples.deletingLastPathComponent().appendingPathComponent("Clips")
    func nap(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    try? fm.removeItem(at: clips)
    try! fm.createDirectory(at: clips, withIntermediateDirectories: true)
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    for n in [1, 3, 5] {
        let to = clips.appendingPathComponent("\(n).jpg")
        try! fm.copyItem(at: samples.appendingPathComponent("Frame \(n).jpg"), to: to)
        try! fm.setAttributes([.modificationDate: now], ofItemAtPath: to.path)
    }
    try! await film(clips.appendingPathComponent("2.mov"), now)
    // Beside a photo with the same name: made with it, and made an hour later.
    try! fm.copyItem(at: clips.appendingPathComponent("2.mov"), to: clips.appendingPathComponent("3.mov"))
    try! fm.copyItem(at: clips.appendingPathComponent("2.mov"), to: clips.appendingPathComponent("5.mov"))
    try! fm.setAttributes([.modificationDate: now.addingTimeInterval(3600)], ofItemAtPath: clips.appendingPathComponent("5.mov").path)
    try! Data("broken".utf8).write(to: clips.appendingPathComponent("9.mp4"))
    try! Data("let a = 1".utf8).write(to: clips.appendingPathComponent("code.ts"))
    lib.open(clips)
    for _ in 0..<100 where lib.busy { await nap(50) }
    precondition(lib.files.map(\.name) == ["1.jpg", "2.mov", "3.jpg", "5.jpg", "5.mov", "9.mp4"], "\(lib.files.map(\.name))")
    precondition(photoCount(lib.files) == "3 photos and 3 videos" && photoCount(1, videos: 1) == "1 video" && photoCount(0) == "0 photos")

    // Shown upright, as a frame with a play button.
    lib.select(1)
    for _ in 0..<60 where lib.photo?.preview != false { await nap(50) }
    precondition(lib.photo?.width == 360 && lib.photo?.height == 640 && lib.photo?.length == "0:02", "\(lib.photo?.width ?? 0) \(lib.photo?.length ?? "none")")
    await nap(300)
    snapshot("video")
    // It can't be edited.
    lib.toggleEditing(); lib.rotate(1); lib.beginCrop(); lib.autoAdjust()
    precondition(!lib.editing && lib.draft == nil && lib.edits.entries.isEmpty && lib.toast?.text == "Videos can’t be edited in Still")

    precondition(app.handle(36, "") && lib.watching != nil)
    let player = lib.watching!
    for _ in 0..<60 where player.currentTime().seconds < 0.2 { await nap(50) }
    precondition(player.currentTime().seconds >= 0.2, "video didn’t play: \(player.currentTime().seconds), \(String(describing: player.currentItem?.error))")
    precondition(app.handle(49, "") && !lib.grid && player.timeControlStatus == .paused)
    precondition(app.handle(49, "") && player.timeControlStatus != .paused)
    for _ in 0..<80 where player.timeControlStatus != .paused { await nap(50) }
    // At the end, playing again starts over.
    lib.watch()
    await nap(300)
    precondition(player.currentTime().seconds < 1.5 && player.timeControlStatus != .paused, "after the end: \(player.currentTime().seconds)")
    precondition(app.handle(53, "") && lib.watching == nil && player.currentItem == nil)
    lib.watch()
    precondition(app.handle(124, "") && lib.index == 2 && lib.watching == nil)
    lib.select(1)
    lib.watch()
    precondition(app.handle(0, "p") && lib.picks == 1 && lib.watching == nil && lib.index == 2)
    lib.watch()
    precondition(lib.watching == nil, "photos don’t play")

    // Trashed and restored like a photo, and the grid shows them.
    lib.select(1)
    lib.trash()
    await finish()
    precondition(lib.files.count == 5 && lib.toast?.text == "Moved 1 video to the Trash", lib.toast?.text ?? "")
    lib.undo()
    await finish()
    precondition(lib.files.count == 6 && lib.current?.name == "2.mov")
    lib.select(5)
    for _ in 0..<60 where !lib.failed { await nap(50) }
    precondition(lib.failed)
    lib.toggleGrid()
    await nap(700)
    snapshot("video-grid")
    lib.toggleGrid()
    for path in lib.marks.entries.keys { lib.marks.restore(nil, path) }
    lib.marks.flush()
}
