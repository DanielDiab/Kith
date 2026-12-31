import AgentCore
import Foundation
import Testing

@testable import PersonalData

@Suite("Titles nobody said")
struct TitleWordsTests {
    @Test(arguments: [
        ("Crea una llamada con Mateo el viernes a las 9", "Cálculo con Mateo", ["Cálculo"]),
        ("Crea una llamada con Mateo el viernes a las 9", "Llamada con Mateo", []),
        ("Agenda reunirme con Laura mañana a las 3", "Reunión con Laura", []),
        ("Agenda reunirme con Laura mañana a las 3", "Reunirse con Laura", []),
        ("Agenda almorzar con Mateo el viernes a la 1", "Almuerzo con Mateo", []),
        ("Agenda el cumple de Laura el sábado a las 8", "Cumpleaños de Laura", []),
        ("Agenda reunión con Mario el martes a las 9", "Reunión con María", ["María"]),
        ("Agenda reunión con Daniel el martes a las 9", "Reunión con Daniela", ["Daniela"]),
        ("Agenda reunión el martes a las 9", "Reunión con Marta", ["Marta"]),
    ] as [(String, String, [String])])
    func findsThem(said: String, title: String, expected: [String]) {
        #expect(TitleWords.unsaid(in: title, said: said) == expected, "\(said)")
    }

    private func call(_ title: String) -> ScriptedBackend.Step {
        .init(call: "calendar_create_event", args: ["title": .string(title), "start": "2026-11-06T09:00:00-05:00"])
    }
    private let said = "Crea una llamada con Mateo el viernes a las 9"

    @Test func aFixedTitleHasNoWarning() async throws {
        let h = try await Harness(backends: [ScriptedBackend(steps: [call("Cálculo con Mateo"), call("Llamada con Mateo")])], privacy: .deviceOnly)
        let turn = await h.agent.respond(to: said)
        #expect(turn.heldWrites.count == 1 && turn.heldWrites.first?.notices.isEmpty == true)
    }

    /// Seen with the real models: the on-device one insisted on "Cálculo", Qwen then got it right,
    /// and the person had two cards for one call.
    @Test func theNextModelsBetterTitleTakesItsPlace() async throws {
        let small = ScriptedBackend(steps: [call("Cálculo con Mateo"), call("Cálculo con Mateo"), .init(answer: "He creado el evento.")])
        let local = ScriptedBackend(tier: .localOpen, modelName: "qwen3:8b", steps: [call("Llamada con Mateo"), .init(answer: "no")])
        let h = try await Harness(backends: [small, local], privacy: .ownHardware)
        let turn = await h.agent.respond(to: said)
        #expect(turn.heldWrites.map(\.summary).count == 1 && turn.heldWrites.first?.notices.isEmpty == true)
        #expect(turn.heldWrites.first?.summary.contains("Llamada con Mateo") == true)
        #expect(await h.agent.pendingWrites().map(\.id) == turn.heldWrites.map(\.id))
        #expect(turn.reply.hasPrefix("Pendiente de tu confirmación en la app: “Llamada con Mateo”"))
    }

    /// Two events at the same hour are two cards, whatever their titles.
    @Test func anotherEventAtThatHourIsNotLost() async throws {
        let steps = [call("Comida con Mateo"), call("Comida con Mateo"), .init(answer: "He creado el evento.")]
        let local = ScriptedBackend(tier: .localOpen, modelName: "qwen3:8b", steps: [call("Llamada con Laura"), .init(answer: "Falta tu confirmación en la app.")])
        let h = try await Harness(backends: [ScriptedBackend(steps: steps), local], privacy: .ownHardware)
        let turn = await h.agent.respond(to: "Agenda almuerzo con Mateo y llamada con Laura el viernes a las 9")
        #expect(turn.heldWrites.compactMap { $0.arguments["title"]?.stringValue } == ["Comida con Mateo", "Llamada con Laura"])
    }

    @Test func anotherWrongTitleIsStillOneCard() async throws {
        let steps = [call("Cálculo con Mateo"), call("Cálculos con Mateo"), .init(answer: "Falta tu confirmación en la app.")]
        let h = try await Harness(backends: [ScriptedBackend(steps: steps)], privacy: .deviceOnly)
        #expect(await h.agent.respond(to: said).heldWrites.map { $0.notices.map(\.text) } == [["Revisa el título: no dijiste 'Cálculos'"]])
    }

    @Test(arguments: [true, false])
    func otherwiseTheCardSaysSoAndNothingIsLost(insists: Bool) async throws {
        let steps = [call("Cálculo con Mateo")] + (insists ? [call("Cálculo con Mateo")] : []) + [.init(answer: "Falta tu confirmación en la app.")]
        let h = try await Harness(backends: [ScriptedBackend(steps: steps)], privacy: .deviceOnly)
        let turn = await h.agent.respond(to: said)
        #expect(turn.outcome == .awaitingConfirmation)
        #expect(turn.heldWrites.map { $0.notices.map(\.text) } == [["Revisa el título: no dijiste 'Cálculo'"]])
        // Some people read the answer and not the card.
        #expect(turn.reply == "Falta tu confirmación en la app.\n\nRevisa el título: no dijiste 'Cálculo'")
    }

    /// Said once: not when the model or the code already did, and not when the title is right.
    @Test(arguments: [
        ("Cálculo con Mateo", "Falta tu confirmación en la app. Revisa el título: no dijiste 'Cálculo'", 1),
        ("Cálculo con Mateo", "Cálculo con Mateo, el viernes a las 9.", 1), ("Llamada con Mateo", "Falta tu confirmación en la app.", 0),
    ])
    func theReplySaysItOnce(title: String, answer: String, times: Int) async throws {
        let h = try await Harness(backends: [ScriptedBackend(steps: [call(title), call(title), .init(answer: answer)])], privacy: .deviceOnly)
        let turn = await h.agent.respond(to: said)
        #expect(turn.outcome == .awaitingConfirmation)
        #expect(turn.reply.components(separatedBy: "Revisa el título").count - 1 == times, "\(turn.reply)")
    }
}
