import AppKit

@MainActor
func runTests(_ lib: Library) {
    let fm = FileManager.default
    let folder = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("build/Samples")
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
        try! rep.representation(using:.png,properties:[:])!.write(to:folder.deletingLastPathComponent().appendingPathComponent(name+".png"))
    }
    lib.open(folder)
    Task { @MainActor in
        func settle() async { try? await Task.sleep(for:.milliseconds(600)) }
        await settle()
        precondition(lib.files.count == 26 && lib.photo != nil && lib.files[1].lastPathComponent == "Frame 2.jpg")
        _ = app.handle(123,"")
        precondition(lib.index == 25)
        _ = app.handle(124,"")
        for _ in 0..<33 { lib.step(1) }
        await settle()
        precondition(lib.index == 7 && lib.photo != nil)
        snapshot("single")
        let view = window.contentView!
        for x in [116, Int(view.bounds.width) - 100] {
            print("Header hit test:",String(describing:type(of:view.superview!.hitTest(CGPoint(x:CGFloat(x), y:view.bounds.height-27))!)))
        }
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
        lib.open(folder.appendingPathComponent("missing"))
        await settle()
        precondition(lib.files.isEmpty && lib.message != nil)
        print("Passed recursive scan, filtering, navigation, zoom, grid, info and unavailable folder.")
        let drive = URL(fileURLWithPath:"/Volumes/Untitled",isDirectory:true)
        if fm.fileExists(atPath:drive.path) {
            let files = Scan.read(drive).files
            let good = files.filter { file in autoreleasepool { Photo.decode(file,limit:5120) != nil } }.count
            print("Detected drive in menu: \(lib.volumes.contains(drive)). Decoded \(good) of \(files.count).")
        }
        NSApp.terminate(nil)
    }
}
