import AgentCore
import AppleData
import Foundation
import Observation
import PersonalData

struct ChatItem: Identifiable, Equatable {
    let id = UUID()
    var fromPerson: Bool
    var text: String
    var turn: AgentTurn?
    /// A short system notice (a change confirmed or discarded) rather than an answer.
    var notice: String?
}

/// The UI's view of the runtime. Everything that touches data goes through `KithRuntime`.
@MainActor
@Observable
final class AppModel {
    var settings = KithSettings.load()
    var items: [ChatItem] = []
    var pending: [PendingWrite] = []
    var profiles: [TierProfile] = []
    var specs: [ToolSpec] = []
    var mcpActivity: [Trace] = []
    var busy = false
    /// What the agent is doing, in the language of the message being answered.
    var progress = ""
    /// Opens every answer's details as it appears (set by the screenshot capture in debug builds).
    var expandTraces = false
    /// Scrolls to one step of the open details, by `Trace.anchor` (set by the same capture).
    var revealedStep: String?
    var lastError: String?
    var claudeKeySet = !KithRuntime.claudeKey.isEmpty

    private let runtime = KithRuntime.shared
    private var watching = false

    func start() async {
        await runtime.configure(settings)
        await refresh()
        guard !watching else { return }
        watching = true
        let stream = await runtime.traces.updates()
        Task { [weak self] in
            for await trace in stream {
                guard let self else { return }
                if case .mcp = trace.client { self.mcpActivity.insert(trace, at: 0) }
                await self.refresh()
            }
        }
    }

    func refresh() async {
        pending = await runtime.pendingWrites()
        profiles = await runtime.profiles
        specs = await runtime.specs
    }

    func apply(_ new: KithSettings) async {
        settings = new
        await runtime.configure(new)
        await refresh()
    }

    func setClaudeKey(_ key: String) async {
        Keychain.write(key, for: KithRuntime.claudeKeyAccount)
        claudeKeySet = !key.isEmpty
        await apply(settings)
    }

    func send(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !busy else { return }
        let history = items.suffix(6).map { $0.fromPerson ? ChatMessage.user($0.text) : ChatMessage.assistant($0.text) }
        items.append(ChatItem(fromPerson: true, text: trimmed))
        busy = true
        let spanish = Language.name(of: trimmed) == "Spanish"
        progress = spanish ? "Pensando…" : "Thinking…"
        let (steps, continuation) = AsyncStream<TurnStep>.makeStream()
        let watcher = Task { for await step in steps { progress = step.label(spanish: spanish) } }
        let turn = await runtime.respond(to: trimmed, client: .app, history: Array(history)) { continuation.yield($0) }
        continuation.finish()
        await watcher.value
        items.append(ChatItem(fromPerson: false, text: turn.reply, turn: turn))
        busy = false
        await refresh()
    }

    func confirm(_ write: PendingWrite) async {
        do {
            _ = try await runtime.confirm(write.id)
            items.append(ChatItem(fromPerson: false, text: "Done: \(write.summary)", notice: "checkmark.circle.fill"))
        } catch {
            lastError = "Couldn't apply “\(write.summary)”: \(error)"
        }
        await refresh()
    }

    func reject(_ write: PendingWrite) async {
        try? await runtime.reject(write.id)
        items.append(ChatItem(fromPerson: false, text: "Discarded: \(write.summary)", notice: "xmark.circle"))
        await refresh()
    }

    /// Clears the conversation. Changes waiting for confirmation stay where they are.
    func newConversation() {
        guard !busy else { return }
        items.removeAll()
    }

    func setPrivacy(_ mode: PrivacyMode) async {
        var s = settings
        s.privacy = mode
        await apply(s)
    }

    func requestAppleAccess() async -> EventKitStore.Access {
        let access = await runtime.requestAppleAccess()
        await apply(settings)
        return access
    }

    func profile(_ tier: Tier) -> TierProfile? { profiles.first { $0.tier == tier } }
}

extension Trace {
    func anchor(_ span: Span) -> String { "\(id)-\(span.id)" }
}

extension TurnStep {
    func label(spanish es: Bool) -> String {
        switch self {
        case .thinking(.onDevice): return es ? "Pensando en este dispositivo…" : "Thinking on this device…"
        case .thinking(.localOpen): return es ? "Pensando con el modelo de tu Mac…" : "Thinking with the model on your Mac…"
        case .thinking(.claude): return es ? "Pensando con Claude…" : "Thinking with Claude…"
        case .tool("calendar_list_events"): return es ? "Leyendo tu calendario…" : "Reading your calendar…"
        case .tool("reminders_list"): return es ? "Leyendo tus recordatorios…" : "Reading your reminders…"
        case .tool("contacts_search"): return es ? "Buscando en tus contactos…" : "Searching your contacts…"
        case .tool("calendar_create_event"): return es ? "Preparando el evento y revisando choques…" : "Preparing the event and checking for overlaps…"
        case .tool("reminders_complete"): return es ? "Preparando el cambio…" : "Preparing the change…"
        case .tool: return es ? "Consultando tus datos…" : "Looking at your data…"
        case .answering: return es ? "Preparando la respuesta…" : "Preparing the answer…"
        case .reviewing: return es ? "Revisando la respuesta…" : "Checking the answer…"
        case .correcting: return es ? "Corrigiendo la respuesta…" : "Correcting the answer…"
        }
    }
}

extension Tier {
    var label: String {
        switch self {
        case .onDevice: return "On device"
        case .localOpen: return "Your Mac"
        case .claude: return "Claude"
        }
    }

    var symbol: String {
        switch self {
        case .onDevice: return "apple.intelligence"
        case .localOpen: return "desktopcomputer"
        case .claude: return "cloud"
        }
    }
}

extension Client {
    var label: String {
        switch self {
        case .app: return "Kith"
        case .siri: return "Siri"
        case .mcp(let name): return "\(name) via MCP"
        }
    }
}

enum Format {
    static func cost(_ usd: Double) -> String {
        usd == 0 ? "$0" : (usd < 0.01 ? String(format: "$%.5f", usd) : String(format: "$%.3f", usd))
    }

    static func ms(_ value: Double) -> String {
        value >= 1000 ? String(format: "%.1f s", value / 1000) : "\(Int(value.rounded())) ms"
    }

    /// Models answer in Markdown; render bold, italics and code, and keep the line breaks.
    static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

extension PrivacyMode {
    var title: String {
        switch self {
        case .deviceOnly: return "This device only"
        case .ownHardware: return "My devices"
        case .allowCloud: return "Allow Claude"
        }
    }

    var explanation: String {
        switch self {
        case .deviceOnly: return "Only Apple's on-device model answers. Nothing leaves this device."
        case .ownHardware: return "This device, or the open model on your Mac for harder questions. Nothing leaves your hardware."
        case .allowCloud: return "Claude answers only when nothing local can. What it reads is sanitized first."
        }
    }

    var symbol: String {
        switch self {
        case .deviceOnly: return "lock.shield"
        case .ownHardware: return "macbook.and.iphone"
        case .allowCloud: return "cloud"
        }
    }
}
