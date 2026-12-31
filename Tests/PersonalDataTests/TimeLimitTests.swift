import Foundation
import Testing

@testable import AgentCore
@testable import PersonalData

/// A model that never ends. Asked "Agenda reunirme con Laura mañana a las 3", Apple's on-device
/// model wrote "¿" until its context was full: 166 to 292 s with nothing on screen.
private actor EndlessBackend: LanguageBackend {
    nonisolated let tier = Tier.onDevice
    nonisolated let modelName = "apple-on-device"
    nonisolated let timeLimit: Duration?
    private let first: [ToolCall]
    /// What it still asks for once it was cancelled, as a session that hasn't stopped yet would.
    private let late: ToolCall?
    private(set) var wasCancelled = false
    private(set) var lateResult: JSONValue?
    private(set) var ended = false
    private var released = false

    init(first: [ToolCall] = [], late: ToolCall? = nil) {
        self.first = first
        // Time to get its calls in first, also on a busy machine.
        timeLimit = first.isEmpty ? .milliseconds(150) : .seconds(1)
        self.late = late
    }

    func respond(to request: ModelRequest, tools: ToolGate) async throws -> ModelReply {
        let attempt = await tools.attempt
        for call in first { _ = await tools.execute(call, attempt: attempt) }
        while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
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
struct TimeLimitTests {
    private let ask = "Agenda reunirme con Laura mañana a las 3"
    private func event(_ title: String) -> JSONValue { ["title": .string(title), "start": "2026-11-05T15:00:00-05:00"] }
    private func create(_ title: String) -> ToolCall { ToolCall(id: "c1", name: "calendar_create_event", arguments: event(title)) }
    private func local(_ title: String = "Reunión con Laura") -> ScriptedBackend {
        ScriptedBackend(tier: .localOpen, modelName: "qwen3:8b", steps: [.init(call: "calendar_create_event", args: event(title)), .init(answer: "Falta tu confirmación en la app.")])
    }

    @Test func isCancelledAndTheNextModelAnswers() async throws {
        let endless = EndlessBackend()
        let h = try await Harness(backends: [endless, local()], privacy: .ownHardware)
        let turn = await h.agent.respond(to: ask)
        // The person has the answer and the model still hasn't stopped: nobody waited for it. Not
        // measured in seconds, because a busy CI machine can take 30 to run anything.
        #expect(await !endless.ended)
        #expect(turn.outcome == .awaitingConfirmation && turn.heldWrites.count == 1)
        #expect(turn.trace.spans.contains { $0.kind == .model && $0.status == .failed && $0.detail["error"] == "timedOut" })
        _ = await endless.release()
        #expect(await endless.wasCancelled)
    }

    /// The event is on the card already: the code announces it and no other model proposes it again.
    @Test(arguments: ["Agenda reunirme con Laura mañana a las 3", "Agenda reunirme con Laura mañana a las 3 y dime qué más tengo ese día"])
    func aHeldEventIsAnnouncedByTheCode(message: String) async throws {
        let qwen = local("Reunirse con Laura")
        let endless = EndlessBackend(first: [create("Reunión con Laura")])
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
        let endless = EndlessBackend(first: [create("Cálculo con Laura")])
        let h = try await Harness(backends: [endless, local()], privacy: .ownHardware)
        let turn = await h.agent.respond(to: ask)
        _ = await endless.release()
        #expect(turn.heldWrites.count == 1 && turn.reply.contains("Revisa el título: no dijiste 'Cálculo'"))
    }

    @Test func whatItAsksForAfterTheCutIsRefused() async throws {
        let endless = EndlessBackend(late: create("Reunirse con Laura"))
        let h = try await Harness(backends: [endless, local()], privacy: .ownHardware)
        let turn = await h.agent.respond(to: ask)
        #expect(await endless.release()?["error"] != nil)
        #expect(turn.heldWrites.count == 1)
        #expect(await h.agent.pendingWrites().compactMap { $0.arguments["title"]?.stringValue } == ["Reunión con Laura"])
        #expect(await h.store.writeLog.isEmpty)
    }

    @Test func withNoOtherModelThePersonGetsAnAnswer() async throws {
        let endless = EndlessBackend()
        let h = try await Harness(backends: [endless], privacy: .deviceOnly)
        #expect(await h.agent.respond(to: "¿Qué tengo hoy?").outcome == .failedSafe)
        _ = await endless.release()
    }

    @Test func aFastModelIsNotTouched() async throws {
        #expect(try await TimeLimit.run(.seconds(600)) { 7 } == 7)
        #expect(try await TimeLimit.run(nil) { 7 } == 7)
        await #expect(throws: BackendError.contextExceeded) { try await TimeLimit.run(.seconds(600)) { () async throws -> Int in throw BackendError.contextExceeded } }
    }
}
