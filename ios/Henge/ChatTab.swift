import SwiftUI
import Security
import PhotosUI
import ImageIO

// The Chat tab: talks to any OpenAI-style server (llama-server on a PC behind a
// tunnel, or one running on this phone). Replies are always streamed: a tunnel
// drops a request that sends nothing for about 100 seconds.

// MARK: - Saved settings

enum ChatKeychain {
    private static let service = "com.henge.chat"
    private static let account = "api-key"

    static func load() -> String {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data, let s = String(data: d, encoding: .utf8) else { return "" }
        return s
    }

    static func save(_ key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !key.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

enum ChatPrefs {
    static let urlKey = "chat.baseURL"
    static let modelKey = "chat.model"
    static let thinkingKey = "chat.thinking"
    static let showThinkingKey = "chat.showThinking"
    static let phoneURL = "http://127.0.0.1:8080/v1"
    static let homeURL = phoneURL // default: an OpenAI-style server on this phone; set your own in Server settings

    /// Accepts "host", "https://host", "https://host/" or ".../v1/" and gives ".../v1".
    static func normalized(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if !s.contains("://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/chat/completions") { s.removeLast("/chat/completions".count) }
        if !s.hasSuffix("/v1") { s += "/v1" }
        return s
    }

    // The PC chat hub: keeps the chats on the PC so the phone and the PC share them.
    static let useHubKey = "chat.useHub"
    static let hubURLKey = "chat.hubURL"
    static let hubChatKey = "chat.hubChat"
    static let hubHome = "https://your-pc.example/hub"

    static var useHub: Bool { UserDefaults.standard.object(forKey: useHubKey) as? Bool ?? false }
    static var hubURL: String {
        let s = UserDefaults.standard.string(forKey: hubURLKey) ?? ""
        return s.isEmpty ? hubHome : s
    }

    /// Accepts "host", "https://host/" or ".../hub/" and gives ".../hub".
    static func normalizedHub(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if !s.contains("://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        if !s.hasSuffix("/hub") { s += "/hub" }
        return s
    }
}

/// henge://chat?key=…[&url=…], from the QR code start-phone shows on the PC.
struct ChatLink: Equatable {
    static let notice = Notification.Name("henge.chatLink")
    let key: String
    let url: String

    init?(_ link: URL) {
        guard link.scheme == "henge", link.host == "chat",
              let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems,
              let key = items.first(where: { $0.name == "key" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { return nil }
        self.key = key
        let raw = items.first(where: { $0.name == "url" })?.value ?? ""
        url = raw.isEmpty ? ChatPrefs.homeURL : ChatPrefs.normalized(raw)
    }

    var host: String { URL(string: url)?.host ?? url }

    func save() {
        ChatKeychain.save(key)
        UserDefaults.standard.set(url, forKey: ChatPrefs.urlKey)
    }
}

// MARK: - Talking to the server

struct ChatServerError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    static func from(status: Int, body: String) -> ChatServerError {
        switch status {
        case 401, 403: return .init(message: "The server refused the key (\(status)). Check the key in Server settings.")
        case 404: return .init(message: "Nothing at that address (404). The link should end in /v1.")
        case 429: return .init(message: "Too many requests (429). If the tunnel was restarted a lot, wait a few minutes.")
        case 503: return .init(message: "The model is still loading (503). Try again in a moment.")
        case 502, 521, 522, 523, 530: return .init(message: "The tunnel is up but the PC isn't answering (\(status)). Is start-phone still running?")
        default:
            let short = body.prefix(300)
            return .init(message: "Server error \(status)\(short.isEmpty ? "" : ": \(short)")")
        }
    }

    static func from(_ error: Error) -> Error {
        let e = error as NSError
        guard e.domain == NSURLErrorDomain else { return error }
        switch e.code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return ChatServerError(message: "Can't find that server. A new tunnel link can take 10–30 seconds to work; if the PC restarted, tap Find server.")
        case NSURLErrorCannotConnectToHost:
            return ChatServerError(message: "Nothing is answering at that address. Is the server running?")
        case NSURLErrorNotConnectedToInternet:
            return ChatServerError(message: "The phone is offline.")
        case NSURLErrorTimedOut:
            return ChatServerError(message: "The server took too long to answer.")
        case NSURLErrorCancelled:
            return CancellationError()
        default: return error
        }
    }
}

struct ChatClient {
    let baseURL: String
    let key: String

    private func request(_ path: String) throws -> URLRequest {
        guard let url = URL(string: baseURL + path) else { throw ChatServerError(message: "That server address isn't a valid link.") }
        var r = URLRequest(url: url)
        if !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return r
    }

    /// The first model the server offers.
    func firstModel() async throws -> String {
        var r = try request("/models")
        r.timeoutInterval = 20
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await URLSession.shared.data(for: r) } catch { throw ChatServerError.from(error) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw ChatServerError.from(status: status, body: String(decoding: data, as: UTF8.self)) }
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let list = obj?["data"] as? [[String: Any]] ?? []
        return list.first?["id"] as? String ?? ""
    }

    enum Piece { case text(String), thinking(String), stats(String) }

    /// Streams one reply. Lenient on purpose: null content, thinking-only
    /// pieces, an empty last piece and keys it doesn't know are all fine.
    func stream(model: String, messages: [[String: Any]], thinking: Bool) -> AsyncThrowingStream<Piece, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var r = try request("/chat/completions")
                    r.httpMethod = "POST"
                    r.timeoutInterval = 600
                    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    var body: [String: Any] = ["messages": messages, "stream": true]
                    if !model.isEmpty { body["model"] = model }
                    if !thinking { body["chat_template_kwargs"] = ["enable_thinking": false] }
                    r.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, resp): (URLSession.AsyncBytes, URLResponse)
                    do { (bytes, resp) = try await URLSession.shared.bytes(for: r) } catch { throw ChatServerError.from(error) }
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if status != 200 {
                        var text = ""
                        for try await line in bytes.lines { text += line; if text.count > 2000 { break } }
                        throw ChatServerError.from(status: status, body: Self.errorText(text))
                    }
                    do {
                        for try await line in bytes.lines {
                            try Task.checkCancellation()
                            guard line.hasPrefix("data:") else { continue }
                            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            if payload == "[DONE]" { break }
                            guard let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
                            if let err = obj["error"] {
                                throw ChatServerError(message: Self.errorText(String(describing: err)))
                            }
                            if let choices = obj["choices"] as? [[String: Any]],
                               let delta = choices.first?["delta"] as? [String: Any] {
                                for k in ["reasoning_content", "reasoning"] {
                                    if let t = delta[k] as? String, !t.isEmpty { continuation.yield(.thinking(t)) }
                                }
                                if let t = delta["content"] as? String, !t.isEmpty { continuation.yield(.text(t)) }
                            }
                            if let timings = obj["timings"] as? [String: Any],
                               let tps = timings["predicted_per_second"] as? Double {
                                let n = timings["predicted_n"] as? Int ?? 0
                                continuation.yield(.stats(String(format: "%d tokens · %.1f tok/s", n, tps)))
                            }
                        }
                    } catch let e as ChatServerError { throw e
                    } catch is CancellationError { throw CancellationError()
                    } catch { throw ChatServerError.from(error) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func errorText(_ raw: String) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] {
            if let e = obj["error"] as? [String: Any], let m = e["message"] as? String { return m }
            if let m = obj["message"] as? String { return m }
        }
        return raw
    }
}

// MARK: - Conversation

/// A photo for the chat: a shrunk JPEG to send, and a small picture to show.
struct ChatImage: Identifiable, Equatable {
    let id = UUID()
    let jpeg: Data
    let thumb: UIImage
    /// The photo as the server wants it, made once instead of on every send.
    let dataURL: String

    init(jpeg: Data, thumb: UIImage) {
        self.jpeg = jpeg
        self.thumb = thumb
        self.dataURL = "data:image/jpeg;base64," + jpeg.base64EncodedString()
    }

    static func == (a: ChatImage, b: ChatImage) -> Bool { a.id == b.id }

    /// Shrinks a picture so its long side is at most 1280 points, as JPEG 0.8.
    static func make(from data: Data) -> ChatImage? {
        guard let image = UIImage(data: data) else { return nil }
        func scaled(_ side: CGFloat) -> UIImage {
            let s = image.size
            let f = min(1, side / max(s.width, s.height, 1))
            let size = CGSize(width: max(1, (s.width * f).rounded()), height: max(1, (s.height * f).rounded()))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        }
        guard let jpeg = scaled(1280).jpegData(compressionQuality: 0.8) else { return nil }
        return ChatImage(jpeg: jpeg, thumb: scaled(240))
    }

