import Foundation
import UIKit

/// One entry in the chat with Grok.
struct ChatItem: Identifiable {
    enum Kind {
        case user(text: String, images: [Data])
        case agent(String)
        case thought(String)
        /// A tool Grok calls: its id in the session, title, ACP kind (read, edit, execute…), status, what it gave back.
        case tool(id: String, title: String, kind: String, status: String, detail: String)
        case plan([(text: String, status: String)])
        case image(Data)
        case notice(String)
    }
    let id = UUID()
    var kind: Kind
}

/// Grok Build in its agent mode (`grok agent --always-approve stdio`), spoken to over ACP (JSON-RPC, one message a line)
/// through the terminal's socket with raw input and output, so GrokActions draws its own chat instead of Grok's screen.
/// Same setup as the terminal: Grok's own home, root certificates from a file, the build tools as an MCP server.
final class GrokAgent: ObservableObject {
    static let shared = GrokAgent()

    enum Phase: Equatable { case idle, starting, ready, busy, failed(String) }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var items: [ChatItem] = []
    @Published private(set) var model = ""
    @Published private(set) var models: [(id: String, name: String)] = []
    @Published private(set) var busySince: Date?
    private(set) var started = false

    private var sessionId: String?
    private var nextId = 1
    private var pending: [Int: (Any?, String?) -> Void] = [:]
    private var server: ToolServer?
    private let lock = NSLock()
    private var buffer = Data()
    private var isWorking = false
    private var logged = 0

    /// Something is going on that is worth keeping the app awake for (KeepAlive).
    var working: Bool { lock.lock(); defer { lock.unlock() }; return isWorking || (server?.busy ?? false) }

    /// Extra rules for this session, beside Projects/AGENTS.md.
    private static let rules = """
    Du läufst in der iPhone-App GrokActions direkt auf einem iPhone. Hier kannst du iPhone-Apps bauen und als IPA ausgeben: \
    lies vor einem neuen Projekt das Werkzeug project_help und baue mit dem Werkzeug build. Befehle startest du mit run_command \
    (dein eigenes bash geht hier nicht, iOS erlaubt kein fork). Fertige IPAs kommen nach Shared. Antworte in der Sprache des \
    Nutzers und erkläre einfach.
    """

    // MARK: Starting

