import SwiftUI
import UIKit
import PhotosUI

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
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let jpeg = await Task.detached(priority: .userInitiated, operation: { jpeg(from: data) }).value else { failed += 1; continue }
            var url = folder.appendingPathComponent(items.count == 1 ? "\(base).jpg" : "\(base)-\(i + 1).jpg")
            var n = 2
            while fm.fileExists(atPath: url.path) { url = folder.appendingPathComponent("\(base)-\(i + 1)-\(n).jpg"); n += 1 }
            if (try? jpeg.write(to: url)) != nil { paths.append(url.path) } else { failed += 1 }
        }
        return (paths, failed)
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

/// The photo button: pick up to 6 screenshots and they land in Claude's prompt.
struct ScreenshotPicker<Label: View>: View {
    @ViewBuilder var label: () -> Label
    var onPicked: () -> Void = {}
    @State private var picks: [PhotosPickerItem] = []

    var body: some View {
        PhotosPicker(selection: $picks, maxSelectionCount: 6, matching: .images) { label() }
            .onChange(of: picks) { _, items in
                guard !items.isEmpty else { return }
                picks = []
                onPicked()
                Task { await Screenshots.send(items) }
            }
    }
}