    /// A photo that came from the hub: keeps the data as it is, makes only the small picture.
    static func shown(from data: Data) -> ChatImage? {
        guard let image = UIImage(data: data) else { return nil }
        let s = image.size
        let f = min(1, 240 / max(s.width, s.height, 1))
        let size = CGSize(width: max(1, (s.width * f).rounded()), height: max(1, (s.height * f).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let thumb = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return ChatImage(jpeg: data, thumb: thumb)
    }
}

struct ChatLine: Identifiable, Equatable {
    enum Role { case user, assistant }
    let id = UUID()
    let role: Role
    var text: String
    var images: [ChatImage] = []
    var thinking = ""
    var stats = ""
    var error = ""
    var hubID = ""   // the hub's id for this message ("" in direct chat)
    var source = ""  // "phone", "pc" or "model" in hub chats
    var live = false // a hub reply still being written
    var ask: HubAsk? // opencode asking permission or a question: shown with buttons
}

/// opencode asks before a tool runs ("permission") or asks the user to choose ("question").
/// The hub's answer comes as "permr_<req>" / "qr_<req>"; after that the buttons are greyed out.
struct HubAsk: Equatable {
    struct Question: Equatable {
        var header = ""
        var question = ""
        var multiple = false
        var custom = false
        var options: [String] = []
    }
    var request = ""           // the hub's request id, from "perm_<req>" or "q_<req>"
    var isPermission = true
    var kind = ""
    var patterns: [String] = []
    var questions: [Question] = []

    /// The id of the hub message that answers this ask.
    var answerID: String { (isPermission ? "permr_" : "qr_") + request }
}

// MARK: - The PC chat hub

struct HubChat: Identifiable, Equatable {
    let id: String
    var title: String
    var preview: String
    var updated: Double
    var count: Int
    var busy: Bool
    var kind: String = "hub"
    var isOpencode: Bool { kind == "opencode" || id.hasPrefix("oc_") }
}

struct HubMessage {
    let id: String
    let role: String
    let source: String
    let text: String
    let reasoning: String
    let images: [ChatImage]
    let status: String
    let error: String
    var ask: HubAsk? = nil

    var line: ChatLine {
        var l = ChatLine(role: role == "user" ? .user : .assistant, text: text, images: images)
        l.hubID = id
        l.source = source
        l.ask = ask
        l.thinking = reasoning
        l.live = status == "streaming"
        if status == "stopped" { l.stats = "Stopped" }
        if status == "error" { l.error = error.isEmpty ? "The reply failed." : error }
        return l
    }
}

enum HubEvent {
    case created(HubChat)
    case deleted(String)
    case message(String, HubMessage)
    case delta(String, String, String, String) // chat, message id, text, thinking
    case done(String, HubMessage)

    var chatID: String {
        switch self {
        case .created(let c): return c.id
        case .deleted(let id): return id
        case .message(let c, _), .done(let c, _): return c
        case .delta(let c, _, _, _): return c
        }
    }
}

enum HubParse {
    static func str(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    static func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? Double(str(v)) ?? 0 }

    static func chat(_ o: Any?) -> HubChat? {
        guard let o = o as? [String: Any] else { return nil }
        let id = str(o["id"])
        guard !id.isEmpty else { return nil }
        return HubChat(id: id, title: str(o["title"]), preview: str(o["preview"]),
                       updated: num(o["updated"] ?? o["created"]), count: Int(num(o["count"])),
                       busy: (o["busy"] as? Bool) ?? false,
                       kind: str(o["kind"]).isEmpty ? "hub" : str(o["kind"]))
    }

    static func message(_ o: Any?) -> HubMessage? {
        guard let o = o as? [String: Any] else { return nil }
        let id = str(o["id"])
        guard !id.isEmpty else { return nil }
        var text = ""
        var images: [ChatImage] = []
        if let s = o["content"] as? String {
            text = s
        } else if let parts = o["content"] as? [[String: Any]] {
            var texts: [String] = []
            for p in parts {
                if str(p["type"]) == "text" { texts.append(str(p["text"])); continue }
                var url = ""
                if let d = p["image_url"] as? [String: Any] { url = str(d["url"]) } else { url = str(p["image_url"]) }
                if url.hasPrefix("data:"), let comma = url.firstIndex(of: ","),
                   let data = Data(base64Encoded: String(url[url.index(after: comma)...]), options: .ignoreUnknownCharacters),
                   let img = ChatImage.shown(from: data) {
                    images.append(img)
                }
            }
            text = texts.joined(separator: "\n")
        }
        return HubMessage(id: id, role: str(o["role"]), source: str(o["source"]), text: text,
                          reasoning: str(o["reasoning"]), images: images,
                          status: str(o["status"]), error: str(o["error"]), ask: ask(id, o))
    }

    /// The "permission" or "question" a hub message may carry. Anything odd is ignored (plain text stays).
    static func ask(_ id: String, _ o: [String: Any]) -> HubAsk? {
        func strings(_ v: Any?) -> [String] {
            ((v as? [Any]) ?? []).map { x -> String in
                if let d = x as? [String: Any] { return str(d["label"] ?? d["value"] ?? d["text"]) }
                return str(x)
            }.filter { !$0.isEmpty }
        }
        if let p = o["permission"] as? [String: Any] {
            var a = HubAsk()
            a.request = id.hasPrefix("perm_") ? String(id.dropFirst(5)) : str(p["id"])
            a.kind = str(p["kind"])
            a.patterns = strings(p["patterns"])
            return a
        }
        if let q = o["question"] as? [String: Any] {
            var a = HubAsk()
            a.isPermission = false
            a.request = id.hasPrefix("q_") ? String(id.dropFirst(2)) : str(q["id"])
            for x in (q["questions"] as? [[String: Any]]) ?? [] {
                a.questions.append(.init(header: str(x["header"]), question: str(x["question"]),
                                         multiple: (x["multiple"] as? Bool) ?? false,
                                         custom: (x["custom"] as? Bool) ?? false,
                                         options: strings(x["options"])))
            }
            return a
        }
        return nil
    }

    static func event(_ type: String, _ o: [String: Any]) -> HubEvent? {
        let chatID = str(o["chat_id"])
        switch type {
        case "chat_created": return chat(o["chat"]).map { .created($0) }
        case "chat_deleted": return chatID.isEmpty ? nil : .deleted(chatID)
        case "message": return message(o["message"]).map { .message(chatID, $0) }
        case "message_done": return message(o["message"]).map { .done(chatID, $0) }
        case "delta": return .delta(chatID, str(o["message_id"]), str(o["content"]), str(o["reasoning"]))
        default: return nil
        }
    }
}

struct HubClient {
    let baseURL: String
    let key: String

    private func request(_ path: String) throws -> URLRequest {
        guard let url = URL(string: baseURL + path) else { throw ChatServerError(message: "That hub address isn't a valid link.") }
        var r = URLRequest(url: url)
        if !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return r
    }

    @discardableResult
    private func call(_ path: String, _ method: String = "GET", _ body: [String: Any]? = nil, timeout: TimeInterval = 30) async throws -> [String: Any] {
        var r = try request(path)
        r.httpMethod = method
        r.timeoutInterval = timeout
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await URLSession.shared.data(for: r) } catch { throw ChatServerError.from(error) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(decoding: data, as: UTF8.self)
        switch status {
        case 200..<300: return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        case 409: throw ChatServerError(message: "That chat is still answering. Wait for it, or tap stop.")
        case 403: throw ChatServerError(message: "This one can't be changed from the phone. Opencode chats are deleted in opencode on the PC.")
        case 503: throw ChatServerError(message: "Opencode isn't running on the PC. Start it there, then try again.")
        case 404: throw ChatServerError(message: "The hub doesn't have that (404). The chat may have been deleted on the PC.")
        default: throw ChatServerError.from(status: status, body: ChatClient.errorText(text))
        }
    }

    func healthy() async -> Bool {
        guard let r = try? request("/health") else { return false }
        var req = r
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return HubParse.str(obj?["status"]) == "ok"
    }

    func chats() async throws -> ([HubChat], Int) {
        let o = try await call("/chats")
        let list = (o["chats"] as? [Any] ?? []).compactMap(HubParse.chat)
        return (list, Int(HubParse.num(o["seq"])))
    }

    /// "hub" is a plain, fast chat; "opencode" has tools and shows in opencode on the PC.
    func create(kind: String = "hub") async throws -> HubChat {
        let o = try await call("/chats", "POST", ["kind": kind])
        guard let c = HubParse.chat(o["chat"]) else { throw ChatServerError(message: "The hub sent back a chat it couldn't read.") }
        return c
    }

    func open(_ id: String) async throws -> (String, [HubMessage], Int) {
        let o = try await call("/chats/\(id)")
        let c = o["chat"] as? [String: Any] ?? [:]
        let msgs = (c["messages"] as? [Any] ?? []).compactMap(HubParse.message)
        return (HubParse.str(c["title"]), msgs, Int(HubParse.num(o["seq"])))
    }

    func delete(_ id: String) async throws { try await call("/chats/\(id)", "DELETE") }

    func send(_ id: String, content: Any, thinking: Bool) async throws -> [HubMessage] {
        let o = try await call("/chats/\(id)/messages", "POST",
                               ["content": content, "source": "phone", "thinking": thinking], timeout: 600)
        return [HubParse.message(o["user_message"]), HubParse.message(o["assistant_message"])].compactMap { $0 }
    }

    func stop(_ id: String) async throws { try await call("/chats/\(id)/stop", "POST", [:]) }

    /// Everything after `since`, then live. Every "data:" line is one event.
    func events(since: Int) -> AsyncThrowingStream<(Int, HubEvent), Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var r = try request("/events?since=\(since)")
                    r.timeoutInterval = 60 // pings come every 15 s
                    r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, resp): (URLSession.AsyncBytes, URLResponse)
                    do { (bytes, resp) = try await URLSession.shared.bytes(for: r) } catch { throw ChatServerError.from(error) }
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else { throw ChatServerError.from(status: status, body: "") }
                    var eventName = ""
                    do {
                        for try await line in bytes.lines {
                            try Task.checkCancellation()
                            if line.hasPrefix("event:") { eventName = line.dropFirst(6).trimmingCharacters(in: .whitespaces); continue }
                            guard line.hasPrefix("data:") else { continue }
                            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            guard let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
                            let type = HubParse.str(obj["type"]).isEmpty ? eventName : HubParse.str(obj["type"])
                            let seq = Int(HubParse.num(obj["seq"]))
                            if let ev = HubParse.event(type, obj) { continuation.yield((seq, ev)) }
                        }
                    } catch is CancellationError { throw CancellationError()
                    } catch let e as ChatServerError { throw e
                    } catch { throw ChatServerError.from(error) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

@MainActor
final class ChatModel: ObservableObject {
    static let shared = ChatModel() // lives on while the chat window is hidden
    @Published var lines: [ChatLine] = []
    @Published var busy = false
    @Published var status = ""
    @Published var finding = false
    private var task: Task<Void, Never>?

    // The PC chat hub. When it answers, chats live on the PC and both sides see them.
    @Published var hubOn = false
    @Published var hubWhy = "" // why the hub is not connected, shown in the chat list
    @Published var hubChats: [HubChat] = []
    @Published var chatID: String?
    @Published var chatTitle = ""
    @Published var returnedDraft: String? // a message to put back in the box when the hub went away
    @Published var newKind = "hub" // what kind of hub chat the next new chat will be
    private var events: Task<Void, Never>?
    private var seq = 0
    private var openSeq = 0
    private var recent: [(Int, HubEvent)] = []
    private var connecting = false
    private var posting = false
    private var heldDeltas: [(mid: String, text: String, thinking: String)] = []
    private var heldChat: String?
    private var deltaFlush: Task<Void, Never>?

    var baseURL: String { UserDefaults.standard.string(forKey: ChatPrefs.urlKey) ?? ChatPrefs.homeURL }
    private var hub: HubClient { HubClient(baseURL: ChatPrefs.hubURL, key: ChatKeychain.load()) }

    /// Photos are sent again only for the last few messages that have them:
    /// every photo resent costs the model room to think.
    static let photoMessagesKept = 2

    /// One user message as the server wants it: plain text, or text and photos.
    static func content(text: String, images: [ChatImage]) -> Any {
        if images.isEmpty { return text }
        var parts: [[String: Any]] = []
        if !text.isEmpty { parts.append(["type": "text", "text": text]) }
        for img in images {
            parts.append(["type": "image_url", "image_url": ["url": img.dataURL]])
        }
        return parts
    }

    @discardableResult
    func send(_ text: String, images: [ChatImage] = [], thinking: Bool) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty, !busy else { return false }
        if hubOn { sendHub(trimmed, images, thinking); return true }
        if ChatPrefs.useHub {
            // "Share chats with PC" is on: chats only go through the hub, never straight to the server.
            guard !connecting else { status = "Still reaching the PC hub…"; return false }
            status = "Reaching the PC hub…"
            Task { [weak self] in
                guard let self else { return }
                await self.connectHub()
                if self.hubOn && !self.busy {
                    self.sendHub(trimmed, images, thinking)
                } else {
                    if self.status.isEmpty || self.status == "Reaching the PC hub…" {
                        self.status = "Couldn't reach the PC hub. Your message is back in the box."
                    }
                    self.returnedDraft = trimmed
                }
            }
            return true
        }
        guard !baseURL.isEmpty else { status = "Set up a server first (the gear, top right)."; return false }
        lines.append(ChatLine(role: .user, text: trimmed, images: images))
        let withPhotos = lines.indices.filter { lines[$0].role == .user && !lines[$0].images.isEmpty }
        let keep = Set(withPhotos.suffix(Self.photoMessagesKept))
        let history = lines.indices.compactMap { i -> [String: Any]? in
            let l = lines[i]
            guard l.error.isEmpty, !l.text.isEmpty || !l.images.isEmpty else { return nil }
            if l.role == .assistant { return ["role": "assistant", "content": l.text] }
            if l.images.isEmpty { return ["role": "user", "content": l.text] }
            if !keep.contains(i) {
                let note = "[\(l.images.count) photo\(l.images.count == 1 ? "" : "s") sent earlier]"
                return ["role": "user", "content": l.text.isEmpty ? note : note + " " + l.text]
            }
            return ["role": "user", "content": Self.content(text: l.text, images: l.images)]
        }
        lines.append(ChatLine(role: .assistant, text: ""))
        let index = lines.count - 1
        busy = true
        status = ""
        let client = ChatClient(baseURL: baseURL, key: ChatKeychain.load())
        let model = UserDefaults.standard.string(forKey: ChatPrefs.modelKey) ?? ""
        task = Task { [weak self] in
            do {
                var gotText = "", gotThinking = "", last = Date()
                @MainActor func put() {
                    guard let self, index < self.lines.count, !gotText.isEmpty || !gotThinking.isEmpty else { return }
                    self.lines[index].text += gotText
                    self.lines[index].thinking += gotThinking
                    gotText = ""; gotThinking = ""; last = Date()
                }
                defer { put() }
                for try await piece in client.stream(model: model, messages: history, thinking: thinking) {
                    guard let self, index < self.lines.count else { break }
                    switch piece {
                    case .text(let t): gotText += t
                    case .thinking(let t): gotThinking += t
                    case .stats(let s): put(); self.lines[index].stats = s
                    }
                    if Date().timeIntervalSince(last) >= 0.1 { put() }
                }
                put()
                if let self, index < self.lines.count, self.lines[index].text.isEmpty, self.lines[index].thinking.isEmpty {
                    self.lines[index].error = "The server sent an empty reply."
                }
            } catch is CancellationError {
                if let self, index < self.lines.count { self.lines[index].stats = "Stopped" }
            } catch {
                HengeLog.log("chat", "reply failed: \(error.localizedDescription)")
                if let self, index < self.lines.count { self.lines[index].error = error.localizedDescription }
            }
            self?.busy = false
        }
        return true
    }

    func stop() {
        if hubOn, let id = chatID {
            let client = hub
            Task { try? await client.stop(id) }
            return
        }
        task?.cancel()
    }

    func clear() {
        stop()
        lines.removeAll()
        status = ""
    }

    /// The yellow light: a fresh chat (in the hub it is made when the first message is sent).
    func newChat(kind: String? = nil) {
        if let kind { newKind = kind }
        guard hubOn else { clear(); return }
        chatID = nil
        chatTitle = ""
        openSeq = 0
        lines.removeAll()
        posting = false
        busy = false
        status = ""
        UserDefaults.standard.removeObject(forKey: ChatPrefs.hubChatKey)
    }

    // MARK: Hub

    /// Uses the PC hub if it answers; otherwise chat goes straight to the model as before.
    func connectHub() async {
        guard ChatPrefs.useHub else { hubWhy = "\"Share chats with PC\" is off (gear menu)."; return }
        guard !connecting else { return }
        if hubOn { await refreshChats(); return }
        guard !busy else { return } // a direct reply is still coming
        connecting = true
        defer { connecting = false }
        let client = hub
        guard await client.healthy() else {
            status = "PC hub not answering. Sending will try again."
            hubWhy = ChatKeychain.load().isEmpty ? "No key saved. Open Server settings and enter the key." : "The PC hub is not answering. Is the PC on and the hub running?"
            return
        }
        do {
            let (list, s) = try await client.chats()
            guard ChatPrefs.useHub, !busy else { return }
            hubChats = list.sorted { $0.updated > $1.updated }
            seq = s
            recent.removeAll()
            hubOn = true
            hubWhy = ""
            lines.removeAll()
            status = ""
            startEvents()
            if let saved = UserDefaults.standard.string(forKey: ChatPrefs.hubChatKey), list.contains(where: { $0.id == saved }) {
                await openChat(saved)
            } else {
                newChat()
            }
        } catch {
            status = "PC hub: \(error.localizedDescription) Sending will try again."
            hubWhy = "PC hub error: \(error.localizedDescription) Check the key in Server settings."
        }
    }

    /// Back to direct chat. What is on screen stays, so the chat can go on.
    func dropHub(_ why: String) {
        events?.cancel()
        events = nil
        hubOn = false
        chatID = nil
        chatTitle = ""
        hubChats = []
        recent.removeAll()
        posting = false
        for i in lines.indices { lines[i].live = false }
        busy = false
        status = why
    }

    private func startEvents() {
        events?.cancel()
        events = Task { [weak self] in
            var fails = 0
            while !Task.isCancelled {
                guard let self else { return }
                let client = self.hub
                if fails > 0 { await self.checkRestart() }
                do {
                    for try await (s, ev) in client.events(since: self.seq) {
                        fails = 0
                        self.apply(s, ev)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    HengeLog.log("chat", "hub events: \(error.localizedDescription)")
                }
                if Task.isCancelled { return }
                fails += 1
                if fails >= 4, !(await client.healthy()) {
                    self.dropHub("PC hub stopped answering. Sending will try again.")
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(min(30, 2 * fails)) * 1_000_000_000)
            }
        }
    }

    /// On reconnect: if the hub's event count went down, the hub restarted.
    /// Start again from its new count and reload the open chat, so new events aren't skipped.
    private func checkRestart() async {
        guard let got = try? await hub.chats(), hubOn else { return }
        let (list, s) = got
        hubChats = list.sorted { $0.updated > $1.updated }
        guard s < seq else { return }
        HengeLog.log("chat", "hub restarted: event count \(seq) -> \(s)")
        seq = s
        recent.removeAll()
        openSeq = 0
        if let id = chatID { await openChat(id) }
    }

    private func apply(_ s: Int, _ ev: HubEvent) {
        if s > 0 {
            if s <= seq { return } // already seen
            seq = s
            recent.append((s, ev))
            if recent.count > 400 { recent.removeFirst(recent.count - 400) }
        }
        switch ev {
        case .created(let c):
            hubChats.removeAll { $0.id == c.id }
            hubChats.insert(c, at: 0)
        case .deleted(let id):
            hubChats.removeAll { $0.id == id }
            if id == chatID {
                newChat()
                status = "That chat was deleted on the PC."
            }
        case .message(let c, let m):
            touch(c, preview: m.text, busy: m.role == "user" || m.status == "streaming")
        case .done(let c, _):
            touch(c, preview: "", busy: false)
            Task { await refreshChats() } // picks up the title and preview the hub made
        case .delta:
            break
        }
        if ev.chatID == chatID, s == 0 || s > openSeq { show(ev) }
    }

    private func touch(_ id: String, preview: String, busy b: Bool) {
        guard let i = hubChats.firstIndex(where: { $0.id == id }) else { return }
        var c = hubChats.remove(at: i)
        if !preview.isEmpty { c.preview = preview }
        c.updated = Date().timeIntervalSince1970
        c.busy = b
        hubChats.insert(c, at: 0)
    }

    private func show(_ ev: HubEvent) {
        if case .delta(_, let mid, let t, let th) = ev {
            if heldChat != chatID { heldDeltas.removeAll() }
            heldChat = chatID
            if let k = heldDeltas.lastIndex(where: { $0.mid == mid }), k == heldDeltas.count - 1 {
                heldDeltas[k].text += t
                heldDeltas[k].thinking += th
            } else {
                heldDeltas.append((mid, t, th))
            }
            if deltaFlush == nil {
                deltaFlush = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    self?.flushDeltas()
                }
            }
            return
        }
        flushDeltas()
        switch ev {
        case .message(_, let m): merge(m)
        case .done(_, let m): merge(m)
        default: break
        }
        refreshBusy()
    }

    /// Puts the held pieces of hub replies on screen in one go.
    private func flushDeltas() {
        deltaFlush?.cancel()
        deltaFlush = nil
        let held = heldDeltas
        heldDeltas.removeAll()
        guard !held.isEmpty, heldChat == chatID else { return }
        var ls = lines
        for (mid, t, th) in held {
            if let i = ls.firstIndex(where: { $0.hubID == mid }) {
                ls[i].text += t
                ls[i].thinking += th
                ls[i].live = true
            } else {
                var l = ChatLine(role: .assistant, text: t)
                l.hubID = mid
                l.thinking = th
                l.source = "model"
                l.live = true
                ls.append(l)
            }
        }
        lines = ls
        refreshBusy()
    }
    /// Puts a hub message on screen, or updates the one already there.
    private func merge(_ m: HubMessage) {
        guard let i = lines.firstIndex(where: { $0.hubID == m.id }) else { lines.append(m.line); return }
        // While a reply streams, keep what the pieces already wrote unless this has more.
        if m.status == "streaming", m.text.count < lines[i].text.count { return }
        lines[i] = m.line
    }

    private func refreshBusy() { busy = posting || lines.contains { $0.live } }

    func openChat(_ id: String) async {
        guard hubOn else { return }
        do {
            let (title, msgs, s) = try await hub.open(id)
            chatID = id
            chatTitle = title
            openSeq = s
            lines = msgs.map(\.line)
            posting = false
            UserDefaults.standard.set(id, forKey: ChatPrefs.hubChatKey)
            for (es, ev) in recent where es > s && ev.chatID == id { show(ev) }
            refreshBusy()
            status = ""
        } catch {
            status = error.localizedDescription
        }
    }

    func refreshChats() async {
        guard hubOn else { return }
        do {
            let (list, _) = try await hub.chats()
            hubChats = list.sorted { $0.updated > $1.updated }
            if let id = chatID, let c = list.first(where: { $0.id == id }) { chatTitle = c.title }
        } catch {
            status = "PC hub: \(error.localizedDescription)"
        }
    }

    func deleteChat(_ id: String) async {
        if id.hasPrefix("oc_") {
            status = "Opencode chats are deleted in opencode on the PC."
            return
        }
        do {
            try await hub.delete(id)
            hubChats.removeAll { $0.id == id }
            if id == chatID { newChat() }
        } catch {
            status = error.localizedDescription
        }
    }

    /// Sends to the hub. The message comes back as an event, so nothing is added here first.
    /// Sends a button answer (/allow, /deny, an option...) even while a reply is still being written:
    /// opencode is waiting for it. Kept apart from sendHub so the running reply is not lost or cut.
    func answer(_ text: String) {
        guard hubOn, let id = chatID, !id.isEmpty else { status = "Not connected to the PC hub."; return }
        let client = hub
        let content = Self.content(text: text, images: [])
        Task { [weak self] in
            do {
                let msgs = try await client.send(id, content: content, thinking: false)
                if let self, self.chatID == id { for m in msgs { self.merge(m) } }
            } catch is CancellationError {
            } catch {
                HengeLog.log("chat", "hub answer failed: \(error.localizedDescription)")
                self?.status = "Couldn't send the answer: \(error.localizedDescription)"
            }
        }
    }

    private func sendHub(_ text: String, _ images: [ChatImage], _ thinking: Bool) {
        posting = true
        busy = true
        status = ""
        let client = hub
        let content = Self.content(text: text, images: images)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                var id = self.chatID ?? ""
                if id.isEmpty {
                    let c = try await client.create(kind: self.newKind)
                    self.hubChats.removeAll { $0.id == c.id }
                    self.hubChats.insert(c, at: 0)
                    self.chatID = c.id
                    self.chatTitle = c.title
                    self.openSeq = 0
                    UserDefaults.standard.set(c.id, forKey: ChatPrefs.hubChatKey)
                    id = c.id
                }
                let msgs = try await client.send(id, content: content, thinking: thinking)
                if self.chatID == id { for m in msgs { self.merge(m) } }
            } catch is CancellationError {
            } catch {
                HengeLog.log("chat", "hub send failed: \(error.localizedDescription)")
                if await client.healthy() {
                    self.status = error.localizedDescription
                } else {
                    self.dropHub("PC hub stopped answering. Your message is back in the box; send again to retry.")
                    self.returnedDraft = text
                }
            }
            self.posting = false
            self.refreshBusy()
        }
    }

