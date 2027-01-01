import Foundation
import Testing

@testable import AgentCore
@testable import PersonalData

/// A model that never ends. Asked "Agenda reunirme con Laura mañana a las 3", Apple's on-device
/// model wrote "¿" until its context was full: 166 to 292 s with nothing on screen.
private actor EndlessBackend: LanguageBackend {
    nonisolated let tier = Tier.onDevice
    nonisolated let modelName = "apple-on-device"
    nonisolated let limits: CallLimits?
    /// What it writes over and over. Empty for one that says nothing.
    private let piece: String
    private(set) var written = ""
    private let first: [ToolCall]
    /// What it still asks for once it was cancelled, as a session that hasn't stopped yet would.
    private let late: ToolCall?
    private(set) var wasCancelled = false
    private(set) var lateResult: JSONValue?
    private(set) var ended = false
    private var released = false

    /// Each test leaves only the limit it is about within reach, so a busy machine can't trip another.
    init(first: [ToolCall] = [], late: ToolCall? = nil, writes piece: String = "", total: Duration = .seconds(600), silence: Duration = .seconds(600)) {
        self.piece = piece
        limits = CallLimits(total: total, silence: silence)
        self.first = first
        self.late = late
    }

    func respond(to request: ModelRequest, tools: ToolGate) async throws -> ModelReply {
        let attempt = await tools.attempt
        for call in first { _ = await tools.execute(call, attempt: attempt) }
        while !Task.isCancelled {
            if !piece.isEmpty {
                written += piece
                await request.watch?.wrote(written)
            }
            try? await Task.sleep(for: .milliseconds(piece.isEmpty ? 5 : 1))
        }
        wasCancelled = true
        // It doesn't stop when told: it goes on until the test lets it end, and asks for a tool first.
        // Two minutes at most: an agent that waits for it has to fail the test, not block CI.
        let giveUp = ContinuousClock.now + .seconds(120)
        while !released, ContinuousClock.now < giveUp { try? await Task { try await Task.sleep(for: .milliseconds(5)) }.value }
        if let late { lateResult = await tools.execute(late, attempt: attempt) }
        ended = true
        return ModelReply(text: "¿¿¿¿¿¿¿¿", usage: .zero)
    }

    /// Lets it end, and gives what the gate answered to its late call.
    func release() async -> JSONValue? {
        released = true
        while !ended { try? await Task.sleep(for: .milliseconds(5)) }
        return lateResult
    }
}

@Suite("A model that never ends")
struct CallWatchTests {
    private let ask = "Agenda reunirme con Laura mañana a las 3"
    private func event(_ title: String) -> JSONValue { ["title": .string(title), "start": "2026-11-05T15:00:00-05:00"] }
    private func create(_ title: String) -> ToolCall { ToolCall(id: "c1", name: "calendar_create_event", arguments: event(title)) }
    private func local(_ title: String = "Reunión con Laura") -> ScriptedBackend {
        ScriptedBackend(tier: .localOpen, modelName: "qwen3:8b", steps: [.init(call: "calendar_create_event", args: event(title)), .init(answer: "Falta tu confirmación en la app.")])
    }

    /// A loop, a repeated piece and a model that says nothing: each one is cut for its own reason.
    @Test(arguments: [
        ("¿", "repeating"), ("No encuentro ese evento en tu calendario. ", "repeating"), ("", "silent"),
    ])
    func isCancelledAndTheNextModelAnswers(piece: String, reason: String) async throws {
        let endless = piece.isEmpty ? EndlessBackend(silence: .milliseconds(150)) : EndlessBackend(writes: piece)
        let h = try await Harness(backends: [endless, local()], privacy: .ownHardware)
        let turn = await h.agent.respond(to: ask)
        // The person has the answer and the model still hasn't stopped: nobody waited for it. Not
        // measured in seconds, because a busy CI machine can take 30 to run anything.
        #expect(await !endless.ended)
        #expect(turn.outcome == .awaitingConfirmation && turn.heldWrites.count == 1)
        #expect(turn.trace.spans.contains { $0.kind == .model && $0.status == .failed && $0.detail["error"] == reason })
        #expect(piece.isEmpty || !turn.reply.contains(piece))
        _ = await endless.release()
        #expect(await endless.wasCancelled)
    }

