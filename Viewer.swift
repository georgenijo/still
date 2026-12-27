import SwiftUI
import AppKit

private let charcoal = Color(white: 0.105)
private let canvas = Color(white: 0.065)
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

struct Header: View {
    @ObservedObject var lib: Library
    @State private var over = false
    var body: some View {
        ZStack {
            if let file = lib.current {
                VStack(spacing: 2) {
                    Text(lib.grid ? lib.name : file.name).font(.system(size: 13, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Text(lib.grid ? lib.selected.count > 1 ? "\(lib.selected.count.formatted()) of \(photoCount(lib.files.count)) selected" : photoCount(lib.files.count) : "\(lib.index+1) of \(lib.files.count)")
                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                }.padding(.horizontal, 262)
            } else { Text("Still").fontWeight(.semibold) }
            HStack(spacing: 4) {
                Menu {
                    Button("Open folder…") { lib.choose() }
                    if let folder = lib.root {
                        Button("Rescan folder") { lib.open(folder) }
                    }
                    Picker("Sort by", selection: Binding(get: { lib.order }, set: { lib.sort(by: $0) })) {
                        ForEach(Order.allCases, id: \.self) { Text($0.rawValue) }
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
                        Divider().frame(height: 16).padding(.horizontal, 6)
                    }
                    Tool(symbol: "trash", hint: "Move to Trash (Delete)") { lib.trash() }
                    Tool(symbol: lib.grid ? "rectangle" : "square.grid.2x2", hint: lib.grid ? "Single photo (Space)" : "Grid (Space)") { lib.toggleGrid() }
                }
                Tool(symbol: "arrow.up.left.and.arrow.down.right", hint: "Full screen (F)") { NSApp.keyWindow?.toggleFullScreen(nil) }
            }.padding(.leading, 86).padding(.trailing, 14)
        }.frame(height: 54).background(charcoal)
    }
}

struct Stage: View {
    @ObservedObject var lib: Library
    @State private var over = false
    var body: some View {
        ZStack {
            StagePicture(lib: lib)
            if lib.failed {
                VStack(spacing: 14) {
                    Image(systemName: "photo.badge.exclamationmark").font(.largeTitle)
                    Text("Couldn’t read this photo.").font(.headline)
                    Button("Try again") { lib.retry() }
                }
            }
            if lib.files.count > 1 {
                HStack {
                    arrow(-1)
                    Spacer()
                    arrow(1)
                }.padding(.horizontal, 16).opacity(over ? 1 : 0.8)
            }
            if lib.zoom > 1 {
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
                field("Size",lib.current.map { ByteCountFormatter.string(fromByteCount: Int64($0.size), countStyle: .file) })
                field("Taken",lib.photo?.taken)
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
                if toast.undo {
                    Button("Undo") { lib.undo() }.buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(honey).help("Undo (⌘Z)")
                }
            }.font(.system(size: 13)).padding(.horizontal, 16).padding(.vertical, 10)
                .background(Color(white: 0.17), in: Capsule()).overlay(Capsule().stroke(.white.opacity(0.1)))
                .frame(maxWidth: 520)
        }
    }
}

struct Viewer: View {
    @ObservedObject var lib: Library
    var body: some View {
        VStack(spacing:0) {
            Header(lib:lib)
            if lib.busy && lib.files.isEmpty {
                Spacer()
                ProgressView("Looking for photos…").controlSize(.small)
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
                    Stage(lib:lib)
                    if lib.info { Details(lib:lib) }
                }
                Thumbs(lib: lib, strip: true).frame(height: 87).background(charcoal)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).background(canvas)
            .overlay(alignment: .bottom) { ToastView(lib: lib).padding(.bottom, lib.grid || lib.files.isEmpty ? 22 : 105) }
            .foregroundStyle(.white).preferredColorScheme(.dark).ignoresSafeArea()
    }
}
