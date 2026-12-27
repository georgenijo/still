import SwiftUI
import AppKit

@main @MainActor
final class StillApp: NSObject, NSApplicationDelegate {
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
            return self.handle(event.keyCode,event.charactersIgnoringModifiers?.lowercased() ?? "") ? nil : event
        }
        let center = NSWorkspace.shared.notificationCenter
        for notice in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(self, selector: #selector(drivesChanged), name: notice, object: nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        lib.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @objc func drivesChanged(_ note: Notification) {
        lib.refreshDrives()
        guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL, let folder = lib.root,
              folder.path == url.path || folder.path.hasPrefix(url.path + "/") else { return }
        lib.open(folder)
    }
    func handle(_ code: UInt16, _ text: String) -> Bool {
        switch code {
        case 123: lib.step(-1)
        case 124: lib.step(1)
        case 125,126:
            let cols = max(1, Int((window.frame.width - 27) / (lib.cellWidth + 13)))
            lib.step((code == 125 ? 1 : -1) * (lib.grid ? cols : 1))
        case 49: lib.toggleGrid()
        case 36: lib.grid = false
        case 53:
            if lib.grid { lib.grid = false }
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
    @objc func choose() { lib.choose() }
    @objc func reload() { if let folder = lib.root { lib.open(folder) } }
    @objc func reveal() { lib.reveal() }
    @objc func details() { lib.grid = false; lib.info.toggle() }
    @objc func toggle() { lib.toggleGrid() }
    @objc func full() { window.toggleFullScreen(nil) }
    @objc func zoomIn() { lib.setZoom(lib.zoom * 1.4) }
    @objc func zoomOut() { lib.setZoom(lib.zoom / 1.4) }
    @objc func fit() { lib.setZoom(1) }
}
