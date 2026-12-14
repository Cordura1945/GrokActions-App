import SwiftUI

/// Fetches Grok Build's program for Macs with Apple chips from xAI into Mac Apps (as `grok`).
/// The app makes it run here itself (MacTerminal: its own home, root certificates, its screen, the build tools), so the
/// program is xAI's, unchanged.
@MainActor
final class GrokInstaller: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = GrokInstaller()
    static let versionKey = "grok.version"
    private static let bases = ["https://x.ai/cli", "https://storage.googleapis.com/grok-build-public-artifacts/cli"]

    @Published var progress: Double?
    @Published var status = ""
    @Published var failed = false
    @Published var version = UserDefaults.standard.string(forKey: GrokInstaller.versionKey) ?? "" {
        didSet { UserDefaults.standard.set(version, forKey: Self.versionKey) }
    }

    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?

    var target: URL { MacAppsStore.folder.appendingPathComponent("grok") }

    func install() {
        guard progress == nil else { return }
        failed = false
        progress = 0
        status = "Suche die neueste Version…"
        Task {
            do {
                var newest: (base: String, version: String)?
                for base in Self.bases {
                    if let url = URL(string: "\(base)/stable"),
                       let (data, response) = try? await URLSession.shared.data(from: url),
                       (response as? HTTPURLResponse)?.statusCode == 200 {
                        let v = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !v.isEmpty, v.count < 40 { newest = (base, v); break }
                    }
                }
                guard let newest else { throw NSError(domain: "Grok", code: 1, userInfo: [NSLocalizedDescriptionKey: "xAI hat keine Version genannt. Ist das iPhone online?"]) }
                status = "Lade Grok Build \(newest.version)…"
                let file = try await download(URL(string: "\(newest.base)/grok-\(newest.version)-macos-aarch64")!)
                let fm = FileManager.default
                try? fm.createDirectory(at: MacAppsStore.folder, withIntermediateDirectories: true)
                try? fm.removeItem(at: target)
                try fm.moveItem(at: file, to: target)
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
                version = newest.version
                status = "Grok Build \(newest.version) ist bereit."
                HengeLog.log("grok", "installed Grok Build \(newest.version)")
                MacAppsStore.shared.reload()
            } catch {
                failed = true
                status = "Download fehlgeschlagen: \(error.localizedDescription)"
                HengeLog.log("grok", "download failed: \(error)")
            }
            progress = nil
        }
    }

    private func download(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            continuation = c
            let s = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
            session = s
            s.downloadTask(with: url).resume()
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                                totalBytesWritten written: Int64, totalBytesExpectedToWrite total: Int64) {
        guard total > 0 else { return }
        let p = Double(written) / Double(total)
        Task { @MainActor in self.progress = p }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file is gone when this returns: move it first.
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent("grok-download-\(UUID().uuidString)")
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let moved = Result { try FileManager.default.moveItem(at: location, to: keep) }
        Task { @MainActor in
            switch (moved, status) {
            case (.success, 200): self.continuation?.resume(returning: keep)
            case (.failure(let e), _): self.continuation?.resume(throwing: e)
            default:
                try? FileManager.default.removeItem(at: keep)
                self.continuation?.resume(throwing: NSError(domain: "Grok", code: status, userInfo: [NSLocalizedDescriptionKey: "xAI antwortete mit \(status)."]))
            }
            self.continuation = nil
            session.finishTasksAndInvalidate()
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        Task { @MainActor in
            self.continuation?.resume(throwing: error)
            self.continuation = nil
        }
    }
}

/// GrokActions' first tab: Grok Build on this iPhone, with the build tools, the toolchain and the IPA at the end.
struct GrokTabView: View {
    @ObservedObject private var store = MacAppsStore.shared
    @ObservedObject private var session = TerminalSession.shared
    @ObservedObject private var jit = JITCoordinator.shared
    @ObservedObject private var installer = GrokInstaller.shared
    @ObservedObject private var agent = GrokAgent.shared
    @State private var showTerminal = false
    @State private var showChat = false
    @State private var chatPrefill: String?
    @State private var jitReady = JITBootstrap.ready
    @AppStorage("grok.name") private var name = ""

    private var grok: MacApp? { store.apps.first { $0.canRun && TerminalSession.isGrok($0) } }
    /// One program per launch: the chat (Grok's agent mode) or the terminal, whichever started first.
    private var blocked: Bool { !agent.started && henge_tl_ran_program() != 0 }
    private var terminalBlocked: Bool { !session.started && henge_tl_ran_program() != 0 }
    private var canOpen: Bool { grok != nil && !blocked && (jitReady || agent.started) }

    // MARK: Look

    private static let blue = Color(red: 30 / 255, green: 136 / 255, blue: 255 / 255)
    private static let deepBlue = Color(red: 10 / 255, green: 40 / 255, blue: 110 / 255)

