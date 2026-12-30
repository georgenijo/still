import AppKit
import SwiftUI

/// Where and how a photo was taken, as far as the file says.
struct Shot: Sendable, Equatable {
    var camera: String?
    var lens: String?
    var settings: String?
    var latitude: Double?
    var longitude: Double?

    init(_ props: [CFString: Any]?) {
        let tiff = props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any], exif = props?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        func text(_ value: Any?) -> String? {
            let plain = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            return plain?.isEmpty == false ? plain : nil
        }
        let make = text(tiff?[kCGImagePropertyTIFFMake]), model = text(tiff?[kCGImagePropertyTIFFModel])
        // Many cameras repeat the maker in the model name.
        if let make, let model, let first = make.split(separator: " ").first, !model.lowercased().hasPrefix(first.lowercased()) { camera = "\(make) \(model)" }
        else { camera = model ?? make }
        lens = text(exif?[kCGImagePropertyExifLensModel])
        func number(_ key: CFString) -> Double? { (exif?[key] as? Double).flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
        func short(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) }
        var parts = [String]()
        if let time = number(kCGImagePropertyExifExposureTime) { parts.append(time < 0.3 ? "1/\(Int(min(1 / time, 1_000_000).rounded())) s" : "\(short(time)) s") }
        if let stop = number(kCGImagePropertyExifFNumber) { parts.append("f/\(short(stop))") }
        if let iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first, iso > 0 { parts.append("ISO \(iso)") }
        if let length = number(kCGImagePropertyExifFocalLength) { parts.append("\(short(length)) mm") }
        settings = parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
        if let gps = props?[kCGImagePropertyGPSDictionary] as? [CFString: Any], let lat = gps[kCGImagePropertyGPSLatitude] as? Double, let lon = gps[kCGImagePropertyGPSLongitude] as? Double,
           (0...90).contains(lat), (0...180).contains(lon), lat != 0 || lon != 0 {
            latitude = gps[kCGImagePropertyGPSLatitudeRef] as? String == "S" ? -lat : lat
            longitude = gps[kCGImagePropertyGPSLongitudeRef] as? String == "W" ? -lon : lon
        }
    }
    var map: URL? {
        guard let latitude, let longitude else { return nil }
        return URL(string: String(format: "maps://?ll=%.6f,%.6f&q=%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), latitude, longitude, latitude, longitude))
    }
}

extension Library {
    static let paces = [3.0, 5, 10]

    func play() {
        guard files.count > 1 else { return }
        stopWatching()
        if grid { openSelected() }
        if comparing { stopComparing(toGrid: false) }
        draft = nil
        zoom = 1
        paused = false
        playing = true
        // Keeps the screen on.
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Slideshow")
        playTask = Task {
            var shown = current?.path, since = Date.now
            while !Task.isCancelled && playing {
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled { return }
                if files.count < 2 { return stopPlaying() }
                // Counts from when the photo is really there, so a slow drive doesn't cut any short.
                if current?.path != shown || paused || (photo?.preview != false && !failed) { shown = current?.path; since = .now; continue }
                if Date.now.timeIntervalSince(since) >= pace { step(1) }
            }
        }
    }
    func stopPlaying() {
        guard playing else { return }
        playing = false
        playTask?.cancel()
        playTask = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    /// Newest first, without repeats.
    nonisolated static func remembering(_ path: String, in list: [String]) -> [String] { Array(([path] + list.filter { $0 != path }).prefix(8)) }
}
