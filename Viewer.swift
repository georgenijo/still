import SwiftUI
import AppKit

private let charcoal = Color(white: 0.105)
private let canvas = Color(white: 0.065)
private let honey = Color(red: 1, green: 0.8, blue: 0.48)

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
                    Text(lib.grid ? lib.name : file.lastPathComponent).font(.system(size: 13, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Text(lib.grid ? "\(lib.files.count) photo\(lib.files.count == 1 ? "" : "s")" : "\(lib.index+1) of \(lib.files.count)")
                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                }.padding(.horizontal, 252)
            } else { Text("Still").fontWeight(.semibold) }
            HStack(spacing: 4) {
                Menu {
                    Button("Open folder…") { lib.choose() }
                    if let folder = lib.root {
                        Button("Rescan folder") { lib.open(folder) }
                    }
                    Divider()
                    ForEach(lib.volumes, id: \.self) { drive in
                        Button { lib.open(drive) } label: {
                            Label(drive.lastPathComponent, systemImage: drive == lib.root ? "checkmark" : "externaldrive")
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: lib.volumes.contains(where: { $0 == lib.root }) ? "externaldrive.fill" : "folder.fill")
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
                    Tool(symbol: lib.grid ? "rectangle" : "square.grid.2x2", hint: lib.grid ? "Single photo (Space)" : "Grid (Space)") { lib.toggleGrid() }
                }
                Tool(symbol: "arrow.up.left.and.arrow.down.right", hint: "Full screen (F)") { NSApp.keyWindow?.toggleFullScreen(nil) }
            }.padding(.leading, 86).padding(.trailing, 14)
        }.frame(height: 54).background(charcoal)
    }
}

struct Thumbnail: View {
    let file: URL
    let images: Images
    let active: Bool
    @State private var picture: CGImage?
    @State private var failed = false
    @State private var over = false
    var body: some View {
        GeometryReader { box in
            ZStack {
                Color.white.opacity(0.05)
                if let picture {
                    Image(decorative: picture, scale: 1).resizable().scaledToFill()
                } else if failed { Image(systemName: "photo.badge.exclamationmark") }
            }
            .frame(width: box.size.width, height: box.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .opacity(active || over ? 1 : 0.82)
            .overlay { RoundedRectangle(cornerRadius: 7).inset(by: -2.5).stroke(active ? honey : over ? .white.opacity(0.55) : .clear, lineWidth: 2) }
        }
        .onHover { over = $0 }
        .help(file.lastPathComponent).accessibilityLabel(file.lastPathComponent)
        .task(id: file) {
            let result = await images.load(file)
            guard !Task.isCancelled else { return }
            picture = result?.image
            failed = result == nil
        }
    }
}

struct Filmstrip: View {
    @ObservedObject var lib: Library
    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(lib.files.indices, id: \.self) { i in
                            Button { lib.select(i) } label: {
                                Thumbnail(file: lib.files[i], images: lib.small, active: i == lib.index).frame(width: 76,height: 55)
                            }.buttonStyle(.plain).id(i)
                        }
                    }.padding(.horizontal, 18).frame(minWidth: geo.size.width, minHeight: geo.size.height)
                }
                .onAppear { proxy.scrollTo(lib.index, anchor: .center) }
                .onChange(of: lib.index) { _, position in
                    withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo(position, anchor: .center) }
                }
            }
        }.frame(height: 87).background(charcoal)
    }
}

struct SheetView: View {
    @ObservedObject var lib: Library
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: lib.cellWidth), spacing: 13)], spacing: 13) {
                    ForEach(lib.files.indices, id: \.self) { i in
                        Button { lib.select(i); lib.grid = false } label: {
                            Thumbnail(file: lib.files[i], images: lib.small, active: i == lib.index)
                                .aspectRatio(4/3, contentMode: .fit)
                        }.buttonStyle(.plain).id(i)
                    }
                }.padding(20)
            }
            .onAppear { proxy.scrollTo(lib.index, anchor: .center) }
            .onChange(of: lib.index) { _, i in proxy.scrollTo(i) }
        }
    }
}

