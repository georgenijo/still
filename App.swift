import SwiftUI
import AppKit

@main @MainActor
final class StillApp: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    let lib = Library()
    var window: NSWindow!
    var monitor: Any?
    /// The slideshow made the window full screen.
    private var filled = false
    private var filling = false
    #if TESTING
    /// Tests stay out of the way unless asked to run the parts that need a visible window.
    static let showsTests = ProcessInfo.processInfo.environment["STILL_TEST_WINDOW"] != nil
    #endif
    static func main() {
        let app = NSApplication.shared
        let delegate = StillApp()
        app.delegate = delegate
        #if TESTING
        app.setActivationPolicy(StillApp.showsTests ? .regular : .prohibited)
        #else
        app.setActivationPolicy(.regular)
        #endif
        withExtendedLifetime(delegate) { app.run() }
    }
    func applicationDidFinishLaunching(_ note: Notification) {
        menus()
        let visible = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1450, height: 900)
        let size = CGSize(width: min(1440, visible.width * 0.88), height: min(1050,visible.height * 0.91))
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Still"
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(white: 0.065, alpha: 1)
        window.minSize = CGSize(width: 710, height: 435)
        let host = NSHostingView(rootView: Viewer(lib: lib))
        host.sizingOptions = []
        host.safeAreaRegions = []
        window.contentView = host
        window.center()
        #if !TESTING
        window.setFrameAutosaveName("StillWindow")
        #endif
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            if event.type == .keyUp {
                if event.keyCode == 42, self?.lib.peeking == true { self?.lib.peeking = false }
                return event
            }
            guard let self, self.window.isKeyWindow, NSApp.modalWindow == nil else { return event }
            return self.key(event) ? nil : event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(enteredFullScreen), name: NSWindow.didEnterFullScreenNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(leftFullScreen), name: NSWindow.didExitFullScreenNotification, object: window)
        let center = NSWorkspace.shared.notificationCenter
        for notice in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(self, selector: #selector(drivesChanged), name: notice, object: nil)
        }
        #if TESTING
        let shown = StillApp.showsTests
        #else
        let shown = true
        #endif
        if shown {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        lib.start()
    }

    /// Lets a move or copy finish before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard lib.pending != nil else { return .terminateNow }
        Task {
            while let work = lib.pending {
                await work.value
                if lib.pending == work { lib.pending = nil }
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ note: Notification) { lib.savePlace(); lib.marks.flush(); lib.edits.flush() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidResignActive(_ note: Notification) { lib.peeking = false }

    @objc func drivesChanged(_ note: Notification) {
        lib.refreshDrives()
        guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL, let folder = lib.root,
              folder.path == url.path || folder.path.hasPrefix(url.path + "/") else { return }
        lib.open(folder)
    }
    /// Returns whether the key was used up.
    func key(_ event: NSEvent) -> Bool {
        // Holding Delete, with or without ⌘, or a mark key must not run through the folder.
        if event.isARepeat && ([51, 117].contains(event.keyCode) || ["p", "x", "u", "c", "s", "e", "k", "[", "]"].contains(event.charactersIgnoringModifiers?.lowercased())) { return true }
        // Letters belong to the search field while it is being typed in.
        if window.firstResponder is NSText { return false }
        guard event.modifierFlags.intersection([.command,.control,.option]).isEmpty else { return false }
        // Buttons and sliders reached with the keyboard need these themselves.
        if [36, 49, 123, 124, 125, 126].contains(event.keyCode), let focus = window.firstResponder as? NSView,
           !(focus is ThumbCollection || focus is StageView || focus is NSScrollView || focus === window.contentView
             || sequence(first: focus, next: \.superview).contains { $0 is Screen.Player }) { return false }
        return handle(event.keyCode, event.charactersIgnoringModifiers?.lowercased() ?? "", shift: event.modifierFlags.contains(.shift))
    }
    func handle(_ code: UInt16, _ text: String, shift: Bool = false) -> Bool {
        if lib.files.isEmpty && [36, 49, 51, 117, 123, 124, 125, 126].contains(code) { return false }
        if lib.playing {
            switch code {
            case 53: endPlaying(); return true
            case 49: lib.paused.toggle(); return true
            case 123, 124, 125, 126, 51, 117: break
            // Marks work without stopping. Anything else ends the slideshow first.
            default: if !["p", "x", "u", "f"].contains(text) { endPlaying(); if text == "s" { return true } }
            }
        }
        switch code {
        case 123, 124, 125, 126:
            let delta = code == 123 || code == 126 ? -1 : 1
            if lib.grid { lib.move(delta * (code > 124 ? lib.columns : 1), extend: shift) } else { lib.step(delta) }
        case 51, 117: lib.trash()
        case 49: if lib.watching != nil { lib.watch() } else { lib.toggleGrid() }
        case 36:
            if lib.draft != nil { lib.endCrop(keep: true) }
            else if lib.comparing { lib.stopComparing(toGrid: false) }
            else if lib.grid { lib.openSelected() }
            else if lib.current?.isVideo == true { lib.watch() }
            else { return false }
        case 53:
            if lib.draft != nil { lib.endCrop(keep: false) }
            else if lib.watching != nil { lib.stopWatching() }
            else if lib.grid { lib.openSelected() }
            else if lib.zoom > 1 { lib.setZoom(1) }
            else if lib.info { lib.info = false }
            else if lib.find != nil { lib.search(nil) }
            else if lib.comparing { lib.stopComparing() }
            else if lib.editing { lib.toggleEditing() }
            else if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        default:
            switch text {
            case "p": lib.mark(.pick)
            case "x": lib.mark(.reject)
            case "u": lib.mark(nil)
            case "c": lib.compare()
            case "e": lib.toggleEditing()
            case "k": lib.beginCrop()
            case "a":
                guard lib.editing else { return false }
                lib.autoAdjust()
            case "[": lib.rotate(-1)
            case "]": lib.rotate(1)
            case "\\": lib.peeking = !lib.grid
            case "g": lib.toggleGrid()
            case "s": startPlaying()
            case "f": full()
            case "i": details()
            case "z": lib.setZoom(lib.zoom > 1 ? 1 : 2)
            case "+", "=": zoomIn()
            case "-": zoomOut()
            case "0": fit()
            default: return false
            }
        }
        return true
    }
    func menus() {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let child = NSMenu(title: title)
            let item = NSMenuItem()
            main.addItem(item)
            item.submenu = child
            return child
        }
        func command(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
        }
        let app = submenu("Still")
        app.addItem(withTitle:"About Still", action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent:"")
        app.addItem(.separator())
        app.addItem(withTitle:"Hide Still", action:#selector(NSApplication.hide(_:)), keyEquivalent:"h")
        app.addItem(withTitle:"Quit Still", action:#selector(NSApplication.terminate(_:)), keyEquivalent:"q")
        let file = submenu("File")
        command(file,"Open Folder…",#selector(choose),"o")
        command(file,"Rescan Folder",#selector(reload),"r")
        command(file,"Show in Finder",#selector(reveal(_:)),"j")
        file.addItem(.separator())
        command(file,"Copy Keepers to…",#selector(copyKeepers),"k")
        command(file,"Eject Drive",#selector(eject),"")
        file.addItem(.separator())
        file.addItem(withTitle:"Close", action:#selector(NSWindow.performClose(_:)), keyEquivalent:"w")
        file.addItem(.separator())
        for item in actions() { file.addItem(item) }
        let photo = submenu("Photo")
        for item in markItems() { photo.addItem(item) }
        photo.addItem(.separator())
        command(photo,"Move Rejects to Trash…",#selector(trashRejects),"")
        photo.addItem(.separator())
        command(photo,"Edit Photo  (E)",#selector(editPhoto),"")
        command(photo,"Crop  (K)",#selector(crop),"")
        command(photo,"Rotate Left  ([)",#selector(rotateLeft),"")
        command(photo,"Rotate Right  (])",#selector(rotateRight),"")
        photo.addItem(.separator())
        command(photo,"Copy Edits",#selector(copyEdits),"c")
        command(photo,"Paste Edits",#selector(pasteEdits),"v")
        for item in photo.items.suffix(2) { item.keyEquivalentModifierMask = [.command, .option] }
        command(photo,"Reset Edits",#selector(resetEdits),"")
        photo.addItem(.separator())
        command(photo,"Export a Copy…",#selector(export(_:)),"e")
        photo.items.last!.keyEquivalentModifierMask = [.command, .shift]
        let edit = submenu("Edit")
        command(edit,"Undo",#selector(undoLast),"z")
        edit.addItem(.separator())
        // No target, so text fields get these first.
        edit.addItem(withTitle:"Cut",action:#selector(NSText.cut(_:)),keyEquivalent:"x")
        edit.addItem(withTitle:"Copy",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
        edit.addItem(withTitle:"Paste",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
        edit.addItem(withTitle:"Select All",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
        edit.addItem(.separator())
        command(edit,"Find…",#selector(find),"f")
        let view = submenu("View")
        for (n, filter) in Filter.allCases.enumerated() {
            command(view,"Show \(filter.rawValue)",#selector(setFilter(_:)),"\(n + 1)")
            view.items.last!.representedObject = filter.rawValue
        }
        view.addItem(.separator())
        command(view,"Toggle Grid",#selector(toggle),"g")
        command(view,"Compare  (C)",#selector(compare),"")
        command(view,"Photo Details",#selector(details),"i")
        view.addItem(.separator())
        command(view,"Slideshow  (S)",#selector(startPlaying),"")
        for pace in Library.paces {
            command(view,"\(Int(pace)) Seconds per Photo",#selector(setPace(_:)),"")
            view.items.last!.representedObject = pace
            view.items.last!.indentationLevel = 1
        }
        view.addItem(.separator())
        command(view,"Zoom In",#selector(zoomIn),"=")
        command(view,"Zoom Out",#selector(zoomOut),"-")
        command(view,"Fit to Window",#selector(fit),"0")
        command(view,"Toggle Full Screen",#selector(full),"f")
        view.items.last!.keyEquivalentModifierMask = [.command, .control]
        let win = submenu("Window")
        win.addItem(withTitle:"Minimize",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        NSApp.windowsMenu = win
        NSApp.mainMenu = main
    }
    /// The keys are only named here. As real shortcuts they would get in the way of typing.
    private func markItems() -> [NSMenuItem] {
        [("Pick  (P)", #selector(pick)), ("Reject  (X)", #selector(reject)), ("Clear Mark  (U)", #selector(unmark))].map { title, action in
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            return item
        }
    }
    @objc func pick() { lib.mark(.pick) }
    @objc func reject() { lib.mark(.reject) }
    @objc func unmark() { lib.mark(nil) }
    @objc func trashRejects() { lib.trashRejects() }
    @objc func setFilter(_ sender: NSMenuItem) { (sender.representedObject as? String).flatMap(Filter.init).map(lib.show) }
    private func actions() -> [NSMenuItem] {
        [("Rename…", #selector(rename(_:)), "e"), ("Move to…", #selector(moveTo(_:)), "m"),
         ("Copy to…", #selector(copyTo(_:)), "c"), ("Move to Trash", #selector(trash(_:)), "\u{8}")].map { title, action, key in
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            if key == "m" || key == "c" { item.keyEquivalentModifierMask = [.command, .shift] }
            item.target = self
            return item
        }
    }
    func photoMenu() -> NSMenu {
        let menu = NSMenu()
        for item in markItems() { menu.addItem(item) }
        menu.addItem(.separator())
        let show = menu.addItem(withTitle: "Show in Finder", action: #selector(reveal(_:)), keyEquivalent: "")
        show.target = self
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Export a Copy…", action: #selector(export(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        for item in actions() { menu.addItem(item) }
        // What was clicked, even if the list changes while the menu is open.
        let items = lib.targets
        for item in menu.items { item.representedObject = items }
        return menu
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(undoLast) {
            item.title = lib.undos.last.map { "Undo \($0.verb)" } ?? "Undo"
            return NSApp.modalWindow == nil && !lib.undos.isEmpty && !(window.firstResponder is NSText)
        }
        if NSApp.modalWindow != nil { return false }
        // While typing, ⌘Delete edits the text and must never trash a photo.
        if window.firstResponder is NSText, item.action == #selector(trash(_:)) { return false }
        switch item.action {
        case #selector(rename(_:)): return lib.targets.count == 1
        case #selector(moveTo(_:)), #selector(copyTo(_:)), #selector(trash(_:)), #selector(reveal(_:)), #selector(copy(_:)): return !lib.targets.isEmpty
        case #selector(selectAll(_:)): return lib.grid
        case #selector(startPlaying): return lib.files.count > 1 && !lib.playing
        case #selector(setPace(_:)):
            item.state = item.representedObject as? Double == lib.pace ? .on : .off
            return true
        case #selector(compare):
            item.state = lib.comparing ? .on : .off
            return lib.files.count > 1
        case #selector(pick), #selector(reject), #selector(unmark): return !lib.targets.isEmpty
        case #selector(editPhoto), #selector(crop), #selector(rotateLeft), #selector(rotateRight), #selector(export(_:)): return !lib.targets.isEmpty
        case #selector(copyEdits): return lib.current.map { lib.edits[$0] != nil } ?? false
        case #selector(pasteEdits): return lib.copiedEdits != nil && !lib.targets.isEmpty
        case #selector(resetEdits): return lib.targets.contains { lib.edits[$0] != nil }
        case #selector(copyKeepers): return !lib.all.isEmpty && !lib.busy
        case #selector(eject): return lib.drive != nil
        case #selector(trashRejects): return lib.rejects > 0 && !lib.busy
        case #selector(setFilter(_:)):
            item.state = item.representedObject as? String == lib.filter.rawValue ? .on : .off
            return !lib.all.isEmpty
        default: return true
        }
    }
    private func items(_ sender: Any?) -> [Item]? { (sender as? NSMenuItem)?.representedObject as? [Item] }
    @objc func rename(_ sender: Any?) { lib.askRename(items(sender)) }
    @objc func moveTo(_ sender: Any?) { lib.askSend(items(sender), copy: false) }
    @objc func copyTo(_ sender: Any?) { lib.askSend(items(sender), copy: true) }
    @objc func trash(_ sender: Any?) { lib.trash(items(sender)) }
    @objc func undoLast() { lib.undo() }
    @objc func copy(_ sender: Any?) { lib.copyFiles(items(sender)) }
    @objc func selectAll(_ sender: Any?) { lib.selectAll() }
    @objc func copyKeepers() { lib.askKeep() }
    @objc func eject() { lib.eject() }
    @objc func choose() { lib.choose() }
    @objc func reload() { if let folder = lib.root { lib.open(folder) } }
    @objc func reveal(_ sender: Any?) { lib.reveal(items(sender)) }
    @objc func details() { if lib.grid { lib.openSelected() }; lib.info.toggle() }
    /// Fills the screen, and puts the window back afterwards if it wasn't already full screen.
    @objc func startPlaying() {
        guard !lib.playing, lib.files.count > 1 else { return }
        lib.play()
        NSCursor.setHiddenUntilMouseMoves(true)
        filled = window.isVisible && !window.styleMask.contains(.fullScreen)
        filling = filled
        if filled { window.toggleFullScreen(nil) }
    }
    func endPlaying() {
        lib.stopPlaying()
        if filled && !filling && window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
    }
    /// macOS ignores a request to leave full screen while still entering it, so a quickly stopped slideshow leaves here.
    @objc func enteredFullScreen() {
        filling = false
        guard filled && !lib.playing else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
            if filled && !lib.playing && window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        }
    }
    @objc func leftFullScreen() {
        filled = false
        filling = false
        lib.stopPlaying()
    }
    @objc func setPace(_ sender: NSMenuItem) { (sender.representedObject as? Double).map(lib.setPace) }
    @objc func find() {
        guard !lib.all.isEmpty else { return }
        if lib.find == nil { lib.search("") }
        lib.findAgain += 1
    }
    @objc func editPhoto() { lib.toggleEditing() }
    @objc func crop() { lib.beginCrop() }
    @objc func rotateLeft() { lib.rotate(-1) }
    @objc func rotateRight() { lib.rotate(1) }
    @objc func copyEdits() { lib.copyEdits() }
    @objc func pasteEdits() { lib.pasteEdits() }
    @objc func resetEdits() { lib.resetEdits() }
    @objc func export(_ sender: Any?) { lib.askExport(items(sender)) }
    @objc func compare() { lib.compare() }
    @objc func toggle() { lib.toggleGrid() }
    @objc func full() { window.toggleFullScreen(nil) }
    @objc func zoomIn() { lib.setZoom(lib.zoom * 1.4) }
    @objc func zoomOut() { lib.setZoom(lib.zoom / 1.4) }
    @objc func fit() { lib.setZoom(1) }
}