    private var background: some View {
        ZStack {
            Color.black
            RadialGradient(colors: [Self.deepBlue.opacity(0.85), .clear], center: .init(x: 0.5, y: 0.32), startRadius: 10, endRadius: 420)
            // A few stars.
            Canvas { ctx, size in
                let points: [(CGFloat, CGFloat, CGFloat)] = [(0.12, 0.08, 1.6), (0.82, 0.05, 1.2), (0.9, 0.2, 1.8), (0.07, 0.3, 1.1),
                                                              (0.33, 0.16, 1.0), (0.66, 0.12, 1.4), (0.95, 0.42, 1.0), (0.2, 0.5, 1.3)]
                for (x, y, r) in points {
                    ctx.fill(Path(ellipseIn: CGRect(x: x * size.width, y: y * size.height, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.7)))
                }
            }
        }
        .ignoresSafeArea()
    }

    private var hero: some View {
        VStack(spacing: 10) {
            Image(uiImage: UIImage(named: "GrokActionsLogo") ?? UIImage())
                .resizable().scaledToFit().frame(width: 132, height: 132)
                .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                .shadow(color: Self.blue.opacity(0.55), radius: 24)
            HStack(spacing: 0) {
                Text("Grok").foregroundStyle(.white)
                Text("Actions").foregroundStyle(Self.blue)
            }
            .font(.system(size: 30, weight: .heavy))
            Text(name.isEmpty ? "Hallo 👋" : "Hallo \(name) 👋").font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
            Text(agent.started || session.started ? "Grok läuft. Dein Chat wartet." : "Was bauen wir heute?")
                .font(.system(size: 17)).foregroundStyle(Color(white: 0.75))
        }
        .frame(maxWidth: .infinity).padding(.top, 12).padding(.bottom, 20)
    }

