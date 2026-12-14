import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// GrokActions' own chat with Grok (GrokAgent: Grok's agent mode over ACP), in the GrokActions look:
/// bubbles, tool cards, a glowing input bar, pictures and videos to attach.
struct GrokChatView: View {
    let app: MacApp
    var prefill: String?
    @ObservedObject private var agent = GrokAgent.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage("grok.name") private var name = ""
    @State private var draft = ""
    @State private var attachments: [Data] = []
    @State private var notes: [String] = []
    @State private var picks: [PhotosPickerItem] = []
    @State private var preparing = false
    @FocusState private var typing: Bool

    static let blue = Color(red: 30 / 255, green: 136 / 255, blue: 255 / 255)
    private static let card = Color(red: 14 / 255, green: 18 / 255, blue: 32 / 255)

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                header
                messages
                composer
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear {
            if !agent.started { agent.start(app) }
            if let prefill, draft.isEmpty { draft = prefill; typing = true }
        }
        .onChange(of: picks) { _, items in
            guard !items.isEmpty else { return }
            picks = []
            Task { await attach(items) }
        }
    }

    // MARK: Parts

    private var background: some View {
        ZStack {
            Color.black
            RadialGradient(colors: [Color(red: 10 / 255, green: 40 / 255, blue: 110 / 255).opacity(0.55), .clear],
                           center: .init(x: 0.5, y: 0.0), startRadius: 10, endRadius: 520)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 40, height: 40)
            }
            Spacer()
            VStack(spacing: 2) {
                HStack(spacing: 0) {
                    Text("Grok").foregroundStyle(.white)
                    Text("Actions").foregroundStyle(Self.blue)
                }
                .font(.system(size: 19, weight: .heavy))
                Menu {
                    ForEach(Array(agent.models.enumerated()), id: \.offset) { _, m in
                        Button(m.name) { agent.choose(model: m.id) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(agent.model.isEmpty ? statusLine : agent.model)
                        if !agent.models.isEmpty { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)) }
                    }
                    .font(.system(size: 12)).foregroundStyle(Color(white: 0.65))
                }
                .disabled(agent.models.isEmpty)
            }
            Spacer()
            Button { agent.newSession() } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 18)).foregroundStyle(.white)
                    .frame(width: 40, height: 40)
            }
            .disabled(agent.phase != .ready)
        }
        .padding(.horizontal, 8).padding(.top, 4)
    }

    private var statusLine: String {
        switch agent.phase {
        case .idle, .starting: return "Grok startet…"
        case .ready: return "Bereit"
        case .busy: return "Grok arbeitet…"
        case .failed: return "Fehler"
        }
    }

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if agent.items.isEmpty { welcome }
                    ForEach(agent.items) { item in
                        row(item).id(item.id)
                    }
                    if case .failed(let why) = agent.phase { failure(why) }
                    if agent.phase == .busy { working }
                    Color.clear.frame(height: 4).id("end")
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: agent.items.count) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: lastLength) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: agent.phase) { _, _ in withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
        }
    }

    /// Grows while Grok streams its answer, so the view follows it.
    private var lastLength: Int {
        guard let last = agent.items.last else { return 0 }
        switch last.kind {
        case .agent(let t), .thought(let t): return t.count
        case .tool(_, _, _, _, let d): return d.count
        default: return 0
        }
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Image(uiImage: UIImage(named: "GrokActionsLogo") ?? UIImage())
                .resizable().scaledToFit().frame(width: 110, height: 110)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .shadow(color: Self.blue.opacity(0.5), radius: 22)
                .padding(.top, 30)
            Text(name.isEmpty ? "Hallo 👋" : "Hallo \(name) 👋").font(.system(size: 28, weight: .bold)).foregroundStyle(.white)
            Text("Wie kann ich dir heute helfen?").font(.system(size: 17)).foregroundStyle(Color(white: 0.75))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                starter("lightbulb", "Idee planen", "Plane mit mir eine iPhone-App: ")
                starter("hammer", "Neue App bauen", "Bau mir eine iPhone-App (SwiftUI) als IPA in Shared: ")
                starter("pencil.and.outline", "App ändern", "Ändere in meinem Projekt ")
                starter("ant", "Fehler beheben", "Der Build schlägt fehl, bitte lies das Log und behebe es: ")
            }
            .padding(.top, 14)
        }
        .frame(maxWidth: .infinity)
    }

    private func starter(_ icon: String, _ title: String, _ text: String) -> some View {
        Button { draft = text; typing = true } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Self.blue).frame(width: 22)
                Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(.white).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 52)
            .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Self.card.opacity(0.9)))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Self.blue.opacity(0.35), lineWidth: 1))
        }
    }

    @ViewBuilder private func row(_ item: ChatItem) -> some View {
        switch item.kind {
        case .user(let text, let images):
            HStack {
                Spacer(minLength: 50)
                VStack(alignment: .trailing, spacing: 6) {
                    if !images.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array(images.prefix(4).enumerated()), id: \.offset) { _, d in
                                if let ui = UIImage(data: d) {
                                    Image(uiImage: ui).resizable().scaledToFill().frame(width: 64, height: 64)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                            }
                            if images.count > 4 { Text("+\(images.count - 4)").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white) }
                        }
                    }
                    if !text.isEmpty {
                        Text(text).font(.system(size: 16)).foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(LinearGradient(colors: [Self.blue, Color(red: 20 / 255, green: 90 / 255, blue: 220 / 255)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .textSelection(.enabled)
                    }
                }
            }
        case .agent(let text):
            RichText(text: text)
        case .thought(let text):
            DisclosureGroup {
                Text(text).font(.system(size: 13)).foregroundStyle(Color(white: 0.6)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label("Gedanken", systemImage: "brain").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(white: 0.6))
            }
            .tint(Color(white: 0.6))
        case .tool(_, let title, let kind, let status, let detail):
            ToolCard(title: title, kind: kind, status: status, detail: detail)
        case .plan(let entries):
            VStack(alignment: .leading, spacing: 6) {
                Label("Plan", systemImage: "list.bullet.clipboard").font(.system(size: 13, weight: .semibold)).foregroundStyle(Self.blue)
                ForEach(Array(entries.enumerated()), id: \.offset) { _, e in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: e.status == "completed" ? "checkmark.circle.fill" : e.status == "in_progress" ? "circle.dotted" : "circle")
                            .foregroundStyle(e.status == "completed" ? Desk.good : Color(white: 0.55)).font(.system(size: 13))
                        Text(e.text).font(.system(size: 14)).foregroundStyle(Color(white: 0.85))
                    }
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Self.card.opacity(0.9), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        case .image(let data):
            if let ui = UIImage(data: data) {
                Image(uiImage: ui).resizable().scaledToFit().frame(maxWidth: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contextMenu { Button("Sichern", systemImage: "square.and.arrow.down") { UIImageWriteToSavedPhotosAlbum(ui, nil, nil, nil) } }
            }
        case .notice(let text):
            Text(text).font(.system(size: 13)).foregroundStyle(Desk.warn).frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func failure(_ why: String) -> some View {
        Label(why, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 14)).foregroundStyle(Desk.bad)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Desk.bad.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var working: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: 8) {
                ProgressView().tint(Self.blue)
                let seconds = Int(ctx.date.timeIntervalSince(agent.busySince ?? ctx.date))
                Text("Grok arbeitet… \(seconds / 60):\(String(format: "%02d", seconds % 60))")
                    .font(.system(size: 13)).foregroundStyle(Color(white: 0.6))
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if !attachments.isEmpty || preparing {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(attachments.enumerated()), id: \.offset) { i, d in
                            ZStack(alignment: .topTrailing) {
                                if let ui = UIImage(data: d) {
                                    Image(uiImage: ui).resizable().scaledToFill().frame(width: 56, height: 56)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                Button { attachments.remove(at: i) } label: {
                                    Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(Color.white, Color.black.opacity(0.6))
                                }
                                .offset(x: 5, y: -5)
                            }
                        }
                        if preparing { ProgressView().tint(Self.blue).frame(width: 56, height: 56) }
                    }
                    .padding(.horizontal, 18).padding(.top, 6)
                }
                if !notes.isEmpty {
                    Text(notes.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(Color(white: 0.6))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                PhotosPicker(selection: $picks, maxSelectionCount: 6, matching: .any(of: [.images, .videos])) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 20)).foregroundStyle(Self.blue)
                        .frame(width: 34, height: 40)
                }
                TextField("Stelle deine Frage …", text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .font(.system(size: 17)).foregroundStyle(.white)
                    .focused($typing)
                    .padding(.vertical, 10)
                if agent.phase == .busy {
                    Button { agent.cancel() } label: {
                        Image(systemName: "stop.circle.fill").font(.system(size: 34)).foregroundStyle(Color.white, Desk.bad)
                    }
                } else {
                    Button { submit() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 34)).foregroundStyle(Color.white, Self.blue)
                    }
                    .disabled(agent.phase != .ready || preparing || (draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty))
                }
            }
            .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 4)
            .background(Capsule(style: .continuous).fill(Self.card.opacity(0.95)))
            .overlay(Capsule(style: .continuous).strokeBorder(Self.blue, lineWidth: 1.5))
            .shadow(color: Self.blue.opacity(0.55), radius: 12)
            .padding(.horizontal, 12).padding(.bottom, 8)
        }
    }

    // MARK: Actions

    private func submit() {
        var text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { text += (text.isEmpty ? "" : "\n\n") + notes.joined(separator: "\n") }
        agent.send(text, images: attachments)
        draft = ""; attachments = []; notes = []
    }

    /// Pictures as JPEG; a video as stills and what is said in it (Screenshots), the video itself in Attachments.
    private func attach(_ items: [PhotosPickerItem]) async {
        preparing = true
        defer { preparing = false }
        for item in items {
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let movie = try? await item.loadTransferable(type: PickedMovie.self) else { continue }
                let stills = await Screenshots.frames(of: movie.url)
                attachments += stills
                var note = "[Video: \(stills.count) Standbilder"
                if let said = await Screenshots.transcript(of: movie.url) {
                    note += "]\n" + said
                } else {
                    note += ", kein erkannter Ton]"
                }
                let fm = FileManager.default
                try? fm.createDirectory(at: Attachments.folder, withIntermediateDirectories: true)
                let keep = Attachments.folder.appendingPathComponent("video-\(Int(Date().timeIntervalSince1970)).\(movie.url.pathExtension.isEmpty ? "mov" : movie.url.pathExtension)")
                if (try? fm.moveItem(at: movie.url, to: keep)) != nil { note += "\nDas Video selbst liegt in \(keep.path)" }
                notes.append(note)
            } else if let data = try? await item.loadTransferable(type: Data.self), let jpeg = Screenshots.jpeg(from: data) {
                attachments.append(jpeg)
            }
        }
    }
}

