import Foundation
import Testing

@testable import AgentCore
@testable import PersonalData

private let project = "Proyecto de grado: revisión con Camila Herrera"

/// What the app says about an answer: how many of the model's facts were checked, and which part the
/// code wrote.
@Suite("What was checked, and who wrote it")
struct AnswerReviewTests {
    private func review(_ replies: [String], ask: String, reading: JSONValue? = [:]) async throws -> AnswerReview {
        let model = ScriptedBackend(attempts: replies.enumerated().map { i, reply in
            (i == 0 ? reading.map { [.init(call: "calendar_list_events", args: $0)] } ?? [] : []) + [.init(answer: reply)]
        })
        let h = try await Harness(backends: [model], privacy: .deviceOnly)
        return await h.agent.respond(to: ask).trace.review
    }

    private let organize = "Organiza mi semana y dime si hay conflictos"

    @Test func onlyTheModel() async throws {
        let review = try await review(["El odontólogo es a las 10:00."], ask: "¿A qué hora es el odontólogo?")
        #expect(review.labels.map(\.text) == ["Checked 1 fact against your data"])
        #expect(try await self.review(["Sí, tienes al odontólogo."], ask: "¿Tengo cita con el odontólogo?").labels.map(\.text) == ["Nothing to check"])
    }

    /// It said "Nothing to check" over an answer with times and names.
    @Test func eventsAddedByTheCode() async throws {
        let review = try await review(["\(project), a las 14:00, se cruza con la Entrevista técnica, a las 15:00."], ask: organize)
        #expect(review.labels.map(\.text) == ["Checked 3 facts from the model", "Added by the code: 4 events"], "\(review)")
    }

    /// Only what is left of the model's answer counts.
    @Test func overlapsAddedByTheCode() async throws {
        let review = try await review(["El jueves tienes Gimnasio a las 06:30. No hay conflictos."], ask: organize)
        #expect(review.labels.map(\.text) == ["Checked 1 fact from the model", "Added by the code: 1 overlap, 3 events"], "\(review)")
        let none = try await self.review(["No hay conflictos."], ask: "¿Hay conflictos hoy?", reading: today)
        #expect(none.labels.map(\.text) == ["All written by the code: 1 overlap"], "\(none)")
    }

    @Test func aListWrittenByTheCode() async throws {
        let review = try await review(["Hoy tienes dos eventos."], ask: "¿Qué tengo hoy?", reading: today)
        #expect(review.checked == nil && review.labels.map(\.text) == ["All written by the code: 3 events, 1 overlap"], "\(review)")
        let free = try await self.review(["Tienes 9 reuniones."], ask: "¿Qué tengo el domingo?", reading: nil)
        #expect(free.labels.map(\.text) == ["All written by the code: no events"], "\(free)")
    }

    @Test func aHeldEvent() async throws {
        let model = ScriptedBackend(steps: [.init(call: "calendar_create_event", args: ["title": "Almuerzo con Mateo", "start": "2026-11-06T13:00:00-05:00"]), .init(answer: "ok")])
        let h = try await Harness(backends: [model], privacy: .deviceOnly)
        let review = await h.agent.respond(to: "Agenda almuerzo con Mateo el viernes a la 1").trace.review
        #expect(review.labels.map(\.text) == ["Written from the event, not by a model"])
    }

    /// The notes under an answer have numbers too, and they are the code's.
    @Test func whatDidNotFitIsTheCodesNote() async throws {
        let store = InMemoryStore(events: SyntheticData.fullWeek)
        let registry = ToolRegistry(PersonalTools.all(store: store, format: LocalFormat(timeZone: SyntheticData.timeZone), now: { SyntheticData.now }))
        let model = ScriptedBackend(steps: [.init(call: "calendar_list_events"), .init(answer: "Clase: Bases de Datos 1, a las 09:00.")])
        let agent = Agent(
            config: AgentConfig(timeZone: SyntheticData.timeZone, privacy: .deviceOnly),
            router: Router(profiles: [TierProfile(tier: .onDevice, model: "scripted", contextTokens: 4_096)]), backends: [model], registry: registry,
            policy: .allowAll(registry.specs), pending: PendingWriteStore(now: { SyntheticData.now }), now: { SyntheticData.now })
        let turn = await agent.respond(to: "¿Cuál es mi primera clase de la semana?")
        #expect(turn.reply.contains("No cupieron"))
        #expect(turn.trace.review.labels.map(\.text) == ["Checked 1 fact from the model", "Added by the code: 1 note"], "\(turn.trace.review)")
    }

    /// The details said "No dates, times, names or figures to check" for all of these.
    @Test(arguments: [
        ("Organiza mi semana y dime si hay conflictos", "\(project) se cruza con la Entrevista técnica el miércoles 4 de noviembre.",
         "The code added 4 events to the model's answer, which has 2 facts checked against your data."),
        ("¿Qué tengo hoy?", "Hoy tienes dos eventos.", "The code wrote all of this answer from your data: 3 events and 1 overlap. Nothing in it comes from a model."),
    ])
    func theDetailsSayIt(ask: String, reply: String, expected: String) async throws {
        let model = ScriptedBackend(attempts: [[.init(call: "calendar_list_events", args: ask.contains("hoy") ? today : [:]), .init(answer: reply)], [.init(answer: reply)]])
        let h = try await Harness(backends: [model], privacy: .deviceOnly)
        let spans = await h.agent.respond(to: ask).trace.spans.filter { $0.kind == .outputGuard && $0.status == .ok }
        #expect(spans.first?.codeExplanation == nil && spans.last?.codeExplanation == expected, "\(spans.map(\.detail))")
    }
}