    // MARK: Direct server

    /// Checks the PC's permanent address answers, and saves it.
    func findServer() async -> Bool {
        let key = ChatKeychain.load()
        guard !key.isEmpty else { status = "Add the key once in Server settings, then Find server works."; return false }
        finding = true
        defer { finding = false }
        let link = ChatPrefs.homeURL
        status = "Checking \(URL(string: link)?.host ?? link)…"
        do {
            let model = try await ChatClient(baseURL: link, key: key).firstModel()
            UserDefaults.standard.set(link, forKey: ChatPrefs.urlKey)
            if !model.isEmpty { UserDefaults.standard.set(model, forKey: ChatPrefs.modelKey) }
            status = "Connected\(model.isEmpty ? "" : " to \(model)")."
            return true
        } catch {
            status = "Your PC didn't answer: \(error.localizedDescription) Is start-phone running?"
        }
        return false
    }

    func test(url: String, key: String) async {
        status = "Checking…"
        do {
            let model = try await ChatClient(baseURL: url, key: key).firstModel()
            if !model.isEmpty { UserDefaults.standard.set(model, forKey: ChatPrefs.modelKey) }
            status = "Works\(model.isEmpty ? "" : " — model \(model)")."
        } catch {
            status = error.localizedDescription
        }
    }
}