/// A tool call: icon by kind, title, status; tap to see what it gave back.
private struct ToolCard: View {
    let title: String, kind: String, status: String, detail: String
    @State private var open = false

    private var icon: String {
        switch kind {
        case "read": return "doc.text"
        case "edit": return "pencil"
        case "delete": return "trash"
        case "move": return "arrow.right.doc.on.clipboard"
        case "search": return "magnifyingglass"
        case "execute": return "terminal"
        case "think": return "brain"
        case "fetch": return "arrow.down.circle"
        default: return "wrench.and.screwdriver"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { if !detail.isEmpty { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } } label: {
                HStack(spacing: 10) {
                    Image(systemName: icon).font(.system(size: 14)).foregroundStyle(GrokChatView.blue).frame(width: 20)
                    Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(Color(white: 0.9)).lineLimit(open ? nil : 2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 6)
                    switch status {
                    case "completed": Image(systemName: "checkmark.circle.fill").foregroundStyle(Desk.good)
                    case "failed": Image(systemName: "xmark.circle.fill").foregroundStyle(Desk.bad)
                    default: ProgressView().controlSize(.small).tint(GrokChatView.blue)
                    }
                }
            }
            if open {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(detail.count > 6000 ? String(detail.suffix(6000)) : detail)
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Color(white: 0.7)).textSelection(.enabled)
                }
                .frame(maxHeight: 260)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color(red: 14 / 255, green: 18 / 255, blue: 32 / 255).opacity(0.9), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
    }
}

/// Grok's answer: Markdown for prose (bold, italics, code, links), code blocks in a box of their own.
private struct RichText: View {
    let text: String

    private var parts: [(code: Bool, text: String)] {
        var out: [(Bool, String)] = []
        let pieces = text.components(separatedBy: "```")
        for (i, piece) in pieces.enumerated() {
            if i % 2 == 1 {
                // The first line of a fence names the language: leave it out.
                let body = piece.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                out.append((true, body.count > 1 ? String(body[1]) : piece))
            } else if !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append((false, piece.trimmingCharacters(in: .newlines)))
            }
        }
        return out.map { (code: $0.0, text: $0.1) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                if part.code {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(part.text.trimmingCharacters(in: .newlines))
                            .font(.system(size: 12, design: .monospaced)).foregroundStyle(Color(white: 0.9)).textSelection(.enabled)
                            .padding(10)
                    }
                    .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    Text(Self.markdown(part.text)).font(.system(size: 16)).foregroundStyle(.white).textSelection(.enabled)
                        .tint(GrokChatView.blue)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
