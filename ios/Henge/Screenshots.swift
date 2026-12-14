import SwiftUI
import UIKit
import PhotosUI
import AVFoundation
import Speech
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
            // twelve at most) and what is said in it as text, beside the video itself in Attachments (for an app that
            // should play it).
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let movie = try? await item.loadTransferable(type: PickedMovie.self) else { failed += 1; continue }
                let stills = await frames(of: movie.url)
                for (k, jpeg) in stills.enumerated() {
                    let url = folder.appendingPathComponent("\(base)-video\(i + 1)-\(String(format: "%02d", k + 1)).jpg")
                    if (try? jpeg.write(to: url)) != nil { paths.append(url.path) }
                }
                try? fm.createDirectory(at: Attachments.folder, withIntermediateDirectories: true)
                // What is said in it, as text with times: the models read that, they do not hear.
                if let text = await transcript(of: movie.url) {
                    let url = Attachments.folder.appendingPathComponent("\(base)-video\(i + 1)-ton.txt")
                    if (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil { paths.append(url.path) }
                }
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

    /// The speech in a video as text, a line about every six seconds with its time; nil when it has no sound, no speech,
    /// or speech recognition is not allowed. Recognized on the iPhone where it can be (nothing leaves it then).
    static func transcript(of url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else { return nil }
        let allowed: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        guard allowed == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "de-DE")),
              recognizer.isAvailable else { return nil }
        // The sound alone, as m4a: the recognizer reads audio files.
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("speech-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: audio) }
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { return nil }
        export.outputURL = audio
        export.outputFileType = .m4a
        let exported: Bool = await withCheckedContinuation { c in
            export.exportAsynchronously { c.resume(returning: export.status == .completed) }
        }
        guard exported else { return nil }
        let request = SFSpeechURLRecognitionRequest(url: audio)
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        var task: SFSpeechRecognitionTask?
        let result: SFSpeechRecognitionResult? = await withCheckedContinuation { c in
            var done = false
            task = recognizer.recognitionTask(with: request) { result, error in
                guard !done else { return }
                if let result, result.isFinal { done = true; c.resume(returning: result) }
                else if error != nil { done = true; c.resume(returning: nil) }
            }
        }
        _ = task
        guard let transcription = result?.bestTranscription, !transcription.formattedString.isEmpty else { return nil }
        func clock(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
        var lines: [String] = [], words: [String] = [], start: TimeInterval = 0
        for segment in transcription.segments {
            if words.isEmpty { start = segment.timestamp }
            words.append(segment.substring)
            if segment.timestamp - start >= 6 { lines.append("[\(clock(start))] " + words.joined(separator: " ")); words = [] }
        }
        if !words.isEmpty { lines.append("[\(clock(start))] " + words.joined(separator: " ")) }
        return "Gesprochener Text im Video (automatisch erkannt, kann Fehler enthalten):\n\n" + lines.joined(separator: "\n") + "\n"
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