// MARK: - Screens

/// Pure black and the Claude terminal's colors.
enum Oled {
    static let page = Color.black
    static let bar = LinearGradient(colors: [Color(white: 0.16), Color(white: 0.10)], startPoint: .top, endPoint: .bottom)
    static let text = Color(white: 0.92)
    static let dim = Color(white: 0.55)
    static let faint = Color(white: 0.36)
    static let line = Color(white: 0.22)
    static let orange = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let user = Color(white: 0.09)
    static let good = Color(red: 0.19, green: 1, blue: 0.59)
    static let bad = Color(red: 1, green: 0.48, blue: 0.44)
    static func mono(_ size: CGFloat = 14, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

/// The Chat tab: opens the chat as a Mac window that can be hidden and brought back, like the Claude terminal.
struct ChatTabView: View {
    @ObservedObject private var chat = ChatModel.shared
    @AppStorage(ChatPrefs.urlKey) private var baseURL = ChatPrefs.homeURL
    @State private var showWindow = false
    @State private var opened = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Circle().fill(chat.busy ? Oled.orange : (chat.hubOn ? Oled.good : (baseURL.isEmpty ? Oled.bad : Oled.good))).frame(width: 10, height: 10)
                        Text(chat.busy ? "Answering…" : (chat.hubOn ? "PC hub" : (baseURL.isEmpty ? "No server yet" : (URL(string: baseURL)?.host ?? baseURL))))
                            .font(Oled.mono(15, .bold)).foregroundStyle(Oled.text).lineLimit(1)
                    }
                    Button(opened || !chat.lines.isEmpty ? "Show Chat" : "Open Chat") { opened = true; showWindow = true }
                        .buttonStyle(DeskButtonStyle(enabled: true))
                    Text(chat.lines.isEmpty ? "The red button hides the chat; it keeps going and comes back here."
                         : "\(chat.lines.count) message\(chat.lines.count == 1 ? "" : "s") so far. Hiding it doesn't stop an answer.")
                        .font(.system(size: 13)).foregroundStyle(Oled.dim)
                }
                .padding(.horizontal, 16).padding(.vertical, 12).deskColumn()
            }
            .background(Oled.page)
            .navigationTitle("Chat")
            .fullScreenCover(isPresented: $showWindow) { ChatWindow(chat: chat) }
        }
        .onAppear { if !opened { opened = true; showWindow = true } } // opens straight away the first time
    }
}

