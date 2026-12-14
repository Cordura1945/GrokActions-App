import SwiftUI

/// One line of the status card: coloured dot, name, value.
private struct StatusRow: View {
    let name: String
    let value: String
    let color: Color
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(name).font(.system(size: 15)).foregroundStyle(Desk.text)
            Spacer()
            Text(value).font(.system(size: 15)).foregroundStyle(Desk.dim)
        }
        .padding(.horizontal, 16).frame(height: 46)
    }
}

/// Full-width rounded button: filled (main action) or outlined (second action).
private struct TabButtonStyle: ButtonStyle {
    var filled = true
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(!enabled ? Desk.faint : filled ? Color.white : Desk.accentLight)
            .frame(maxWidth: .infinity).frame(height: 52)
            .background { if filled { shape.fill(enabled ? Desk.accent : Desk.raised) } }
            .overlay { if !filled { shape.strokeBorder(enabled ? Desk.accent.opacity(0.6) : Desk.hairline, lineWidth: 1) } }
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// The Claude tab: opens the Claude Code terminal straight away, and sends screenshots to it.
struct ClaudeTabView: View {
    @ObservedObject private var store = MacAppsStore.shared
    @ObservedObject private var session = TerminalSession.shared
    @ObservedObject private var jit = JITCoordinator.shared
    @State private var showTerminal = false
    @State private var jitReady = JITBootstrap.ready
    @AppStorage("terminal.arguments") private var arguments = ""

    private var claude: MacApp? {
        store.apps.first { $0.canRun && ($0.executable as NSString).lastPathComponent.lowercased().hasPrefix("claude") }
    }

    private var blocked: Bool { !session.started && henge_tl_ran_program() != 0 }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Claude Code").font(.system(size: 28, weight: .bold)).foregroundStyle(Desk.text)
            Text(session.started ? "Running. Your session is waiting." : "Code, build and test on this iPhone.")
                .font(.system(size: 15)).foregroundStyle(Desk.dim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8).padding(.bottom, 18)
    }

    private var status: some View {
        VStack(spacing: 0) {
            StatusRow(name: "JIT", value: jitReady ? "On" : "Off", color: jitReady ? Desk.good : Desk.bad)
            Divider().padding(.leading, 34)
            StatusRow(name: "Claude Code", value: claude != nil ? "Installed" : "Not installed", color: claude != nil ? Desk.good : Desk.warn)
            Divider().padding(.leading, 34)
            StatusRow(name: "Session", value: session.started ? "Running" : "Not started", color: session.started ? Desk.accent : Desk.faint)
        }
        .deskCard(radius: 16)
        .padding(.bottom, 16)
    }

    /// Only shown while JIT is off, so Claude isn't started without it by mistake.
    private var jitWarning: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("JIT is off", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(Desk.bad)
            Text(JITBootstrap.lastFailure ?? "Turn JIT on before you open Claude. \(jit.automaticDescription)")
                .font(.system(size: 14)).foregroundStyle(Desk.dim).fixedSize(horizontal: false, vertical: true)
            Button("Turn on JIT") { jit.enable() }
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Desk.accentLight)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.bad.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Desk.bad.opacity(0.35), lineWidth: 1))
        .padding(.bottom, 16)
    }

    private func tip(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 15)).foregroundStyle(Desk.accentLight).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(Desk.text)
                Text(detail).font(.system(size: 13)).foregroundStyle(Desk.dim).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var tips: some View {
        VStack(spacing: 0) {
            tip("photo", "Screenshots", "Pick them here or with the photo key in the terminal. They're saved in Projects/Screenshots and added to your message.")
            Divider().padding(.leading, 50)
            tip("paperclip", "Files", "Logs, text, PDFs: pick them here or with the paperclip key. Copied to Projects/Attachments and added to your message.")
            Divider().padding(.leading, 50)
            tip("folder", "Starts in Projects", "Files → GrokActions → Projects")
            Divider().padding(.leading, 50)
            tip("hammer", "Builds on the phone", "Ask Claude to build an app; the IPA lands in Shared.")
            Divider().padding(.leading, 50)
            tip("arrow.uturn.backward", "Leave and come back", "Closing the terminal keeps Claude running. Tap Show Terminal to return.")
        }
        .deskCard(radius: 16)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    header
                    status
                    if !jitReady { jitWarning }
                    if let app = claude {
                        VStack(spacing: 10) {
                            Button {
                                showTerminal = true
                            } label: {
                                Label(session.started ? "Show Terminal" : "Open Claude",
                                      systemImage: session.started ? "terminal" : "play.fill")
                            }
                            .buttonStyle(TabButtonStyle())
                            .disabled(blocked || (!jitReady && !session.started))

                            ScreenshotPicker {
                                Label("Send Screenshots", systemImage: "photo.on.rectangle")
                            } onPicked: {
                                showTerminal = true
                            }
                            .buttonStyle(TabButtonStyle(filled: false))
                            .disabled(!session.started)

                            FilePicker {
                                Label("Send Files", systemImage: "doc")
                            } onPicked: {
                                showTerminal = true
                            }
                            .buttonStyle(TabButtonStyle(filled: false))
                            .disabled(!session.started)

                            Text(blocked ? "Another program already ran this launch. Quit GrokActions and open it again to start Claude."
                                 : session.started ? "Screenshots and files go into your message; type your question, then return."
                                 : "Open Claude first, then send screenshots or files.")
                                .font(.system(size: 13)).foregroundStyle(blocked ? Desk.warn : Desk.faint)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                        }
                        .fullScreenCover(isPresented: $showTerminal) { MacTerminalView(app: app, arguments: arguments) }
                        DeskHeading("Tips")
                        tips
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Claude Code isn't here yet", systemImage: "shippingbox")
                                .font(.system(size: 16, weight: .semibold)).foregroundStyle(Desk.text)
                            Text("Bring it in once through Macs → Mac Apps…, then it opens from this tab.")
                                .font(.system(size: 14)).foregroundStyle(Desk.dim)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(16).deskCard(radius: 16)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12).deskColumn()
            }
            .background(Desk.page)
            .navigationTitle("Claude")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { store.reload() }
        .task {
            while !Task.isCancelled { // JIT can turn on (or be lost) while this tab is open
                jitReady = JITBootstrap.ready
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
}
