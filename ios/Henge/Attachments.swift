import SwiftUI
import UniformTypeIdentifiers

/// Files for Claude Code (logs, text, PDFs, anything): copied from the Files picker into Projects/Attachments
/// (seen in Files), then their paths typed into the terminal without return, like Screenshots.
enum Attachments {
    static var folder: URL { TerminalSession.projects.appendingPathComponent("Attachments", isDirectory: true) }

    /// A name that is safe to type in a shell prompt: no spaces or odd characters.
    static func safeName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        var out = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        while out.hasPrefix(".") { out.removeFirst() }
        return out.isEmpty ? "file" : out
    }

    /// Copies what was picked; returns the copies' paths and how many failed.
    static func save(_ urls: [URL]) -> (paths: [String], failed: Int) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var paths: [String] = [], failed = 0
        for src in urls {
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            let name = safeName(src.lastPathComponent)
            let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
            var dst = folder.appendingPathComponent(name)
            var n = 2
            while fm.fileExists(atPath: dst.path) {
                dst = folder.appendingPathComponent(ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)"); n += 1
            }
            // Pictures picked from Files are shrunk like screenshots; everything else is copied as is.
            let isImage = UTType(filenameExtension: src.pathExtension)?.conforms(to: .image) == true
            if isImage, let data = try? Data(contentsOf: src), let jpeg = Screenshots.jpeg(from: data) {
                dst = dst.deletingPathExtension().appendingPathExtension("jpg")
                if (try? jpeg.write(to: dst)) != nil { paths.append(dst.path); continue }
            }
            let coordinator = NSFileCoordinator()
            var copied = false
            coordinator.coordinate(readingItemAt: src, options: .withoutChanges, error: nil) { readURL in
                copied = (try? fm.copyItem(at: readURL, to: dst)) != nil
            }
            if copied { paths.append(dst.path) } else { failed += 1 }
        }
        return (paths, failed)
    }

    @MainActor static func send(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        let session = TerminalSession.shared
        session.note("Copying \(urls.count) file\(urls.count == 1 ? "" : "s")…")
        let (paths, failed) = await Task.detached(priority: .userInitiated) { save(urls) }.value
        if !paths.isEmpty { session.paste(paths.joined(separator: " ") + " ") }
        session.note(paths.isEmpty ? "Couldn't open the file"
                     : "Added \(paths.count) file\(paths.count == 1 ? "" : "s")" + (failed > 0 ? ", \(failed) failed" : "") + ": type your question, then return")
    }
}

/// Shows the Files picker with UIKit. SwiftUI's .fileImporter broke here (several in one screen fight,
/// and Open did nothing), so this presents UIDocumentPickerViewController from the top screen instead.
/// asCopy gives files the app may read without security-scoped access.
final class DocPicker: NSObject, UIDocumentPickerDelegate {
    static let shared = DocPicker()
    private var onPicked: () -> Void = {}

    @MainActor func present(onPicked: @escaping () -> Void) {
        self.onPicked = onPicked
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        vc.allowsMultipleSelection = true
        vc.delegate = self
        guard let top = Self.topViewController() else {
            TerminalSession.shared.note("Couldn't open the Files picker"); return
        }
        top.present(vc, animated: true)
    }

    @MainActor static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard !urls.isEmpty else { return }
        let done = onPicked
        Task { @MainActor in
            done()
            await Attachments.send(urls)
            // The picker's own copies sit in tmp; the real ones are in Projects/Attachments now.
            for u in urls where u.path.contains("/tmp/") { try? FileManager.default.removeItem(at: u) }
        }
    }
}

/// The paperclip button: pick files (logs, text, PDFs…) in the Files picker and they land in Claude's prompt.
struct FilePicker<Label: View>: View {
    @ViewBuilder var label: () -> Label
    var onPicked: () -> Void = {}

    var body: some View {
        Button { DocPicker.shared.present(onPicked: onPicked) } label: { label() }
    }
}