/// The chat in a macOS window: red hides it, yellow starts a new chat, green copies everything.
struct ChatWindow: View {
    @ObservedObject var chat: ChatModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ChatPrefs.urlKey) private var baseURL = ChatPrefs.homeURL
    @AppStorage(ChatPrefs.modelKey) private var model = ""
    @AppStorage(ChatPrefs.thinkingKey) private var thinking = false
    @AppStorage(ChatPrefs.showThinkingKey) private var showThinking = false
    @State private var draft = ""
    @State private var showServer = false
    @State private var showChats = false
    @AppStorage(ChatPrefs.useHubKey) private var useHub = false
    @State private var picks: [PhotosPickerItem] = []
    @State private var photos: [ChatImage] = []
    @State private var loadingPhotos = false
    @FocusState private var typing: Bool
    @State private var showHelp = false
    @State private var history: [String] = []
    @State private var historyAt: Int? = nil
    @State private var tabAt = 0
    @State private var tabStem = ""

    private func light(_ r: Double, _ g: Double, _ b: Double, _ label: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Circle().fill(Color(red: r, green: g, blue: b)).frame(width: 13, height: 13)
                .overlay(Circle().strokeBorder(.black.opacity(0.25), lineWidth: 0.5))
                .frame(width: 26, height: 30).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private var allText: String {
        chat.lines.map { l in
            let p = l.images.isEmpty ? "" : "[\(l.images.count) photo\(l.images.count == 1 ? "" : "s")] "
            return (l.role == .user ? (l.source == "pc" ? "> [pc] " : "> ") : "⏺ ") + p + l.text
        }.joined(separator: "\n\n")
    }

    private var title: String {
        if chat.hubOn { return "hub — " + (chat.chatTitle.isEmpty ? "new chat" : chat.chatTitle) }
        let host = URL(string: baseURL)?.host ?? "no server"
        return model.isEmpty ? "chat — \(host)" : "\(model) — \(host)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                light(1.0, 0.37, 0.34, "Hide") { typing = false; dismiss() }
                light(1.0, 0.74, 0.18, "New chat") { chat.newChat() }
                    .contextMenu {
                        Button { chat.newChat(kind: "hub") } label: { Label("Plain chat", systemImage: "bubble.left") }
                        Button { chat.newChat(kind: "opencode") } label: { Label("opencode (tools, shows on PC)", systemImage: "hammer") }
                    }
                light(0.16, 0.79, 0.25, "Copy everything") { UIPasteboard.general.string = allText; chat.status = "Copied the whole chat." }
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left").font(.system(size: 11)).foregroundStyle(Oled.dim)
                    Text(title).font(Oled.mono(13, .medium)).foregroundStyle(Color(white: 0.82))
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
                .frame(maxWidth: .infinity).padding(.horizontal, 6)
                if true {
                    Button { showChats = true } label: {
                        Image(systemName: "list.bullet").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(white: 0.85))
                            .frame(width: 30, height: 24)
                    }
                    .accessibilityLabel("Chats")
                }
                Menu {
                    Toggle("Share chats with PC", isOn: $useHub)
                    Button { showChats = true } label: { Label("Chats", systemImage: "list.bullet") }
                    Toggle("Let it think", isOn: $thinking)
                    Toggle("Show thinking", isOn: $showThinking)
                    Button { Task { await chat.findServer() } } label: { Label("Find server", systemImage: "antenna.radiowaves.left.and.right") }
                    Button { showServer = true } label: { Label("Server settings", systemImage: "server.rack") }
                } label: {
                    Image(systemName: "gearshape").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(white: 0.85))
                        .frame(width: 30, height: 24)
                        .background(Color(white: 0.22), in: Rectangle())
                        .overlay(Rectangle().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                }
            }
            .padding(.horizontal, 10).frame(height: 38)
            .background(Oled.bar)
            Rectangle().fill(Oled.line).frame(height: 1)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if chat.lines.isEmpty { welcome }
                        let answered = Set(chat.lines.map(\.hubID))
                        ForEach(chat.lines) { line in
                            ChatBubble(line: line, showThinking: showThinking,
                                       live: line.live || (chat.busy && !chat.hubOn && line.id == chat.lines.last?.id),
                                       resolved: line.ask.map { answered.contains($0.answerID) } ?? false,
                                       act: { chat.answer($0) },
                                       typeOwn: { typing = true })
                                .equatable()
                                .id(line.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 12).padding(.vertical, 12)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: chat.lines) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            if !chat.status.isEmpty {
                Text(chat.status).font(Oled.mono(12)).foregroundStyle(Oled.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 4)
            }
            inputBar
        }
        .background(Oled.page.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showServer) { ChatServerSheet(chat: chat) }
        .sheet(isPresented: $showChats) { HubChatList(chat: chat) }
        .sheet(isPresented: $showHelp) { ChatHelpSheet() }
        .task { await chat.connectHub() }
        .onChange(of: useHub) { on in
            if on { Task { await chat.connectHub() } } else if chat.hubOn { chat.dropHub("Direct chat.") }
        }
        .onChange(of: chat.returnedDraft) { d in
            guard let d else { return }
            if draft.isEmpty { draft = d }
            chat.returnedDraft = nil
        }
    }

    /// The box Claude Code greets you with.
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("✻").font(Oled.mono(16, .bold)).foregroundStyle(Oled.orange)
                Text("Welcome to GrokActions Chat").font(Oled.mono(15, .bold)).foregroundStyle(Oled.text)
            }
            Text(baseURL.isEmpty ? "No server set yet." : "Server: \(URL(string: baseURL)?.host ?? baseURL)")
                .font(Oled.mono(13)).foregroundStyle(Oled.dim)
            Text("Run start-phone on your PC, then Find server — or set it up in Server settings (the gear).")
                .font(Oled.mono(12)).foregroundStyle(Oled.faint)
            HStack(spacing: 8) {
                Button { Task { await chat.findServer() } } label: {
                    if chat.finding { ProgressView().tint(Oled.orange) } else { Text("Find server").font(Oled.mono(13, .semibold)) }
                }
                .foregroundStyle(.black).padding(.horizontal, 12).padding(.vertical, 7)
                .background(Oled.orange, in: RoundedRectangle(cornerRadius: 6)).disabled(chat.finding)
                Button { showServer = true } label: { Text("Settings").font(Oled.mono(13)) }
                    .foregroundStyle(Oled.text).padding(.horizontal, 12).padding(.vertical, 7)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Oled.line))
            }
            .padding(.top, 4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Oled.orange.opacity(0.7), lineWidth: 1))
    }

    /// Turns what was picked into shrunk photos, at most four waiting at once.
    private func loadPicks(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        loadingPhotos = true
        defer { loadingPhotos = false; picks = [] }
        var failed = 0
        for item in items {
            guard photos.count < 4 else { break }
            if let data = try? await item.loadTransferable(type: Data.self),
               let img = await Task.detached(priority: .userInitiated, operation: { ChatImage.make(from: data) }).value {
                photos.append(img)
            } else { failed += 1 }
        }
        if failed > 0 { chat.status = "\(failed) photo\(failed == 1 ? "" : "s") couldn't be opened." }
    }

    private var pendingPhotos: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(photos) { img in
                    Image(uiImage: img.thumb).resizable().scaledToFill()
                        .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Oled.line))
                        .overlay(alignment: .topTrailing) {
                            Button { photos.removeAll { $0.id == img.id } } label: {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 17))
                                    .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.75))
                            }
                            .offset(x: 6, y: -6).accessibilityLabel("Remove photo")
                        }
                }
                if loadingPhotos { ProgressView().tint(Oled.orange).frame(width: 56, height: 56) }
            }
            .padding(.top, 8).padding(.horizontal, 2)
        }
    }

    private func sendDraft() {
        let cmd = draft.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cmd == "/help" || cmd == "?" { draft = ""; showHelp = true; return }
        if cmd == "/sessions" || cmd == "/chats" { draft = ""; showChats = true; return }
        let sent = draft
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && photos.isEmpty { return }
        if chat.send(draft, images: photos, thinking: thinking) {
            let t = sent.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty && history.last != t { history.append(t); if history.count > 100 { history.removeFirst() } }
            historyAt = nil
            draft = ""; photos = []
        }
    }

    /// ↑ and ↓: step through what you sent before.
    private func historyStep(_ up: Bool) {
        guard !history.isEmpty else { return }
        var i = historyAt ?? history.count
        i += up ? -1 : 1
        if i < 0 { i = 0 }
        if i >= history.count { historyAt = nil; draft = ""; return }
        historyAt = i
        draft = history[i]
    }

    /// Tab: finish a / command; pressing it again goes to the next match.
    private func tabComplete() {
        let all = ["/allow", "/always", "/deny", "/reject", "/image", "/video", "/sessions", "/chats", "/help"]
        if !all.contains(draft) { tabStem = draft; tabAt = 0 }
        let stem = tabStem.lowercased()
        let hits = stem.hasPrefix("/") ? all.filter { $0.hasPrefix(stem) } : all
        guard !hits.isEmpty else { return }
        draft = hits[tabAt % hits.count]
        tabAt += 1
    }

    private func key(_ label: String, _ name: String, wide: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(label).font(Oled.mono(13, .bold)).foregroundStyle(Oled.text)
                .frame(minWidth: wide ? 52 : 36, minHeight: 32).padding(.horizontal, 4)
                .background(Oled.line, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    /// The row of keys above the keyboard (only while typing).
    private var keyBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                key("esc", "Escape: stop the answer") { if chat.busy { chat.stop() } else { draft = ""; historyAt = nil } }
                key("tab", "Tab: finish a command") { tabComplete() }
                key("↑", "Earlier message") { historyStep(true) }
                key("↓", "Later message") { historyStep(false) }
                key("←", "Cursor left") { KeyCursor.move(-1) }
                key("→", "Cursor right") { KeyCursor.move(1) }
                key("↵ line", "New line", wide: true) { KeyCursor.insert("\n") }
                key("⏎ send", "Send", wide: true) { sendDraft() }
                key("?", "Help") { showHelp = true }
                key("⌨︎↓", "Hide keyboard") { typing = false }
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
        }
        .background(Oled.page)
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 0) {
        if typing { keyBar.padding(.horizontal, -12) }
        if !photos.isEmpty || loadingPhotos { pendingPhotos }
        HStack(alignment: .bottom, spacing: 8) {
            PhotosPicker(selection: $picks, maxSelectionCount: max(1, 4 - photos.count), matching: .images) {
                Image(systemName: "photo").font(.system(size: 15)).foregroundStyle(photos.count >= 4 ? Oled.faint : Oled.dim)
                    .frame(width: 26, height: 30)
            }
            .disabled(photos.count >= 4 || loadingPhotos)
            .padding(.bottom, 3)
            .accessibilityLabel("Add photos")
            .onChange(of: picks) { items in Task { await loadPicks(items) } }
            Button { thinking.toggle() } label: {
                Image(systemName: thinking ? "brain.head.profile.fill" : "brain.head.profile")
                    .font(.system(size: 15)).foregroundStyle(thinking ? Oled.orange : Oled.dim)
                    .frame(width: 26, height: 30)
            }
            .padding(.bottom, 3)
            .accessibilityLabel(thinking ? "Thinking on" : "Thinking off")
            TextField("", text: $draft, prompt: Text("Try \"explain this\"").foregroundColor(Oled.faint), axis: .vertical)
                .font(Oled.mono(15)).foregroundStyle(Oled.text).tint(Oled.orange)
                .lineLimit(1...6).focused($typing)
                .padding(.vertical, 8)
            if chat.busy {
                Button { chat.stop() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                        Text("Stop").font(Oled.mono(13, .bold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10).frame(height: 30).background(Oled.bad, in: RoundedRectangle(cornerRadius: 6))
                }
                .padding(.bottom, 3)
                .accessibilityLabel("Stop the answer")
            } else {
                let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && photos.isEmpty || loadingPhotos
                Button { sendDraft() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 14, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 30, height: 30).background(empty ? Oled.faint : Oled.orange, in: RoundedRectangle(cornerRadius: 6))
                }
                .disabled(empty).padding(.bottom, 3)
            }
        }
        }
        .padding(.horizontal, 12)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(typing ? Oled.dim : Oled.line, lineWidth: 1))
        .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 8)
        .background(Oled.page)
    }
}

