import AVKit
import SwiftUI

private final class Box<T>: @unchecked Sendable { var value: T? }

extension Photo {
    /// Runs async work from a loader thread, which is allowed to wait.
    private static func wait<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) -> T? {
        let box = Box<T>(), done = DispatchSemaphore(value: 0)
        let task = Task.detached { box.value = try? await work(); done.signal() }
        // A damaged file must not hold up the photos behind it.
        guard done.wait(timeout: .now() + 20) == .success else { task.cancel(); return nil }
        return box.value
    }
    /// A frame from near the start of a video, and how long it runs.
    static func poster(_ path: String, limit: Int? = nil) -> (image: CGImage, seconds: Double)? {
        struct Frame: @unchecked Sendable { let image: CGImage; let seconds: Double }
        let found = wait {
            let asset = AVURLAsset(url: URL(fileURLWithPath: path)), length = try await asset.load(.duration).seconds
            let maker = AVAssetImageGenerator(asset: asset)
            maker.appliesPreferredTrackTransform = true
            if let limit { maker.maximumSize = CGSize(width: limit, height: limit) }
            // The very first frame is often black.
            let at = CMTime(seconds: length.isFinite ? min(1, length / 4) : 0, preferredTimescale: 600)
            return Frame(image: try await maker.image(at: at).image, seconds: length.isFinite ? length : 0)
        }
        return found.map { ($0.image, $0.seconds) }
    }
    static func video(_ path: String) -> Photo? {
        guard let (image, seconds) = poster(path), var photo = Photo(surfaces: image) else { return nil }
        photo.pixels = "\(image.width) × \(image.height)"
        photo.seconds = seconds
        return photo
    }
    var length: String? {
        seconds.map { Duration.seconds($0.rounded()).formatted(.time(pattern: $0 >= 3600 ? .hourMinuteSecond : .minuteSecond)) }
    }
}

extension Scan {
    /// The clip inside a Live Photo stays with its photo instead of showing up as a video of its own.
    static func hidingLive(_ items: [Item]) -> [Item] {
        func base(_ item: Item) -> String { (item.path as NSString).deletingPathExtension.lowercased() }
        func short(_ item: Item) -> Bool { item.isVideo && item.size < 20 << 20 && item.path.lowercased().hasSuffix(".mov") }
        let clips = Set(items.filter(short).map(base))
        if clips.isEmpty { return items }
        var stills = [String: Double]()
        for item in items where !item.isVideo && ["heic", "jpg", "jpeg"].contains((item.path as NSString).pathExtension.lowercased()) {
            let base = base(item)
            if clips.contains(base) { stills[base] = item.date }
        }
        return items.filter { item in !(short(item) && stills[base(item)].map { abs($0 - item.date) < 5 } == true) }
    }
}

extension Library {
    /// Plays the video on screen, or pauses it if it is already playing.
    func watch() {
        guard let item = current, item.isVideo, !grid, !comparing, !playing else { return }
        if let player = watching {
            if player.timeControlStatus != .paused { return player.pause() }
            if let end = player.currentItem?.duration, end.isNumeric, player.currentTime() >= end { player.seek(to: .zero) }
            return player.play()
        }
        zoom = 1
        let player = AVPlayer(url: item.url)
        watched = item.id
        watching = player
        player.play()
    }
    func stopWatching() {
        guard let player = watching else { return }
        player.pause()
        // Lets go of the file, so its drive can be ejected.
        player.replaceCurrentItem(with: nil)
        watching = nil
        watched = nil
    }
    /// Says so and returns true when the photo on screen is really a video.
    func refusesEdits() -> Bool {
        guard current?.isVideo == true, targets.allSatisfy(\.isVideo) else { return false }
        say("Videos can’t be edited in Still")
        return true
    }
}

struct Screen: NSViewRepresentable {
    let player: AVPlayer
    /// Leaves the keyboard to Still, so the arrows still change photos.
    final class Player: AVPlayerView { override var acceptsFirstResponder: Bool { false } }
    func makeNSView(context: Context) -> Player {
        let view = Player()
        view.controlsStyle = .floating
        view.player = player
        return view
    }
    func updateNSView(_ view: Player, context: Context) { if view.player !== player { view.player = player } }
    static func dismantleNSView(_ view: Player, coordinator: ()) { view.player = nil }
}

struct PlayButton: View {
    @ObservedObject var lib: Library
    @State private var over = false
    var body: some View {
        VStack(spacing: 10) {
            Button { lib.watch() } label: {
                Image(systemName: "play.fill").font(.system(size: 26)).offset(x: 2).frame(width: 72, height: 72)
                    .background(.black.opacity(over ? 0.75 : 0.55), in: Circle()).overlay(Circle().stroke(.white.opacity(0.25))).contentShape(Circle())
            }.buttonStyle(.plain).onHover { over = $0 }.help("Play (Return)").accessibilityLabel("Play video")
            if let length = lib.photo?.length {
                Text(length).font(.system(size: 12, weight: .medium)).monospacedDigit().padding(.horizontal, 9).padding(.vertical, 4).background(.black.opacity(0.55), in: Capsule())
            }
        }
    }
}