    private func row(_ title: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).font(.system(size: 15)).foregroundStyle(.white)
            Spacer()
            Text(value).font(.system(size: 15)).foregroundStyle(Color(white: 0.7))
        }
        .padding(.horizontal, 16).frame(height: 44)
    }

    private var status: some View {
        VStack(spacing: 0) {
            row("JIT", jitReady ? "An" : "Aus", jitReady ? Desk.good : Desk.bad)
            Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 34)
            row("Grok Build", grok == nil ? "Nicht installiert" : installer.version.isEmpty ? "Installiert" : installer.version,
                grok == nil ? Desk.warn : Desk.good)
            Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 34)
            row("Werkzeuge", "Bauen, Befehle, Suche, GitHub", Self.blue)
            Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 34)
            row("Sitzung", agent.started ? "Chat läuft" : session.started ? "Terminal läuft" : "Nicht gestartet",
                agent.started || session.started ? Self.blue : Color(white: 0.45))
        }
        .glassCard()
        .padding(.bottom, 16)
    }

    /// Starter prompts, as in the GrokActions design: they go into Grok's input; finish the sentence, then return.
    private let starters: [(String, String, String)] = [
        ("lightbulb", "Idee planen", "Plane mit mir eine iPhone-App: "),
        ("hammer", "Neue App bauen", "Bau mir eine iPhone-App (SwiftUI) als IPA in Shared: "),
        ("pencil.and.outline", "App ändern", "Ändere in meinem Projekt "),
        ("ant", "Fehler beheben", "Der Build schlägt fehl, bitte lies das Log und behebe es: "),
    ]

    private var starterGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(starters, id: \.1) { item in
                Button {
                    open(typing: item.2)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.0).font(.system(size: 18)).foregroundStyle(Self.blue).frame(width: 24)
                        Text(item.1).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).frame(height: 58)
                    .glassCard(radius: 29)
                }
                .disabled(!canOpen)
            }
        }
        .padding(.bottom, 16)
    }

    private var openButton: some View {
        Button {
            open(typing: nil)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").font(.system(size: 18))
                Text(agent.started ? "Zurück zum Chat" : "Grok öffnen").font(.system(size: 18, weight: .semibold))
                Spacer()
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 30)).foregroundStyle(Self.blue)
            }
            .foregroundStyle(.white)
            .padding(.leading, 20).padding(.trailing, 10).frame(height: 60)
            .background(Capsule().fill(Color.white.opacity(0.06)))
            .overlay(Capsule().strokeBorder(Self.blue, lineWidth: 1.5))
            .shadow(color: Self.blue.opacity(0.6), radius: 14)
        }
        .disabled(!canOpen)
        .padding(.bottom, 6)
    }

    /// Grok's own screen, for those who want it (and for signing in the first time).
    private var terminalButton: some View {
        Button {
            showTerminal = true
        } label: {
            Label(session.started ? "Zurück zum Terminal" : "Im Terminal öffnen (Profi-Ansicht, Anmeldung)", systemImage: "terminal")
                .font(.system(size: 14, weight: .medium)).foregroundStyle(Self.blue)
        }
        .disabled(grok == nil || terminalBlocked || (!jitReady && !session.started))
        .padding(.bottom, 14)
    }

    private var installCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(grok == nil ? "Grok Build fehlt noch" : "Grok Build aktualisieren", systemImage: "arrow.down.circle")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
            Text(grok == nil ? "Lädt xAIs Grok Build für Macs mit Apple-Chip (rund 190 MB) direkt in Mac Apps. GrokActions bringt es hier zum Laufen."
                 : "Lädt die neueste Version von xAI und ersetzt die bisherige.")
                .font(.system(size: 13)).foregroundStyle(Color(white: 0.7)).fixedSize(horizontal: false, vertical: true)
            if let p = installer.progress {
                ProgressView(value: p).tint(Self.blue)
                Text(installer.status).font(.system(size: 13)).foregroundStyle(Color(white: 0.7))
            } else {
                if !installer.status.isEmpty {
                    Text(installer.status).font(.system(size: 13)).foregroundStyle(installer.failed ? Desk.bad : Desk.good)
                }
                Button(grok == nil ? "Grok Build herunterladen" : "Neueste Version laden") { installer.install() }
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Self.blue)
                    .disabled(session.started)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
        .padding(.bottom, 16)
    }

    private var jitWarning: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("JIT ist aus", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(Desk.bad)
            Text(JITBootstrap.lastFailure ?? "Schalte JIT ein, bevor du Grok öffnest. \(jit.automaticDescription)")
                .font(.system(size: 14)).foregroundStyle(Color(white: 0.7)).fixedSize(horizontal: false, vertical: true)
            Button("JIT einschalten") { jit.enable() }
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Self.blue)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.bad.opacity(0.1), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Desk.bad.opacity(0.35), lineWidth: 1))
        .padding(.bottom, 16)
    }

    private func tip(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 15)).foregroundStyle(Self.blue).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                Text(detail).font(.system(size: 13)).foregroundStyle(Color(white: 0.7)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var tips: some View {
        VStack(spacing: 0) {
            tip("person.badge.key", "Anmelden", "Einmal am Anfang: „Im Terminal öffnen“, dort auf „Click to copy sign-in URL“ tippen und den Link in Safari öffnen (sonst accounts.x.ai/oauth2/device?user_code=DEIN-CODE). Danach GrokActions neu starten, der Chat ist dann angemeldet.")
            Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 50)
            tip("wrench.and.screwdriver", "Werkzeuge", "Grok baut, startet Befehle, sucht, lädt herunter und speichert auf GitHub – mit denselben Werkzeugen wie Claude in Foundry.")
            Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 50)
            tip("folder", "Projekte", "Grok startet in Dateien › GrokActions › Projects. Fertige IPAs landen in Shared.")
            Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 50)
            tip("photo", "Bilder und Dateien", "Mit den Tasten im Terminal kommen Screenshots und Dateien in deine Nachricht.")
            Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 50)
            tip("arrow.uturn.backward", "Später weiter", "Das Terminal zu schließen lässt Grok weiterlaufen. „Zurück zu Grok“ bringt dich hin.")
        }
        .glassCard()
    }

    var body: some View {
        NavigationStack {
            ZStack {
                background
                ScrollView {
                    VStack(spacing: 0) {
                        hero
                        if !jitReady && !session.started { jitWarning }
                        if grok != nil { openButton; terminalButton; starterGrid }
                        status
                        if blocked && session.started {
                            Text("Grok läuft gerade im Terminal. Für den Chat: GrokActions in der App-Übersicht wegwischen, neu öffnen und gleich „Grok öffnen“ tippen.")
                                .font(.system(size: 13)).foregroundStyle(Desk.warn)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4).padding(.bottom, 16)
                        } else if blocked && terminalBlocked {
                            Text("In diesem Start lief schon ein anderes Programm. Schließe GrokActions (wegwischen) und öffne es neu.")
                                .font(.system(size: 13)).foregroundStyle(Desk.warn)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4).padding(.bottom, 16)
                        }
                        installCard
                        DeskHeading("Tipps")
                        tips
                        TextField("Dein Name für die Begrüßung", text: $name)
                            .textInputAutocapitalization(.words).autocorrectionDisabled()
                            .font(.system(size: 15)).foregroundStyle(.white)
                            .padding(14).glassCard(radius: 14).padding(.top, 16)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12).deskColumn()
                }
            }
            .navigationTitle("Grok")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.black, for: .navigationBar)
            .fullScreenCover(isPresented: $showTerminal) {
                if let app = grok { MacTerminalView(app: app, arguments: "") }
            }
            .background {
                Color.clear.fullScreenCover(isPresented: $showChat) {
                    if let app = grok { GrokChatView(app: app, prefill: chatPrefill) }
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { store.reload() }
        .task {
            while !Task.isCancelled { // JIT can turn on (or be lost) while this tab is open
                jitReady = JITBootstrap.ready
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// Opens the chat (starting Grok if it isn't running), with `text` in the input box.
    private func open(typing text: String?) {
        chatPrefill = text
        showChat = true
    }
}

private extension View {
    /// The GrokActions card: dark glass with a thin blue edge.
    func glassCard(radius: CGFloat = 18) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color(red: 12 / 255, green: 16 / 255, blue: 30 / 255).opacity(0.85)))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color(red: 30 / 255, green: 136 / 255, blue: 255 / 255).opacity(0.35), lineWidth: 1))
    }
}