/// One message, the way Claude Code prints them: "> " for yours, an orange dot for the answer.
struct ChatBubble: View, Equatable {
    let line: ChatLine
    let showThinking: Bool
    let live: Bool
    var resolved = false
    var act: (String) -> Void = { _ in }
    var typeOwn: () -> Void = {}
    @State private var open = false
    @State private var sent = false
    @State private var picks: [Int: Set<String>] = [:]

    static func == (a: ChatBubble, b: ChatBubble) -> Bool {
        a.live == b.live && a.showThinking == b.showThinking && a.resolved == b.resolved && a.line == b.line
    }

    var body: some View {
        if line.role == .user {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(">").font(Oled.mono(14, .bold)).foregroundStyle(Oled.dim)
                VStack(alignment: .leading, spacing: 8) {
                    if line.source == "pc" {
                        Text("pc").font(Oled.mono(10, .bold)).foregroundStyle(.black)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Oled.orange, in: RoundedRectangle(cornerRadius: 3))
                    }
                    if !line.images.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(line.images) { img in
                                Image(uiImage: img.thumb).resizable().scaledToFill()
                                    .frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 5))
                                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Oled.line))
                            }
                        }
                    }
                    if !line.text.isEmpty {
                        Text(line.text).font(Oled.mono(14)).foregroundStyle(Oled.text).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Oled.user, in: RoundedRectangle(cornerRadius: 6))
            .contextMenu { copy }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if !line.thinking.isEmpty {
                    Button { open.toggle() } label: {
                        HStack(spacing: 6) {
                            Text("✻").foregroundStyle(Oled.orange)
                            Text(live && line.text.isEmpty ? "Thinking…" : "Thought").italic()
                            Image(systemName: (open || showThinking) ? "chevron.down" : "chevron.right").font(.system(size: 9))
                        }
                        .font(Oled.mono(12)).foregroundStyle(Oled.dim)
                    }
                    .buttonStyle(.plain)
                    if open || showThinking {
                        Text(line.thinking).font(Oled.mono(12)).italic().foregroundStyle(Oled.faint).textSelection(.enabled)
                            .padding(.leading, 10)
                            .overlay(alignment: .leading) { Rectangle().fill(Oled.line).frame(width: 1) }
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("⏺").font(Oled.mono(11)).foregroundStyle(line.error.isEmpty ? (live ? Oled.orange : Oled.text) : Oled.bad)
                    VStack(alignment: .leading, spacing: 6) {
                        if !line.text.isEmpty {
                            let parts = HubMedia.split(line.text)
                            if parts.count == 1, case .text = parts[0] {
                                Text(live ? AttributedString(line.text) : markdown(line.text)).font(Oled.mono(14)).foregroundStyle(Oled.text).textSelection(.enabled)
                            } else {
                                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                                    switch part {
                                    case .text(let t):
                                        Text(live ? AttributedString(t) : HubMedia.styled(t)).font(Oled.mono(14)).foregroundStyle(Oled.text).textSelection(.enabled)
                                    case .media(let label, let url):
                                        HubMediaView(label: label, url: url)
                                    }
                                }
                            }
                        } else if live && line.thinking.isEmpty {
                            Text("Working…").font(Oled.mono(14)).foregroundStyle(Oled.orange)
                        }
                        if !line.error.isEmpty {
                            Text("⎿ " + line.error).font(Oled.mono(12)).foregroundStyle(Oled.bad)
                        }
                        if !line.stats.isEmpty {
                            Text(line.stats).font(Oled.mono(11)).foregroundStyle(Oled.faint)
                        }
                        if let ask = line.ask { askView(ask) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .contextMenu { copy }
        }
    }

    // MARK: opencode asking

    private func askButton(_ title: String, _ color: Color, filled: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Oled.mono(13, .bold)).foregroundStyle(filled ? .black : color)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(filled ? color : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(color.opacity(0.7), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func reply(_ text: String) {
        guard !sent, !resolved else { return }
        sent = true
        act(text)
    }

    @ViewBuilder private func askView(_ ask: HubAsk) -> some View {
        let done = resolved || sent
        VStack(alignment: .leading, spacing: 8) {
            if ask.isPermission {
                Text("Allow \(ask.kind.isEmpty ? "this" : ask.kind)?").font(Oled.mono(13, .bold)).foregroundStyle(Oled.orange)
                ForEach(Array(ask.patterns.enumerated()), id: \.offset) { _, p in
                    Text(p).font(Oled.mono(12)).foregroundStyle(Oled.dim).textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    askButton("Allow once", Oled.good, filled: true) { reply("/allow") }
                    askButton("Always", Oled.good) { reply("/always") }
                    askButton("Deny", Oled.bad) { reply("/deny") }
                }
            } else {
                let toggles = ask.questions.count > 1 || ask.questions.contains { $0.multiple }
                ForEach(Array(ask.questions.enumerated()), id: \.offset) { qi, q in
                    VStack(alignment: .leading, spacing: 6) {
                        if !q.header.isEmpty {
                            Text(q.header).font(Oled.mono(12, .bold)).foregroundStyle(Oled.orange)
                        }
                        if !q.question.isEmpty {
                            Text(q.question).font(Oled.mono(13)).foregroundStyle(Oled.text)
                        }
                        ForEach(q.options, id: \.self) { o in
                            let on = picks[qi, default: []].contains(o)
                            askButton((toggles ? (on ? "☑ " : "☐ ") : "") + o, Oled.orange, filled: on) {
                                if toggles {
                                    var set = picks[qi, default: []]
                                    if !q.multiple { set.removeAll() }
                                    if on { set.remove(o) } else { set.insert(o) }
                                    picks[qi] = set
                                } else {
                                    reply(o)
                                }
                            }
                        }
                        if q.custom {
                            askButton("✎ Type your own", Oled.dim) { typeOwn() }
                        }
                    }
                }
                HStack(spacing: 8) {
                    if toggles {
                        let ready = ask.questions.indices.allSatisfy { !picks[$0, default: []].isEmpty || ask.questions[$0].options.isEmpty }
                        askButton("Confirm", Oled.good, filled: true) {
                            let lines = ask.questions.indices.map { qi in
                                ask.questions[qi].options.filter { picks[qi, default: []].contains($0) }.joined(separator: ", ")
                            }
                            reply(lines.joined(separator: "\n"))
                        }
                        .disabled(!ready).opacity(ready ? 1 : 0.4)
                    }
                    askButton("Reject", Oled.bad) { reply("/reject") }
                }
            }
            if done {
                Text(resolved ? "⎿ answered" : "⎿ sending…").font(Oled.mono(11)).foregroundStyle(Oled.faint)
            }
        }
        .padding(.top, 4)
        .disabled(done)
        .opacity(done ? 0.45 : 1)
    }

    private var copy: some View {
        Button { UIPasteboard.general.string = line.text } label: { Label("Copy", systemImage: "doc.on.doc") }
    }

    /// Finished replies are styled once and kept; a reply still arriving shows as plain text.
    private static var styled: [UUID: (String, AttributedString)] = [:]

    private func markdown(_ s: String) -> AttributedString {
        if let (t, a) = Self.styled[line.id], t == s { return a }
        let a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        if Self.styled.count > 300 { Self.styled.removeAll() }
        Self.styled[line.id] = (s, a)
        return a
    }
}

struct ChatServerSheet: View {
    @ObservedObject var chat: ChatModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ChatPrefs.urlKey) private var baseURL = ChatPrefs.homeURL
    @AppStorage(ChatPrefs.modelKey) private var model = ""
    @State private var urlText = ""
    @State private var key = ""
    @State private var showKey = false
    @AppStorage(ChatPrefs.useHubKey) private var useHub = false
    @State private var hubText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("PC chat hub") {
                    Toggle("Share chats with PC", isOn: $useHub)
                    TextField(ChatPrefs.hubHome, text: $hubText)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    Button("Check hub") {
                        saveFields()
                        Task {
                            if chat.hubOn { chat.dropHub("Checking the hub…") }
                            await chat.connectHub()
                        }
                    }
                    .disabled(!useHub)
                    Text("With this on, phone and PC see the same chats, live. Chats only go through the hub while this is on; if it doesn't answer, your message is put back. Turn it off to talk to the server below directly. It uses the same key.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Button { Task { if await chat.findServer() { urlText = baseURL } } } label: {
                        HStack {
                            Label("Find server", systemImage: "antenna.radiowaves.left.and.right")
                            if chat.finding { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(chat.finding || key.isEmpty)
                    Text("Checks that the default server answers and switches to it. It needs the key saved below.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Server") {
                    TextField(ChatPrefs.homeURL, text: $urlText)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    Button("Use this phone (127.0.0.1:8080)") { urlText = ChatPrefs.phoneURL }
                    TextField("Model (blank = server's default)", text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section("Key") {
                    HStack {
                        if showKey { TextField("API key", text: $key) } else { SecureField("API key", text: $key) }
                        Button { showKey.toggle() } label: { Image(systemName: showKey ? "eye.slash" : "eye") }
                            .buttonStyle(.borderless)
                    }
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("Kept in the phone's Keychain. Leave blank for a server without a key.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Button("Save and test") {
                        saveFields()
                        Task { await chat.test(url: baseURL, key: key) }
                    }
                    .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty)
                    if !chat.status.isEmpty { Text(chat.status).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { saveFields(); dismiss() } }
            }
            .onAppear { urlText = baseURL; hubText = ChatPrefs.hubURL; key = ChatKeychain.load() }
            .onChange(of: key) { k in ChatKeychain.save(k.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }

    private func saveFields() {
        baseURL = ChatPrefs.normalized(urlText)
        urlText = baseURL
        let h = ChatPrefs.normalizedHub(hubText)
        UserDefaults.standard.set(h == ChatPrefs.hubHome ? "" : h, forKey: ChatPrefs.hubURLKey)
        hubText = ChatPrefs.hubURL
        ChatKeychain.save(key.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// The hub's chats: tap one to open it, swipe to delete.
struct HubChatList: View {
    @ObservedObject var chat: ChatModel
    @Environment(\.dismiss) private var dismiss

    private func when(_ t: Double) -> String {
        guard t > 0 else { return "" }
        let d = Date(timeIntervalSince1970: t > 1e12 ? t / 1000 : t)
        return RelativeDateTimeFormatter().localizedString(for: d, relativeTo: Date())
    }

    var body: some View {
        NavigationStack {
            List {
                if !chat.hubOn {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Not connected to the PC hub").font(Oled.mono(14, .semibold)).foregroundStyle(Oled.bad)
                        Text(chat.hubWhy.isEmpty ? "Trying to connect…" : chat.hubWhy).font(Oled.mono(12)).foregroundStyle(Oled.dim)
                        Button("Try again") { Task { await chat.connectHub() } }.foregroundStyle(Oled.orange)
                    }
                }
                Button { chat.newChat(); dismiss() } label: {
                    Label("New chat", systemImage: "square.and.pencil").foregroundStyle(Oled.orange)
                }
                ForEach(chat.hubChats) { c in
                    Button {
                        Task { await chat.openChat(c.id) }
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                if c.busy { Circle().fill(Oled.orange).frame(width: 7, height: 7) }
                                if c.isOpencode {
                                    Image(systemName: "terminal").font(.system(size: 11)).foregroundStyle(Oled.dim)
                                }
                                Text(c.title.isEmpty ? "Untitled" : c.title).font(Oled.mono(14, .semibold))
                                    .foregroundStyle(c.id == chat.chatID ? Oled.orange : Oled.text).lineLimit(1)
                                Spacer()
                                Text(when(c.updated)).font(Oled.mono(11)).foregroundStyle(Oled.faint)
                            }
                            if !c.preview.isEmpty {
                                Text(c.preview).font(Oled.mono(12)).foregroundStyle(Oled.dim).lineLimit(2)
                            }
                        }
                    }
                }
                .onDelete { idx in
                    let ids = idx.map { chat.hubChats[$0].id }
                    Task { for id in ids { await chat.deleteChat(id) } }
                }
            }
            .refreshable { await chat.refreshChats() }
            .task { if chat.hubOn { await chat.refreshChats() } else { await chat.connectHub() } }
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}


// MARK: Pictures and videos from the hub

/// Finds ![image](url) and ![video](url) in a reply and splits it into text and media pieces.
enum HubMedia {
    enum Part { case text(String), media(String, URL) }

    private static let pattern = try! NSRegularExpression(pattern: #"!\[([^\]]*)\]\((https?://[^)\s]+)\)"#)

    static func split(_ s: String) -> [Part] {
        let ns = s as NSString
        var out: [Part] = []
        var at = 0
        for m in pattern.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            guard let url = URL(string: ns.substring(with: m.range(at: 2))) else { continue }
            let before = ns.substring(with: NSRange(location: at, length: m.range.location - at))
            if !before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append(.text(before.trimmingCharacters(in: .newlines)))
            }
            out.append(.media(ns.substring(with: m.range(at: 1)), url))
            at = m.range.location + m.range.length
        }
        if out.isEmpty { return [.text(s)] }
        let rest = ns.substring(from: at)
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(.text(rest.trimmingCharacters(in: .newlines))) }
        return out
    }

    static func styled(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    /// Recently shown pictures, so scrolling does not fetch them again.
    static let cache: NSCache<NSURL, Loaded> = { let c = NSCache<NSURL, Loaded>(); c.countLimit = 12; return c }()

    final class Loaded {
        let image: UIImage
        let data: Data
        init(image: UIImage, data: Data) { self.image = image; self.data = data }
    }

    /// Fetches a hub picture (no key needed) and turns animated webp/gif into a moving UIImage.
    static func load(_ url: URL) async throws -> Loaded {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.cachePolicy = .returnCacheDataElseLoad
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
            throw ChatServerError(message: "The hub answered \(h.statusCode) for this picture.")
        }
        guard let img = decode(data) else { throw ChatServerError(message: "This picture could not be read.") }
        let l = Loaded(image: img, data: data)
        cache.setObject(l, forKey: url as NSURL)
        return l
    }

    static func decode(_ data: Data) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return UIImage(data: data) }
        let n = CGImageSourceGetCount(src)
        if n <= 1 { return UIImage(data: data) }
        var frames: [UIImage] = []
        var total = 0.0
        for i in 0..<n {
            guard let cg = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
            frames.append(UIImage(cgImage: cg))
            total += frameDelay(src, i)
        }
        guard !frames.isEmpty else { return UIImage(data: data) }
        return UIImage.animatedImage(with: frames, duration: total > 0 ? total : Double(frames.count) / 16)
    }

    private static func frameDelay(_ src: CGImageSource, _ i: Int) -> Double {
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any] else { return 0.06 }
        for key in [kCGImagePropertyWebPDictionary, kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary] {
            if let d = props[key] as? [CFString: Any] {
                let v = (d[kCGImagePropertyWebPUnclampedDelayTime] ?? d[kCGImagePropertyGIFUnclampedDelayTime]
                         ?? d[kCGImagePropertyWebPDelayTime] ?? d[kCGImagePropertyGIFDelayTime]
                         ?? d[kCGImagePropertyAPNGUnclampedDelayTime] ?? d[kCGImagePropertyAPNGDelayTime]) as? Double
                if let v, v > 0.01 { return v }
            }
        }
        return 0.06
    }
}

/// A UIImageView, so animated pictures move (SwiftUI's Image shows only the first frame).
struct AnimatedImageView: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIImageView {
        let v = UIImageView()
        v.contentMode = .scaleAspectFit
        v.clipsToBounds = true
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        v.setContentHuggingPriority(.defaultLow, for: .horizontal)
        v.setContentHuggingPriority(.defaultLow, for: .vertical)
        return v
    }

    func updateUIView(_ v: UIImageView, context: Context) {
        if v.image !== image { v.image = image }
        if image.images != nil && !v.isAnimating { v.startAnimating() }
    }
}

/// One picture or video in a reply. Tap to see it big and save or share it.
struct HubMediaView: View {
    let label: String
    let url: URL
    @State private var loaded: HubMedia.Loaded?
    @State private var failed = ""
    @State private var big = false

    private var ratio: CGFloat {
        guard let s = loaded?.image.size, s.width > 0, s.height > 0 else { return 1 }
        return s.width / s.height
    }

    var body: some View {
        Group {
            if let loaded {
                AnimatedImageView(image: loaded.image)
                    .aspectRatio(ratio, contentMode: .fit)
                    .frame(maxWidth: 320, maxHeight: 320, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Oled.line))
                    .contentShape(Rectangle())
                    .onTapGesture { big = true }
                    .accessibilityLabel(label.isEmpty ? "Picture" : label)
            } else if !failed.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Link(label.isEmpty ? url.absoluteString : "Open \(label)", destination: url).font(Oled.mono(13))
                    Text(failed).font(Oled.mono(11)).foregroundStyle(Oled.faint)
                }
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(label.lowercased() == "video" ? "Loading video…" : "Loading picture…").font(Oled.mono(12)).foregroundStyle(Oled.dim)
                }
                .frame(width: 200, height: 120).background(Oled.user, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .task(id: url) {
            guard loaded == nil else { return }
            do { loaded = try await HubMedia.load(url) } catch is CancellationError {
            } catch { failed = error.localizedDescription }
        }
        .fullScreenCover(isPresented: $big) {
            if let loaded { HubMediaBig(label: label, url: url, loaded: loaded) }
        }
    }
}

struct HubMediaBig: View {
    let label: String
    let url: URL
    let loaded: HubMedia.Loaded
    @Environment(\.dismiss) private var dismiss
    @State private var share: URL?

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            AnimatedImageView(image: loaded.image).ignoresSafeArea(edges: .bottom)
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 40, height: 40).background(.white.opacity(0.15), in: Circle())
                }
                Spacer()
                Button {
                    let f = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent.isEmpty ? "hub-picture.png" : url.lastPathComponent)
                    try? loaded.data.write(to: f, options: .atomic)
                    share = f
                } label: {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 40, height: 40).background(.white.opacity(0.15), in: Circle())
                }
                .accessibilityLabel("Save or share")
            }
            .padding(.horizontal, 16).padding(.top, 8)
        }
        .sheet(item: Binding(get: { share.map(ShareFile.init) }, set: { if $0 == nil { share = nil } })) { f in
            ShareSheet(items: [f.url])
        }
    }
}