    /// Writes something new all the time and never ends: the total limit is for this one.
    @Test func theTotalLimitIsTheLastResort() async throws {
        let watch = CallWatch(CallLimits(total: .milliseconds(200), silence: .seconds(600)))
        await #expect(throws: BackendError.timedOut) {
            try await CallWatch.run(watch) { () async throws -> Int in
                for n in 0... {
                    await watch.wrote((0...n).map { "\($0)" }.joined(separator: " "))
                    try await Task.sleep(for: .milliseconds(5))
                }
                return 0
            }
        }
    }

    // MARK: - What isn't a loop

    /// The real answer to "¿Qué tengo esta semana?" with 40 events, and the other shapes a good
    /// answer has that look alike line after line.
    static let long: [String] = {
        let kinds = ["Clase de Bases de Datos", "Seguimiento del proyecto", "Asesoría de tesis", "Almuerzo del equipo", "Laboratorio de Redes", "Ensayo de la presentación"]
        let week = (1...7).map { d in "- **\(d + 3) nov 2026**: " + kinds.map { "\($0) \(d)" }.joined(separator: ", ") + "." }.joined(separator: "\n")
        let everyDay = (4...30).map { "- \($0) nov 2026, 06:30–07:45: Gimnasio" }.joined(separator: "\n")
        let table = "| Día | Evento |\n|" + String(repeating: "---|", count: 20) + "\n" + (1...20).map { "| \($0) | Gimnasio |" }.joined(separator: "\n")
        let same = String(repeating: "- Tomar agua\n", count: 8) + "\n" + String(repeating: "-", count: 80) + "\n" + String(repeating: "\n", count: 5) + "Eso es todo."
        return ["Tienes muchas actividades esta semana:\n\n" + week + "\n\nHay más eventos que no se incluyen aquí.", everyDay, table, same]
    }()

    @Test(arguments: long)
    func aLongListIsNotALoop(answer: String) async throws {
        for n in stride(from: 1, through: answer.count, by: 7) { #expect(!Repetition.isStuck(String(answer.prefix(n))), "\(answer.prefix(n).suffix(60))") }
        let watch = CallWatch(CallLimits(total: .seconds(600), silence: .seconds(600)))
        let whole = try await CallWatch.run(watch) {
            for n in stride(from: 1, through: answer.count, by: 9) { await watch.wrote(String(answer.prefix(n))) }
            return answer
        }
        #expect(whole == answer)
    }

    @Test(arguments: [("¿", 60), (" ", 60), ("¿?", 60), ("jaja ", 240), ("No hay nada más. ", 240), ("- Clase: Bases de Datos 1 (09:00–10:30)\n", 240)])
    func aLoopIsSeenSoon(piece: String, within: Int) {
        let start = "Hoy tienes tres eventos: "
        let first = (1...200).first { Repetition.isStuck(start + String(repeating: piece, count: $0)) }
        #expect(first.map { $0 * piece.count < within + piece.count + 1 } == true, "\(first ?? 0) times")
    }

    /// A big result takes long to read, and a tool can be slow: neither is a quiet model.
    @Test func readingAndToolsAreNotSilence() async throws {
        let watch = CallWatch(CallLimits(total: .seconds(600), silence: .milliseconds(50), readingPerToken: .seconds(1)), reading: 600)
        let done = try await CallWatch.run(watch) {
            try await Task.sleep(for: .milliseconds(200))
            await watch.toolStarted()
            try await Task.sleep(for: .milliseconds(200))
            await watch.toolEnded(reading: 600)
            try await Task.sleep(for: .milliseconds(200))
            return true
        }
        #expect(done)
    }

    /// The event is on the card already: the code announces it and no other model proposes it again.
    @Test(arguments: ["Agenda reunirme con Laura mañana a las 3", "Agenda reunirme con Laura mañana a las 3 y dime qué más tengo ese día"])
    func aHeldEventIsAnnouncedByTheCode(message: String) async throws {
        let qwen = local("Reunirse con Laura")
        let endless = EndlessBackend(first: [create("Reunión con Laura")], writes: "¿")
        let h = try await Harness(backends: [endless, qwen], privacy: .ownHardware)
        let turn = await h.agent.respond(to: message)
        _ = await endless.release()
        #expect(turn.outcome == .awaitingConfirmation)
        #expect(turn.reply.hasPrefix("Pendiente de tu confirmación en la app: “Reunión con Laura”"))
        #expect(await h.agent.pendingWrites().count == 1)
        #expect(await qwen.requestCount() == 0)
    }

    /// Sent back for its title and never fixed: it still reaches the card, with its warning.
    @Test func aTitleSentBackIsNotLost() async throws {
        let endless = EndlessBackend(first: [create("Cálculo con Laura")], writes: "¿")
        let h = try await Harness(backends: [endless, local()], privacy: .ownHardware)
        let turn = await h.agent.respond(to: ask)
        _ = await endless.release()
        #expect(turn.heldWrites.count == 1 && turn.reply.contains("Revisa el título: no dijiste 'Cálculo'"))
    }

    @Test func whatItAsksForAfterTheCutIsRefused() async throws {
        let endless = EndlessBackend(late: create("Reunirse con Laura"), writes: "¿")
        let h = try await Harness(backends: [endless, local()], privacy: .ownHardware)
        let turn = await h.agent.respond(to: ask)
        #expect(await endless.release()?["error"] != nil)
        #expect(turn.heldWrites.count == 1)
        #expect(await h.agent.pendingWrites().compactMap { $0.arguments["title"]?.stringValue } == ["Reunión con Laura"])
        #expect(await h.store.writeLog.isEmpty)
    }

    @Test func withNoOtherModelThePersonGetsAnAnswer() async throws {
        let endless = EndlessBackend(writes: "¿")
        let h = try await Harness(backends: [endless], privacy: .deviceOnly)
        let turn = await h.agent.respond(to: "¿Qué tengo hoy?")
        #expect(turn.outcome == .answered && turn.reply.contains("mié 4 nov 2026:\n- Odontólogo, 10:00–10:45"), "\(turn.reply)")
        _ = await endless.release()
    }

    @Test func aFastModelIsNotTouched() async throws {
        let limits = CallLimits(total: .seconds(600), silence: .seconds(600))
        #expect(try await CallWatch.run(CallWatch(limits)) { 7 } == 7)
        #expect(try await CallWatch.run(nil) { 7 } == 7)
        await #expect(throws: BackendError.contextExceeded) {
            try await CallWatch.run(CallWatch(limits)) { () async throws -> Int in throw BackendError.contextExceeded }
        }
    }
}
