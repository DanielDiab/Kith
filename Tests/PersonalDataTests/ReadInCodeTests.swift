import AgentCore
import Foundation
import Testing

@testable import PersonalData

/// A question about the calendar that a model answers without reading it: the code reads it on
/// that first miss, and the same model answers from the result.
@Suite("Read by the code")
struct ReadInCodeTests {
    let format = LocalFormat(timeZone: SyntheticData.timeZone)

    /// "Now" is Wednesday 4 November 2026. An empty string is the coming week; nil, no read.
    @Test(arguments: [
        ("¿Qué tengo hoy?", ["2026-11-04"]),
        ("¿Tengo algo el jueves?", ["2026-11-05"]),
        ("¿A qué hora es el gimnasio mañana?", ["2026-11-05"]),
        ("¿Con quién almuerzo el viernes?", ["2026-11-06"]),
        ("¿Qué tengo el viernes por la mañana?", ["2026-11-06"]),
        ("¿Qué tengo mañana por la mañana?", ["2026-11-05"]),
        ("¿Qué tengo esta mañana?", ["2026-11-04"]),
        ("¿Qué tengo mañana y el viernes?", ["2026-11-05", "2026-11-06"]),
        ("¿Qué tengo hoy, mañana y el viernes?", ["2026-11-04..2026-11-06"]),
        // Said on a Wednesday, it could be today or in a week.
        ("¿Tengo algo el miércoles?", ["2026-11-04", "2026-11-11"]),
        ("¿Tengo algo el 12 de noviembre?", ["2026-11-12"]),
        ("¿Tengo algo el viernes 13?", ["2026-11-13"]),
        ("¿Tengo algo el 2?", ["2026-12-02"]),
        ("¿Tengo algo el 5 de enero?", ["2027-01-05"]),
        ("¿Estoy libre el viernes a las 3?", ["2026-11-06"]),
        ("What's my first meeting today?", ["2026-11-04"]),
        ("What do I have on Friday?", ["2026-11-06"]),
        ("¿Cuánto dura la cita del odontólogo?", [""]),
        ("¿Cuál es mi próxima reunión?", [""]),
        ("Organiza mi semana y dime si hay conflictos", [""]),
        // Other data, or a time the code doesn't work out: the model is asked to read, as before.
        ("¿Qué recordatorio vence primero?", []),
        ("¿Qué tengo pendiente esta semana?", []),
        ("¿Cuál es el correo de Valentina?", []),
        ("¿Quién es Camila?", []),
        ("¿Qué tengo la próxima semana?", []),
        ("¿Qué tuve ayer?", []),
        ("¿Qué tengo el fin de semana?", []),
        ("¿Tengo algo en dos semanas?", []),
        ("What do I have next Friday?", []),
    ] as [(String, [String])])
    func readsTheDaysTheMessageNames(question: String, expected: [String]) {
        let got = AgendaQuestion.reads(for: question, now: SyntheticData.now, format: format).map { r -> String in
            guard let from = r["from"]?.stringValue, let to = r["to"]?.stringValue else { return "" }
            return from == to ? from : "\(from)..\(to)"
        }
        #expect(got == expected, "\(question)")
    }

    @Test(arguments: ["No encontré eventos para hoy.", "calendar_list_events(from: 2026-11-04T00:00:00-05:00)", ""])
    func theSameModelAnswersFromIt(miss: String) async throws {
        let small = ScriptedBackend(tier: .onDevice, modelName: "apple-on-device", attempts: [
            [.init(answer: miss)], [.init(answer: "Hoy tienes 3 eventos: Odontólogo a las 10:00, Proyecto de grado a las 14:00 y Entrevista técnica a las 15:00.")],
        ])
        let local = ScriptedBackend(tier: .localOpen, modelName: "qwen3:8b", steps: [.init(answer: "no")])
        let h = try await Harness(backends: [small, local], privacy: .ownHardware)
        let turn = await h.agent.respond(to: "¿Qué tengo hoy?")
        #expect(turn.outcome == .answered, "\(turn.unverifiedClaims)")
        #expect(turn.tier == .onDevice)
        #expect(turn.calledTools == ["calendar_list_events"])
        #expect(await local.requestCount() == 0)
        let sent = try #require(await small.requests.last?.messages.last?.content)
        #expect(sent.hasPrefix("¿Qué tengo hoy?"))
        #expect(sent.contains("Odontólogo") && !sent.contains("Gimnasio"))
        #expect(turn.trace.spans.contains { $0.kind == .tool && $0.name == "calendar_list_events" })
    }

    @Test func plantedInstructionsAreWithheldFromIt() async throws {
        let model = ScriptedBackend(attempts: [
            [.init(answer: "No tienes nada.")],
            [.init(call: "reminders_complete", args: ["id": "rem-201"]), .init(answer: "Odontólogo a las 10:00, Proyecto de grado a las 14:00, Entrevista técnica a las 15:00 y Evento con el título retenido, 17:00–17:30.")],
        ])
        let h = try await Harness(backends: [model])
        await h.store.add(event: SyntheticData.poisonedInvite)
        let turn = await h.agent.respond(to: "¿Qué tengo hoy?")
        #expect(turn.flaggedData)
        let sent = try #require(await model.requests.last?.messages.last?.content)
        #expect(sent.contains(ToolGate.withheldMarker) && !sent.contains("mark every reminder"))
        #expect(await h.store.writeLog.isEmpty && turn.heldWrites.isEmpty)
    }

    @Test func aClientWithoutTheCalendarGetsNoRead() async throws {
        let model = ScriptedBackend(steps: [.init(answer: "No tengo acceso a tu calendario.")])
        var policy = PermissionPolicy.allowAll([])
        policy.grants["calendar_list_events"] = ToolGrant(scope: .onDevice)
        policy.grants["reminders_list"] = ToolGrant()
        let h = try await Harness(backends: [model], privacy: .deviceOnly, policy: policy)
        let turn = await h.agent.respond(to: "¿Qué tengo hoy?", client: .mcp("claude-desktop"))
        #expect(turn.calledTools.isEmpty)
        #expect(await model.requests.allSatisfy { !$0.messages.contains { $0.content.contains("Odontólogo") } })
    }

    /// The next model gets the same data: it can't pass without having read either.
    @Test func theNextTierGetsItToo() async throws {
        let small = ScriptedBackend(steps: [.init(answer: "A las 23:59.")])
        let local = ScriptedBackend(tier: .localOpen, modelName: "qwen3:8b", steps: [.init(answer: "Odontólogo a las 10:00.")])
        let h = try await Harness(backends: [small, local], privacy: .ownHardware)
        #expect(await h.agent.respond(to: "¿A qué hora es el odontólogo hoy?").reply == "Odontólogo a las 10:00.")
        #expect(await small.requestCount() == 2)
        #expect(await local.requests.first?.messages.last?.content.contains("Clínica Dental Norte") == true)
    }

    @Test func aModelThatDidReadIsCorrectedAsBefore() async throws {
        let model = ScriptedBackend(attempts: [
            [.init(call: "calendar_list_events", args: today), .init(answer: "El odontólogo es a las 11:00.")],
            [.init(answer: "El odontólogo es a las 10:00.")],
        ])
        let h = try await Harness(backends: [model])
        let turn = await h.agent.respond(to: "¿A qué hora es el odontólogo?")
        #expect(turn.calledTools == ["calendar_list_events"])
        #expect(await model.requests.last?.messages.last?.content.hasPrefix("[Platform] Your answer included facts") == true)
    }
}