struct ShareFile: Identifiable { let url: URL; var id: String { url.path } }

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}


/// Moves the text cursor in whatever text box is being typed in.
@MainActor
enum KeyCursor {
    fileprivate static weak var found: UIResponder?

    private static func current() -> UITextInput? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.henge_findFirst(_:)), to: nil, from: nil, for: nil)
        return found as? UITextInput
    }

    static func move(_ by: Int) {
        guard let t = current(), let r = t.selectedTextRange else { return }
        let from = by < 0 ? r.start : r.end
        let p = t.position(from: from, offset: by) ?? (by < 0 ? t.beginningOfDocument : t.endOfDocument)
        t.selectedTextRange = t.textRange(from: p, to: p)
    }

    static func insert(_ text: String) {
        guard let t = current(), let r = t.selectedTextRange else { return }
        t.replace(r, withText: text)
    }
}

extension UIResponder {
    @objc func henge_findFirst(_ sender: Any?) { KeyCursor.found = self }
}

/// The "?" sheet: what the keys and commands do.
struct ChatHelpSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let rows: [(String, String)] = [
        ("esc", "Stop the answer. When nothing is running, clears the box."),
        ("tab", "Finish a / command. Press again for the next one."),
        ("↑ ↓", "Bring back messages you sent before."),
        ("← →", "Move the cursor one letter."),
        ("↵ line", "Start a new line without sending."),
        ("⏎ send", "Send the message."),
        ("⌨︎↓", "Hide the keyboard."),
        ("/allow", "Allow once (same as the button)."),
        ("/always", "Always allow this kind of action."),
        ("/deny", "Say no to a permission request."),
        ("/reject", "Skip a question."),
        ("/sessions", "Open the list of chats (also /chats)."),
        ("/help", "Show this page (also ?)."),
        ("Lights", "Red hides the chat, yellow starts a new chat."),
        ("Brain", "Turns thinking on or off."),
    ]
    var body: some View {
        NavigationStack {
            List(rows, id: \.0) { r in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(r.0).font(Oled.mono(14, .bold)).foregroundStyle(Oled.orange).frame(width: 84, alignment: .leading)
                    Text(r.1).font(.system(size: 15))
                }
            }
            .navigationTitle("Chat help")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