struct ZoomView: View {
    @ObservedObject var lib: Library
    let image: CGImage
    @GestureState private var dragging = CGSize.zero
    @GestureState private var pinch: CGFloat = 1
    func clamp(_ move: CGSize, _ size: CGSize, _ scale: CGFloat) -> CGSize {
        let factor = min(size.width / CGFloat(image.width), size.height / CGFloat(image.height)) * scale
        let x = max(0, (CGFloat(image.width) * factor - size.width)/2)
        let y = max(0, (CGFloat(image.height) * factor - size.height)/2)
        return CGSize(width: max(-x, min(x, move.width)), height: max(-y, min(y, move.height)))
    }
    var body: some View {
        GeometryReader { geo in
            let scale = min(8, max(1, lib.zoom * pinch))
            let pos = CGSize(width: lib.offset.width + dragging.width, height: lib.offset.height + dragging.height)
            Image(decorative: image, scale: 1).resizable().scaledToFit()
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(scale)
                .offset(clamp(pos,geo.size,scale))
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { point in
                    if lib.zoom > 1 { lib.setZoom(1) }
                    else {
                        lib.setZoom(2)
                        lib.offset = clamp(CGSize(width: geo.size.width - point.x*2, height: geo.size.height - point.y*2), geo.size, 2)
                    }
                }
                .gesture(DragGesture().updating($dragging) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        if lib.zoom == 1 && abs(value.translation.width) > 65 { lib.step(value.translation.width < 0 ? 1 : -1) }
                        else {
                            let moved = CGSize(width: lib.offset.width + value.translation.width, height: lib.offset.height + value.translation.height)
                            lib.offset = clamp(moved, geo.size, lib.zoom)
                        }
                    })
                .simultaneousGesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { value in
                        lib.zoom = max(1, min(8, lib.zoom * value.magnification))
                        lib.offset = clamp(lib.offset, geo.size, lib.zoom)
                    })
        }.clipped()
    }
}

struct Stage: View {
    @ObservedObject var lib: Library
    @State private var over = false
    var body: some View {
        ZStack {
            if let photo = lib.photo {
                ZoomView(lib: lib, image: photo.image).id(lib.current)
            } else if lib.failed {
                VStack(spacing: 14) {
                    Image(systemName: "photo.badge.exclamationmark").font(.largeTitle)
                    Text("Couldn’t read this photo.").font(.headline)
                    Button("Try again") { lib.select(lib.index) }
                }
            } else { ProgressView().controlSize(.small) }
            if lib.files.count > 1 {
                HStack {
                    arrow(-1)
                    Spacer()
                    arrow(1)
                }.padding(.horizontal, 16).opacity(over ? 1 : 0.36)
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
        }.buttonStyle(.plain).help(step == 1 ? "Next (→)" : "Previous (←)")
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
                field("File",lib.current?.lastPathComponent)
                field("Dimensions",lib.photo?.pixels)
                field("Size",lib.photo?.size)
                field("Modified",lib.photo?.date)
                field("Folder",lib.current?.deletingLastPathComponent().path)
                Button("Show in Finder") { lib.reveal() }.controlSize(.regular)
            }.frame(maxWidth:.infinity,alignment:.leading).padding(22)
        }.frame(width: 224).background(charcoal)
    }
}

struct Viewer: View {
    @ObservedObject var lib: Library
    var body: some View {
        VStack(spacing:0) {
            Header(lib:lib)
            if lib.busy {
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
            } else if lib.grid { SheetView(lib:lib) }
            else {
                HStack(spacing:0) {
                    Stage(lib:lib)
                    if lib.info { Details(lib:lib) }
                }
                Filmstrip(lib:lib)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).background(canvas)
            .foregroundStyle(.white).preferredColorScheme(.dark).ignoresSafeArea()
    }
}
