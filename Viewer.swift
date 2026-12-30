import SwiftUI
import AppKit

private let charcoal = Color(white: 0.105)
private let canvas = Color(white: 0.065)
let ruby = Color(red: 0.93, green: 0.33, blue: 0.31)
let honey = Color(red: 1, green: 0.8, blue: 0.48)

struct Tool: View {
    let symbol: String
    let hint: String
    var selected = false
    var action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .frame(width: 34, height: 32)
                .foregroundStyle(selected ? honey : .white.opacity(0.87))
                .background(.white.opacity(selected ? 0.105 : over ? 0.075 : 0), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { over = $0 }.help(hint).accessibilityLabel(hint)
    }
}

/// Always in view once something is rejected, so clearing the rejects needs no hunting.
struct TrashRejects: View {
    @ObservedObject var lib: Library
    let short: Bool
    @State private var over = false
    var body: some View {
        let count = lib.rejects.formatted(), all = "Move \(lib.rejects == 1 ? "1 reject" : "all \(count) rejects") to the Trash…"
        Button { lib.trashRejects() } label: {
            HStack(spacing: 6) {
                Image(systemName: "trash.fill").font(.system(size: 11))
                Text(short ? count : "Trash \(count) \(lib.rejects == 1 ? "reject" : "rejects")…").font(.system(size: 12, weight: .semibold)).monospacedDigit()
            }.fixedSize().padding(.horizontal, 10).frame(height: 32)
                .background(ruby.opacity(over ? 0.95 : 0.75), in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { over = $0 }.disabled(lib.busy).help(all).accessibilityLabel(all)
    }
}

struct Header: View {
    @ObservedObject var lib: Library
    @State private var over = false
    var body: some View { GeometryReader { bar(wide: $0.size.width >= 940) }.frame(height: 54) }
    private func bar(wide: Bool) -> some View {
        ZStack {
            if let file = lib.current {
                VStack(spacing: 2) {
                    Text(lib.grid ? lib.name : file.name).font(.system(size: 13, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Text(lib.grid ? lib.selected.count > 1 ? "\(lib.selected.count.formatted()) of \(photoCount(lib.files)) selected" : photoCount(lib.files) : lib.comparing ? "Comparing \(photoCount(lib.selected.count))" : "\(lib.index+1) of \(lib.files.count)\(lib.edits[file] == nil ? "" : "  ·  Edited")")
                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                }.padding(.horizontal, wide && lib.rejects > 0 ? 396 : 328)
            } else { Text("Still").fontWeight(.semibold) }
            HStack(spacing: 4) {
                Menu {
                    Button("Open folder…") { lib.choose() }
                    if let folder = lib.root {
                        Button("Rescan folder") { lib.open(folder) }
                    }
                    if !lib.all.isEmpty { Button("Copy keepers to…") { lib.askKeep() }.disabled(lib.busy) }
                    if let drive = lib.drive { Button("Eject \(FileManager.default.displayName(atPath: drive.path))") { lib.eject() } }
                    Divider()
                    Picker("Sort by", selection: Binding(get: { lib.order }, set: { lib.sort(by: $0) })) {
                        ForEach(Order.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    Picker("Show", selection: Binding(get: { lib.filter }, set: { lib.show($0) })) {
                        ForEach(Filter.allCases, id: \.self) { filter in
                            Text(lib.count(filter).map { "\(filter.rawValue) (\($0.formatted()))" } ?? "\(filter.rawValue)")
                        }
                    }
                    let recent = lib.recents.filter { $0 != lib.root?.path }
                    if !recent.isEmpty {
                        Menu("Recent folders") {
                            ForEach(recent, id: \.self) { path in
                                Button(FileManager.default.displayName(atPath: path)) { lib.open(URL(fileURLWithPath: path, isDirectory: true)) }.help(path)
                            }
                            Divider()
                            Button("Clear") { lib.setRecents([]) }
                        }
                    }
                    Divider()
                    ForEach(lib.volumes, id: \.self) { drive in
                        Button { lib.open(drive) } label: {
                            Label(drive.lastPathComponent, systemImage: drive.path == lib.root?.path ? "checkmark" : "externaldrive")
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: lib.volumes.contains(where: { $0.path == lib.root?.path }) ? "externaldrive.fill" : "folder.fill")
                            .foregroundStyle(honey).font(.system(size: 15))
                        Text(lib.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Image(systemName:"chevron.down").font(.system(size:10, weight:.semibold)).foregroundStyle(.secondary)
                    }.padding(.horizontal, 10).frame(height: 32)
                        .background(.white.opacity(over ? 0.1 : 0.05), in: RoundedRectangle(cornerRadius: 9))
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .frame(maxWidth: 164, alignment: .leading).onHover { over = $0 }.help("Choose a drive or folder (⌘O)")
                if lib.rejects > 0 { TrashRejects(lib: lib, short: !wide).padding(.leading, 4) }
                Spacer()
                if lib.skipped > 0 {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(honey)
                        .help("Couldn’t read \(lib.skipped) items. Check folder access and rescan.")
                }
                if lib.current != nil {
                    if lib.grid {
                        Image(systemName:"square.grid.3x3").foregroundStyle(.secondary)
                        Slider(value: $lib.cellWidth, in: 135...360).frame(width: 88).controlSize(.small).tint(honey)
                            .accessibilityLabel("Thumbnail size")
                        Divider().frame(height: 16).padding(.horizontal, 6)
                    } else {
                        Tool(symbol: lib.zoom > 1 ? "minus.magnifyingglass" : "plus.magnifyingglass", hint: "Zoom or fit (Z)", selected: lib.zoom > 1) { lib.setZoom(lib.zoom > 1 ? 1 : 2) }
                        Tool(symbol: "info.circle", hint: "Photo details (I)", selected: lib.info) { lib.info.toggle() }
                        Tool(symbol: "slider.horizontal.3", hint: "Edit (E)", selected: lib.editing && !lib.info && !lib.comparing && lib.current?.isVideo != true) { if lib.info { lib.info = false; lib.editing = false }; lib.toggleEditing() }
                        Divider().frame(height: 16).padding(.horizontal, 6)
                    }
                    if lib.files.count > 1 {
                        Tool(symbol: "rectangle.split.2x1", hint: lib.comparing ? "Stop comparing (C)" : lib.grid && lib.selected.count > 1 ? "Compare selected (C)" : "Compare with the next photo (C)", selected: lib.comparing) { lib.compare() }
                    }
                    Tool(symbol: "trash", hint: "Move to Trash (Delete)") { lib.trash() }
                    Tool(symbol: lib.grid ? "rectangle" : "square.grid.2x2", hint: lib.grid ? "Single photo (Space)" : "Grid (Space)") { lib.toggleGrid() }
                }
                Tool(symbol: "arrow.up.left.and.arrow.down.right", hint: "Full screen (F)") { NSApp.keyWindow?.toggleFullScreen(nil) }
            }.padding(.leading, 86).padding(.trailing, 14)
        }.frame(height: 54).background(charcoal)
    }
}

struct Flag: View {
    let mark: Mark
    let on: Bool
    let action: () -> Void
    var body: some View {
        let pick = mark == .pick, name = pick ? "Pick" : "Reject", key = pick ? "P" : "X"
        Button(action: action) {
            Label(name, systemImage: pick ? "checkmark" : "xmark").font(.system(size: 12, weight: .semibold)).fixedSize()
                .foregroundStyle(on && pick ? .black : .white).padding(.horizontal, 12).padding(.vertical, 7)
                .background(on ? pick ? honey : ruby : .black.opacity(0.6), in: Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain).help(on ? "Remove mark (\(key))" : "\(name) (\(key))").accessibilityLabel(on ? "\(name), marked" : name)
    }
}

struct Stage: View {
    @ObservedObject var lib: Library
    @State private var over = false
    var body: some View {
        ZStack {
            StagePicture(lib: lib, photo: lib.photo, item: lib.current, inset: lib.draft == nil ? 0 : CropFrame.inset)
            if lib.draft != nil, let size = lib.uncroppedSize { CropFrame(lib: lib, size: size) }
            if let player = lib.watching { Screen(player: player) }
            else if lib.current?.isVideo == true && !lib.playing && !lib.failed { PlayButton(lib: lib) }
            if lib.failed {
                VStack(spacing: 14) {
                    Image(systemName: "photo.badge.exclamationmark").font(.largeTitle)
                    Text("Couldn’t read this \(lib.current?.isVideo == true ? "video" : "photo").").font(.headline)
                    Button("Try again") { lib.retry() }
                }
            }
            if lib.playing && lib.paused {
                VStack { Spacer(); Label("Paused", systemImage: "pause.fill").font(.system(size: 12, weight: .medium)).padding(.horizontal, 13).padding(.vertical, 7).background(.black.opacity(0.6), in: Capsule()).padding(24) }
            }
            if lib.files.count > 1 && lib.draft == nil && !lib.playing {
                HStack {
                    arrow(-1)
                    Spacer()
                    arrow(1)
                }.padding(.horizontal, 16).opacity(over ? 1 : 0.8)
            }
            let mark = lib.current.flatMap { lib.marks[$0] }
            if lib.current != nil && lib.draft == nil && !lib.playing && (over || mark != nil) {
                VStack { Spacer()
                    HStack(spacing: 8) {
                        if over || mark == .pick { Flag(mark: .pick, on: mark == .pick) { lib.mark(.pick) } }
                        if over || mark == .reject { Flag(mark: .reject, on: mark == .reject) { lib.mark(.reject) } }
                        Spacer()
                    }.padding(16)
                }
            }
            if lib.zoom > 1 && lib.watching == nil {
                VStack { Spacer()
                    Button("\(Int(lib.zoom * 100))%   ·   Fit") { lib.setZoom(1) }
                        .buttonStyle(.plain).font(.system(size:12, weight:.medium)).monospacedDigit()
                        .padding(.horizontal, 13).padding(.vertical, 7).background(.black.opacity(0.72), in: Capsule()).padding(16)
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle()).onHover { over = $0 }
    }
    func arrow(_ step: Int) -> some View {
        Button { lib.step(step) } label: {
            Image(systemName: step == 1 ? "chevron.right" : "chevron.left")
                .font(.system(size: 17,weight:.medium)).frame(width: 40,height: 40)
                .background(.black.opacity(0.48), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.12)))
        }.buttonStyle(.plain).help(step == 1 ? "Next (→)" : "Previous (←)").accessibilityLabel(step == 1 ? "Next photo" : "Previous photo")
    }
}

struct Details: View {
    @ObservedObject var lib: Library
    func field(_ title: String, _ value: String?) -> some View {
        Group {
            if let value {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).foregroundStyle(.secondary).font(.system(size: 11))
                    Text(value).font(.system(size: 13)).textSelection(.enabled).lineLimit(5).truncationMode(.middle)
                }
            }
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                field("File",lib.current?.name)
                field("Dimensions",lib.photo?.pixels)
                if lib.photo?.damaged == true { field("Problem", "This file is damaged or incomplete, so part of it may be missing.") }
                field("Length",lib.photo?.length)
                field("Size",lib.current.map { ByteCountFormatter.string(fromByteCount: Int64($0.size), countStyle: .file) })
                field("Taken",lib.photo?.taken)
                field("Camera",lib.photo?.shot?.camera)
                field("Lens",lib.photo?.shot?.lens)
                field("Settings",lib.photo?.shot?.settings)
                if let map = lib.photo?.shot?.map {
                    Button("Show in Maps") { NSWorkspace.shared.open(map) }.help("Opens this photo’s location in Apple Maps")
                }
                field("Modified",lib.current.map { Date(timeIntervalSinceReferenceDate: $0.date).formatted(date: .abbreviated, time: .shortened) })
                field("Folder",lib.current?.folder)
                Button("Show in Finder") { lib.reveal() }.controlSize(.regular)
            }.frame(maxWidth:.infinity,alignment:.leading).padding(22)
        }.frame(width: 224).background(charcoal)
    }
}

struct ToastView: View {
    @ObservedObject var lib: Library
    var body: some View {
        if let toast = lib.toast {
            HStack(spacing: 14) {
                if toast.problem { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(honey) }
                Text(toast.text).lineLimit(3)
                if toast.stop {
                    Button("Stop") { lib.brake?.pull() }.buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(honey)
                }
                if toast.undo {
                    Button("Undo") { lib.undo() }.buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(honey).help("Undo (⌘Z)")
                }
            }.font(.system(size: 13)).padding(.horizontal, 16).padding(.vertical, 10)
                .background(Color(white: 0.17), in: Capsule()).overlay(Capsule().stroke(.white.opacity(0.1)))
                .frame(maxWidth: 520)
        }
    }
}

/// Appears while only some photos are shown, so hidden ones are never a mystery.
struct FilterBar: View {
    @ObservedObject var lib: Library
    @FocusState private var typing: Bool
    private var summary: String {
        if lib.filter == .all { return "\(lib.files.count.formatted()) of \(photoCount(lib.all))" }
        if lib.analysis != nil { return "Looking for \(lib.filter.rawValue.lowercased()) photos" }
        if lib.filter == .similar { return "\(photoCount(lib.files.count)) in \(lib.groupCount == 1 ? "1 group" : "\(lib.groupCount.formatted()) groups") that look alike" }
        return "Showing \(lib.filter.rawValue.lowercased()): \(lib.files.count.formatted()) of \(photoCount(lib.all))"
    }
    var body: some View {
        HStack(spacing: 14) {
            if let find = lib.find {
                TextField("Name or subfolder", text: Binding(get: { find }, set: { lib.search($0) }))
                    .textFieldStyle(.roundedBorder).frame(width: 210).focused($typing).accessibilityLabel("Find photos by name")
                    .onAppear { typing = true }.onChange(of: lib.findAgain) { typing = true }
                    .onSubmit { typing = false }.onExitCommand { lib.search(nil) }
            }
            Text(summary).monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            if lib.filter == .picks && !lib.files.isEmpty {
                Button("Copy picks to…") { lib.askKeep() }.disabled(lib.busy)
            }
            if lib.filter == .similar && !lib.files.isEmpty && lib.analysis == nil {
                Button("Reject all but the sharpest") { lib.keepSharpest() }.help("Marks the others in each group. Nothing is deleted.")
            }
            Button("Show all") { lib.search(nil); lib.show(.all) }
        }.font(.system(size: 12)).controlSize(.small).padding(.horizontal, 18).frame(height: 34).background(charcoal)
    }
}

struct Viewer: View {
    @ObservedObject var lib: Library
    var body: some View {
        VStack(spacing:0) {
            if !lib.playing { Header(lib:lib) }
            if !lib.playing && (lib.filter != .all || lib.find != nil) && !lib.all.isEmpty { FilterBar(lib: lib) }
            if lib.filter.searches, let progress = lib.analysis {
                Spacer()
                Searching(lib: lib, progress: progress)
                Spacer()
            } else if lib.busy && lib.all.isEmpty {
                Spacer()
                ProgressView("Looking for photos…").controlSize(.small)
                Spacer()
            } else if lib.files.isEmpty && !lib.all.isEmpty {
                Spacer()
                VStack(spacing: 16) {
                    if let find = lib.find, !find.isEmpty {
                        Text("No photos match “\(find)”").font(.system(size: 21, weight: .medium))
                    } else {
                    Text(lib.filter == .unmarked ? "Every photo is marked" : lib.filter.searches ? "No \(lib.filter.rawValue.lowercased()) photos found" : "No \(lib.filter.rawValue.lowercased()) yet").font(.system(size: 21, weight: .medium))
                    Text(lib.filter == .similar ? "Nothing here looks like a copy or part of a burst." : lib.filter == .blurry ? "Every photo has something in focus." : lib.filter == .unmarked ? "You’ve been through them all." : "Press P to pick a photo or X to reject it.").foregroundStyle(.secondary)
                    }
                    Button("Show all") { lib.search(nil); lib.show(.all) }.controlSize(.large)
                }
                Spacer()
            } else if lib.files.isEmpty {
                Spacer()
                VStack(spacing: 16) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 42, weight:.light)).foregroundStyle(honey)
                    Text(lib.root == nil ? "Choose a drive or folder" : lib.message == nil && lib.skipped == 0 ? "No photos in \(lib.name)" : "Can’t open \(lib.name)")
                        .font(.system(size: 21, weight: .medium))
                    Text(lib.message ?? (lib.skipped > 0 ? "Check folder access and try again." : "Still also looks inside subfolders.")).foregroundStyle(.secondary)
                    HStack {
                        if let root = lib.root { Button("Try again") { lib.open(root) } }
                        Button("Open folder…") { lib.choose() }.keyboardShortcut(.defaultAction)
                    }.controlSize(.large)
                }
                Spacer()
            } else if lib.grid { Thumbs(lib: lib, strip: false) }
            else {
                HStack(spacing:0) {
                    if lib.comparing { Compare(lib: lib) } else { Stage(lib:lib) }
                    if lib.playing { EmptyView() } else if lib.info { Details(lib:lib) } else if lib.editing && lib.current?.isVideo != true { EditPanel(lib: lib) }
                }
                if !lib.comparing && !lib.playing { Thumbs(lib: lib, strip: true).frame(height: 87).background(charcoal) }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).background(canvas)
            .overlay(alignment: .bottom) { ToastView(lib: lib).padding(.bottom, lib.grid || lib.files.isEmpty ? 22 : lib.comparing ? 60 : 105) }
            .foregroundStyle(.white).preferredColorScheme(.dark).ignoresSafeArea()
    }
}
