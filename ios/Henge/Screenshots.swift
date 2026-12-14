import SwiftUI
import UIKit
import PhotosUI
import AVFoundation
import UniformTypeIdentifiers

/// A video picked in Photos, copied to a file of our own (the picker's copy is gone when the import returns).
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("picked-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return Self(url: copy)
        }
    }
}

/// Pictures for Claude Code: saved as files in Projects/Screenshots (seen in Files), then their paths typed into the terminal
/// (without return), so Claude reads them and the person can add a question first.
enum Screenshots {
    static var folder: URL { TerminalSession.projects.appendingPathComponent("Screenshots", isDirectory: true) }

    /// Long side at most 1568 points (what Claude looks at anyway), JPEG 0.85: small, and text stays readable.
    static func jpeg(from data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let s = image.size
        let f = min(1, 1568 / max(s.width, s.height, 1))
        let size = CGSize(width: max(1, (s.width * f).rounded()), height: max(1, (s.height * f).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            .jpegData(compressionQuality: 0.85)
    }

    /// Saves what was picked; returns the saved files' paths and how many could not be read.
    static func save(_ items: [PhotosPickerItem]) async -> (paths: [String], failed: Int) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let base = "shot-" + stamp.string(from: Date())
        var paths: [String] = [], failed = 0
        for (i, item) in items.enumerated() {
            // A video: the AI models look at pictures, not videos, so it comes in as stills (about one a second,
            // twelve at most) beside the video itself in Attachments (for an app that should play it).
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let movie = try? await item.loadTransferable(type: PickedMovie.self) else { failed += 1; continue }
                let stills = await frames(of: movie.url)
                for (k, jpeg) in stills.enumerated() {
                    let url = folder.appendingPathComponent("\(base)-video\(i + 1)-\(String(format: "%02d", k + 1)).jpg")
                    if (try? jpeg.write(to: url)) != nil { paths.append(url.path) }
                }
                try? fm.createDirectory(at: Attachments.folder, withIntermediateDirectories: true)
                let keep = Attachments.folder.appendingPathComponent("\(base)-video\(i + 1).\(movie.url.pathExtension.isEmpty ? "mov" : movie.url.pathExtension)")
                try? fm.removeItem(at: keep)
                if (try? fm.moveItem(at: movie.url, to: keep)) != nil { paths.append(keep.path) } else { try? fm.removeItem(at: movie.url) }
                if stills.isEmpty { failed += 1 }
                continue
            }
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let jpeg = await Task.detached(priority: .userInitiated, operation: { jpeg(from: data) }).value else { failed += 1; continue }
            var url = folder.appendingPathComponent(items.count == 1 ? "\(base).jpg" : "\(base)-\(i + 1).jpg")
            var n = 2
            while fm.fileExists(atPath: url.path) { url = folder.appendingPathComponent("\(base)-\(i + 1)-\(n).jpg"); n += 1 }
            if (try? jpeg.write(to: url)) != nil { paths.append(url.path) } else { failed += 1 }
        }
        return (paths, failed)
    }

    /// Stills of a video, evenly spread: about one a second, at most `most`, long side at most 1568 points, JPEG.
    static func frames(of url: URL, most: Int = 12) async -> [Data] {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return [] }
        let seconds = max(CMTimeGetSeconds(duration), 0.1)
        let n = max(1, min(most, Int(seconds.rounded(.up))))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1568, height: 1568)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)
        var stills: [Data] = []
        for i in 0..<n {
            let at = CMTime(seconds: seconds * (Double(i) + 0.5) / Double(n), preferredTimescale: 600)
            guard let got = try? await generator.image(at: at) else { continue }
            if let jpeg = UIImage(cgImage: got.image).jpegData(compressionQuality: 0.85) { stills.append(jpeg) }
        }
        return stills
    }

    /// Types the paths into Claude's prompt, each followed by a space, without pressing return.
    @MainActor static func send(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        let session = TerminalSession.shared
        session.note("Saving \(items.count) picture\(items.count == 1 ? "" : "s")…")
        let (paths, failed) = await save(items)
        if !paths.isEmpty {
            session.paste(paths.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ") + " ")
        }
        session.note(paths.isEmpty ? "Couldn't open the picture"
                     : "Added \(paths.count) picture\(paths.count == 1 ? "" : "s")" + (failed > 0 ? ", \(failed) failed" : "") + ": type your question, then return")
    }
}

/// The photo button: pick up to 6 screenshots or videos and they land in the prompt (a video as stills).
struct ScreenshotPicker<Label: View>: View {
    @ViewBuilder var label: () -> Label
    var onPicked: () -> Void = {}
    @State private var picks: [PhotosPickerItem] = []

    var body: some View {
        PhotosPicker(selection: $picks, maxSelectionCount: 6, matching: .any(of: [.images, .videos])) { label() }
            .onChange(of: picks) { _, items in
                guard !items.isEmpty else { return }
                picks = []
                onPicked()
                Task { await Screenshots.send(items) }
            }
    }
}
