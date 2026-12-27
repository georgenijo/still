import SwiftUI
import AppKit

@main @MainActor
final class StillApp: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    let lib = Library()
    var window: NSWindow!
    var monitor: Any?
    static func main() {
        let app = NSApplication.shared
        let delegate = StillApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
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
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window.isKeyWindow, NSApp.modalWindow == nil,
                  event.modifierFlags.intersection([.command,.control,.option]).isEmpty else { return event }
            // Holding Delete must not run through the folder.
            if event.isARepeat && [51, 117].contains(event.keyCode) { return nil }
            return self.handle(event.keyCode, event.charactersIgnoringModifiers?.lowercased() ?? "", shift: event.modifierFlags.contains(.shift)) ? nil : event
        }
        let center = NSWorkspace.shared.notificationCenter
        for notice in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(self, selector: #selector(drivesChanged), name: notice, object: nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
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
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @objc func drivesChanged(_ note: Notification) {
        lib.refreshDrives()
        guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL, let folder = lib.root,
              folder.path == url.path || folder.path.hasPrefix(url.path + "/") else { return }
        lib.open(folder)
    }
    func handle(_ code: UInt16, _ text: String, shift: Bool = false) -> Bool {
        switch code {
        case 123, 124, 125, 126:
            let delta = code == 123 || code == 126 ? -1 : 1
            if lib.grid { lib.move(delta * (code > 124 ? lib.columns : 1), extend: shift) } else { lib.step(delta) }
        case 51, 117: lib.trash()
        case 49: lib.toggleGrid()
        case 36: if lib.grid { lib.openSelected() }
        case 53:
            if lib.grid { lib.openSelected() }
            else if lib.zoom > 1 { lib.setZoom(1) }
            else if lib.info { lib.info = false }
            else if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        default:
            switch text {
            case "g": lib.toggleGrid()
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
        command(file,"Show in Finder",#selector(reveal),"j")
        file.addItem(.separator())
        file.addItem(withTitle:"Close", action:#selector(NSWindow.performClose(_:)), keyEquivalent:"w")
        file.addItem(.separator())
        for item in actions() { file.addItem(item) }
        let edit = submenu("Edit")
        command(edit,"Undo",#selector(undoLast),"z")
        edit.addItem(.separator())
        // No target, so text fields get these first.
        edit.addItem(withTitle:"Cut",action:#selector(NSText.cut(_:)),keyEquivalent:"x")
        edit.addItem(withTitle:"Copy",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
        edit.addItem(withTitle:"Paste",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
        edit.addItem(withTitle:"Select All",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
        let view = submenu("View")
        command(view,"Toggle Grid",#selector(toggle),"g")
        command(view,"Photo Details",#selector(details),"i")
        view.addItem(.separator())
        command(view,"Zoom In",#selector(zoomIn),"=")
        command(view,"Zoom Out",#selector(zoomOut),"-")
        command(view,"Fit to Window",#selector(fit),"0")
        command(view,"Toggle Full Screen",#selector(full),"f")
        let win = submenu("Window")
        win.addItem(withTitle:"Minimize",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        NSApp.windowsMenu = win
        NSApp.mainMenu = main
    }
    private func actions() -> [NSMenuItem] {
        [("Rename…", #selector(rename), "e"), ("Move to…", #selector(moveTo), "m"),
         ("Copy to…", #selector(copyTo), "c"), ("Move to Trash", #selector(trash), "\u{8}")].map { title, action, key in
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            if key == "m" || key == "c" { item.keyEquivalentModifierMask = [.command, .shift] }
            item.target = self
            return item
        }
    }
    func photoMenu() -> NSMenu {
        let menu = NSMenu()
        let show = menu.addItem(withTitle: "Show in Finder", action: #selector(reveal), keyEquivalent: "")
        show.target = self
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        for item in actions() { menu.addItem(item) }
        return menu
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(undoLast) {
            item.title = lib.undos.last.map { "Undo \($0.verb)" } ?? "Undo"
            return NSApp.modalWindow == nil && !lib.undos.isEmpty
        }
        if NSApp.modalWindow != nil { return false }
        switch item.action {
        case #selector(rename): return lib.targets.count == 1
        case #selector(moveTo), #selector(copyTo), #selector(trash), #selector(reveal), #selector(copy(_:)): return !lib.targets.isEmpty
        case #selector(selectAll(_:)): return lib.grid
        default: return true
        }
    }
    @objc func rename() { lib.askRename() }
    @objc func moveTo() { lib.askSend(copy: false) }
    @objc func copyTo() { lib.askSend(copy: true) }
    @objc func trash() { lib.trash() }
    @objc func undoLast() { lib.undo() }
    @objc func copy(_ sender: Any?) { lib.copyFiles() }
    @objc func selectAll(_ sender: Any?) { lib.selectAll() }
    @objc func choose() { lib.choose() }
    @objc func reload() { if let folder = lib.root { lib.open(folder) } }
    @objc func reveal() { lib.reveal() }
    @objc func details() { if lib.grid { lib.openSelected() }; lib.info.toggle() }
    @objc func toggle() { lib.toggleGrid() }
    @objc func full() { window.toggleFullScreen(nil) }
    @objc func zoomIn() { lib.setZoom(lib.zoom * 1.4) }
    @objc func zoomOut() { lib.setZoom(lib.zoom / 1.4) }
    @objc func fit() { lib.setZoom(1) }
}