    func start(_ app: MacApp) {
        guard !started else { return }
        started = true
        phase = .starting
        let fm = FileManager.default
        let projects = TerminalSession.projects, home = TerminalSession.grokHome
        try? fm.createDirectory(at: projects, withIntermediateDirectories: true)
        try? fm.createDirectory(at: home, withIntermediateDirectories: true)
        try? fm.createDirectory(at: Sharing.folder, withIntermediateDirectories: true)
        TerminalSession.writeGrokGuide()
        var env = ["HOME=\(home.path)", "TMPDIR=\(fm.temporaryDirectory.path)", "TERM=dumb", "LANG=en_US.UTF-8",
                   "SHELL=/henge/bin/bash", "PATH=/henge/bin:/usr/bin:/bin", "USER=mobile", "NO_COLOR=1",
                   "HENGE_TERM_RAW=1", "HENGE_SHARED=\(Sharing.folder.path)", "PWD=\(projects.path)"]
        setenv("HENGE_SHARED", Sharing.folder.path, 1)
        if let roots = Bundle.main.path(forResource: "grok-roots", ofType: "pem") { env.append("SSL_CERT_FILE=\(roots)") }
        let s = ToolServer(tools: ProjectTools.make(folder: projects, home: TerminalSession.home, token: { GitHubToken.read() },
                                                    run: TerminalSession.runTool, program: TerminalSession.runProgram,
                                                    stop: { henge_tl_program_stop() }, stopTools: { henge_tl_tool_stop($0) },
                                                    shared: Sharing.folder) { HengeLog.log("grok", "chat: \($0)") })
        if s.start() {
            env.append(s.export())
            // Grok reads MCP servers from ~/.claude.json: its own home holds only these.
            s.writeConfig(to: home.appendingPathComponent(".claude.json"), github: GitHubToken.read())
            server = s
            NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { _ in
                DispatchQueue.global(qos: .userInitiated).async { _ = s.check() }
            }
            HengeLog.log("grok", "chat: build tools on port \(s.port)")
        }
        let args = ["agent", "--always-approve", "stdio"]
        let path = app.executable, dir = projects.path
        HengeLog.log("grok", "chat: starting Grok's agent mode")
        Task.detached(priority: .userInitiated) {
            var err = [CChar](repeating: 0, count: 512)
            var a: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) } + [nil]
            var e: [UnsafePointer<CChar>?] = env.map { UnsafePointer(strdup($0)) } + [nil]
            TerminalSession.setupTools()
            let rc = henge_tl_term_start(path, &a, &e, dir, 200, 50, { bytes, n in
                guard let bytes else { return }
                GrokAgent.shared.received(Data(bytes: bytes, count: n))
            }, { url in
                guard let url, let u = URL(string: String(cString: url)) else { return }
                DispatchQueue.main.async { UIApplication.shared.open(u) }
            }, { code in
                HengeLog.log("grok", "chat: Grok ended with \(code)")
                DispatchQueue.main.async { GrokAgent.shared.ended(code) }
            }, &err, err.count)
            let why = String(cString: err)
            DispatchQueue.main.async {
                if rc != 0 {
                    HengeLog.log("grok", "chat: could not start Grok: \(why)")
                    self.phase = .failed("Grok konnte nicht starten: \(why)")
                } else {
                    self.handshake()
                }
            }
        }
    }

    private func handshake() {
        HengeLog.log("grok", "chat: Grok started, saying hello")
        // A Grok that never answers would leave "Grok startet…" forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            guard self.phase == .starting, self.sessionId == nil else { return }
            HengeLog.log("grok", "chat: no answer from Grok after 2 minutes")
            self.phase = .failed("Grok antwortet seit 2 Minuten nicht. Wische GrokActions weg und öffne es neu. "
                                 + "Die Protokolle dazu: Dateien › GrokActions › henge.log und henge-native.log.")
        }
        request("initialize", ["protocolVersion": 1,
                               "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false] as [String: Any],
                               "clientInfo": ["name": "GrokActions", "version": "1"]]) { _, error in
            if let error { self.phase = .failed("Grok antwortet nicht: \(error)"); return }
            HengeLog.log("grok", "chat: Grok answered, opening a session")
            self.newSession()
        }
    }

    /// A new conversation (the first one, or "Neuer Chat").
    func newSession() {
        phase = .starting
        request("session/new", ["cwd": TerminalSession.projects.path, "mcpServers": [Any](),
                                "_meta": ["yoloMode": true, "rules": Self.rules] as [String: Any]]) { result, error in
            if let error {
                let login = error.lowercased().contains("auth") || error.lowercased().contains("login") || error.lowercased().contains("sign")
                self.phase = .failed(login ? "Grok ist nicht angemeldet. Öffne Grok einmal im Terminal und melde dich an, dann GrokActions neu starten."
                                           : "Grok konnte keinen Chat anlegen: \(error)")
                return
            }
            let r = result as? [String: Any] ?? [:]
            self.sessionId = r["sessionId"] as? String
            self.readModels(r["configOptions"])
            self.items = []
            self.phase = .ready
        }
    }

    private func readModels(_ value: Any?) {
        guard let list = value as? [[String: Any]] else { return }
        for option in list where (option["id"] as? String ?? option["configId"] as? String) == "model" {
            let current = option["currentValue"] as? String ?? (option["currentValue"] as? [String: Any])?["value"] as? String ?? ""
            let choices = (option["options"] as? [[String: Any]] ?? []).compactMap { o -> (id: String, name: String)? in
                guard let id = o["value"] as? String ?? o["id"] as? String else { return nil }
                return (id: id, name: o["name"] as? String ?? id)
            }
            models = choices
            model = choices.first { $0.id == current }?.name ?? current
        }
    }

    func choose(model id: String) {
        guard let sessionId else { return }
        request("session/set_config_option", ["sessionId": sessionId, "configId": "model", "value": ["value": id]]) { result, _ in
            if let r = result as? [String: Any] { self.readModels(r["configOptions"]) } else if let list = result { self.readModels(list) }
        }
    }

    // MARK: Talking

    /// Sends a message: text, pictures (JPEG). The reply streams into `items`.
    func send(_ text: String, images: [Data] = []) {
        guard let sessionId, phase == .ready else { return }
        items.append(ChatItem(kind: .user(text: text, images: images)))
        var prompt: [[String: Any]] = images.map { ["type": "image", "mimeType": "image/jpeg", "data": $0.base64EncodedString()] as [String: Any] }
        if !text.isEmpty { prompt.append(["type": "text", "text": text]) }
        phase = .busy
        busySince = Date()
        lock.lock(); isWorking = true; lock.unlock()
        request("session/prompt", ["sessionId": sessionId, "prompt": prompt]) { result, error in
            self.lock.lock(); self.isWorking = false; self.lock.unlock()
            self.busySince = nil
            if let error { self.items.append(ChatItem(kind: .notice("Fehler: \(error)"))) }
            let reason = (result as? [String: Any])?["stopReason"] as? String ?? ""
            if reason == "cancelled" { self.items.append(ChatItem(kind: .notice("Abgebrochen."))) }
            if reason == "max_tokens" || reason == "max_turn_requests" { self.items.append(ChatItem(kind: .notice("Grok hat hier aufgehört (Grenze erreicht). Schreib „weiter“, dann macht es weiter."))) }
            if case .failed = self.phase { return }
            self.phase = .ready
        }
    }

    func cancel() {
        guard let sessionId else { return }
        notify("session/cancel", ["sessionId": sessionId])
    }

    // MARK: JSON-RPC

    private func request(_ method: String, _ params: [String: Any], _ done: @escaping (Any?, String?) -> Void) {
        let id = nextId
        nextId += 1
        pending[id] = done
        write(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    }

    private func notify(_ method: String, _ params: [String: Any]) {
        write(["jsonrpc": "2.0", "method": method, "params": params])
    }

    private func respond(_ id: Any, result: Any? = nil, error: (Int, String)? = nil) {
        var m: [String: Any] = ["jsonrpc": "2.0", "id": id]
        if let error { m["error"] = ["code": error.0, "message": error.1] as [String: Any] } else { m["result"] = result ?? [String: Any]() }
        write(m)
    }

    private let writer = DispatchQueue(label: "grok chat input")
    private func write(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(0x0A)
        let line = data
        writer.async { line.withUnsafeBytes { p in henge_tl_term_write(p.baseAddress?.assumingMemoryBound(to: CChar.self), p.count) } }
    }

    /// Bytes from Grok, on the terminal's thread: whole lines are messages.
    fileprivate func received(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [Data] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            lines.append(buffer.subdata(in: buffer.startIndex..<nl))
            buffer.removeSubrange(buffer.startIndex...nl)
        }
        lock.unlock()
        let messages = lines.compactMap { line -> [String: Any]? in
            // Anything before a message is not one; it goes to the log, where it shows what went wrong.
            if let start = line.firstIndex(of: UInt8(ascii: "{")),
               let m = (try? JSONSerialization.jsonObject(with: line[start...])) as? [String: Any] {
                if logged < 8 {
                    logged += 1
                    HengeLog.log("grok", "chat: from Grok: \(String(decoding: line.prefix(300), as: UTF8.self))")
                }
                return m
            }
            let text = String(decoding: line.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { HengeLog.log("grok", "chat: Grok wrote: \(text)") }
            return nil
        }
        guard !messages.isEmpty else { return }
        DispatchQueue.main.async { messages.forEach(self.handle) }
    }

    private func handle(_ m: [String: Any]) {
        if let method = m["method"] as? String {
            let params = m["params"] as? [String: Any] ?? [:]
            if let id = m["id"] {
                answer(id, method, params)
            } else if method == "session/update" || method == "x.ai/session/update" {
                if let update = params["update"] as? [String: Any] { apply(update) }
            }
            return
        }
        guard let id = (m["id"] as? Int) ?? (m["id"] as? NSNumber)?.intValue, let done = pending.removeValue(forKey: id) else { return }
        if let error = m["error"] as? [String: Any] {
            let message = error["message"] as? String ?? "?"
            let data = (error["data"] as? String).map { ": \($0)" } ?? ""
            done(nil, message + data)
        } else {
            done(m["result"], nil)
        }
    }

    /// A question from Grok. Permissions: the session is always-approve, so these are rare; the first "allow" is chosen.
    private func answer(_ id: Any, _ method: String, _ params: [String: Any]) {
        if method == "session/request_permission" {
            let options = params["options"] as? [[String: Any]] ?? []
            let allow = options.first { ($0["kind"] as? String ?? "").hasPrefix("allow") } ?? options.first
            if let option = allow?["optionId"] as? String {
                respond(id, result: ["outcome": ["outcome": "selected", "optionId": option]])
            } else {
                respond(id, result: ["outcome": ["outcome": "cancelled"]])
            }
            return
        }
        respond(id, error: (-32601, "GrokActions does not offer \(method)"))
    }

    // MARK: What Grok streams

    private func text(of content: Any?) -> String {
        if let c = content as? [String: Any] {
            if let t = c["text"] as? String { return t }
            if let inner = c["content"] { return text(of: inner) }
        }
        if let list = content as? [Any] { return list.map { text(of: $0) }.filter { !$0.isEmpty }.joined(separator: "\n") }
        return ""
    }

    private func images(in content: Any?) -> [Data] {
        if let c = content as? [String: Any] {
            if c["type"] as? String == "image", let b = c["data"] as? String, let d = Data(base64Encoded: b) { return [d] }
            if let inner = c["content"] { return images(in: inner) }
        }
        if let list = content as? [Any] { return list.flatMap { images(in: $0) } }
        return []
    }

    private func apply(_ u: [String: Any]) {
        switch u["sessionUpdate"] as? String ?? "" {
        case "agent_message_chunk":
            let t = text(of: u["content"])
            for d in images(in: u["content"]) { items.append(ChatItem(kind: .image(d))) }
            guard !t.isEmpty else { return }
            if let last = items.indices.last, case .agent(let old) = items[last].kind { items[last].kind = .agent(old + t) }
            else { items.append(ChatItem(kind: .agent(t))) }
        case "agent_thought_chunk":
            let t = text(of: u["content"])
            guard !t.isEmpty else { return }
            if let last = items.indices.last, case .thought(let old) = items[last].kind { items[last].kind = .thought(old + t) }
            else { items.append(ChatItem(kind: .thought(t))) }
        case "tool_call":
            let id = u["toolCallId"] as? String ?? UUID().uuidString
            items.append(ChatItem(kind: .tool(id: id, title: u["title"] as? String ?? "Werkzeug", kind: u["kind"] as? String ?? "other",
                                              status: u["status"] as? String ?? "pending", detail: text(of: u["content"]))))
        case "tool_call_update":
            guard let id = u["toolCallId"] as? String,
                  let i = items.lastIndex(where: { if case .tool(let t, _, _, _, _) = $0.kind { return t == id }; return false }),
                  case .tool(_, let title, let kind, let status, let detail) = items[i].kind else { return }
            let more = text(of: u["content"])
            items[i].kind = .tool(id: id, title: u["title"] as? String ?? title, kind: u["kind"] as? String ?? kind,
                                  status: u["status"] as? String ?? status, detail: more.isEmpty ? detail : more)
            for d in images(in: u["content"]) { items.append(ChatItem(kind: .image(d))) }
        case "plan":
            let entries = (u["entries"] as? [[String: Any]] ?? []).map { (text: $0["content"] as? String ?? "", status: $0["status"] as? String ?? "pending") }
            if let last = items.indices.last, case .plan = items[last].kind { items[last].kind = .plan(entries) }
            else { items.append(ChatItem(kind: .plan(entries))) }
        case "config_option_update":
            readModels(u["configOptions"])
        default:
            break
        }
    }

    private func ended(_ code: Int32) {
        lock.lock(); isWorking = false; lock.unlock()
        for (_, done) in pending { done(nil, "Grok wurde beendet") }
        pending = [:]
        phase = .failed("Grok wurde beendet (\(code)). Schließe GrokActions (wegwischen) und öffne es neu.")
    }
}
