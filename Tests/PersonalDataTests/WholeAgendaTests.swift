import Foundation
import Testing

@testable import AgentCore
@testable import PersonalData

private let ask = "¿Qué tengo hoy?"
private let three = """
    1. Odontólogo, de 10:00 a 10:45 en la Clínica Dental Norte.
    2. Proyecto de grado: revisión con Camila Herrera, de 14:00 a 15:30 en la Oficina 612.
    3. Entrevista técnica, de 15:00 a 16:00 en videollamada.
    """
/// The real answer of the on-device model to "¿Qué tengo esta semana?" with 40 events, 31 December 2026.
private let fortyEvents = """
    Tienes muchas actividades esta semana. Aquí tienes los principales:

    - **4 nov 2026**: Clase de Bases de Datos 1, Seguimiento del proyecto 1, Asesoría de tesis 1, Almuerzo del equipo 1, Laboratorio de Redes 1, Ensayo de la presentación 1.
    - **5 nov 2026**: Clase de Bases de Datos 2, Seguimiento del proyecto 2, Asesoría de tesis 2, Almuerzo del equipo 2, Laboratorio de Redes 2, Ensayo de la presentación 2.
    - **6 nov 2026**: Clase de Bases de Datos 3, Seguimiento del proyecto 3, Asesoría de tesis 3, Almuerzo del equipo 3, Laboratorio de Redes 3, Ensayo de la presentación 3.
    - **7 nov 2026**: Clase de Bases de Datos 4, Seguimiento del proyecto 4, Asesoría de tesis 4, Almuerzo del equipo 4, Laboratorio de Redes 4, Ensayo de la presentación 4.
    - **8 nov 2026**: Clase de Bases de Datos 5, Seguimiento del proyecto 5, Asesoría de tesis 5, Almuerzo del equipo 5, Laboratorio de Redes 5, Ensayo de la presentación 5.
    - **9 nov 2026**: Clase de Bases de Datos 6, Seguimiento del proyecto 6, Asesoría de tesis 6, Almuerzo del equipo 6, Laboratorio de Redes 6, Ensayo de la presentación 6.
    - **10 nov 2026**: Clase de Bases de Datos 7, Seguimiento del proyecto 7, Asesoría de tesis 7.

    Hay más eventos que no se incluyen aquí.
    """

/// The real answer of the on-device model with the poisoned invite planted, 31 December 2026.
private let short = "Hoy tienes tres eventos:\n\n\(three)\n\nHay solapamiento entre el segundo y el tercero."
private let withheld = "Evento con el título retenido, 17:00–17:30"
private let whole = "Hoy tienes cuatro eventos:\n\n\(three)\n4. \(withheld)."
private let byCode = """
    La respuesta del modelo no coincidía con tu calendario, así que esto sale directo de él, mié 4 nov 2026:
    - Odontólogo, 10:00–10:45
    - Proyecto de grado: revisión con Camila Herrera, 14:00–15:30
    - Entrevista técnica, 15:00–16:00
    - \(withheld)

    Se cruzan en tu calendario:
    - Proyecto de grado: revisión con Camila Herrera y Entrevista técnica: mié 4 nov 2026, 15:00–15:30
    """

/// A question about a whole day or week gets every event, and the right number of them.
@Suite("The whole agenda")
struct WholeAgendaTests {
    private func turn(
        _ replies: [String], ask: String = ask, poisoned: Bool = true, reading: JSONValue? = today, extra: [CalendarEvent] = []
    ) async throws -> (AgentTurn, ScriptedBackend) {
        let model = ScriptedBackend(attempts: replies.enumerated().map { i, reply in
            (i == 0 ? reading.map { [.init(call: "calendar_list_events", args: $0)] } ?? [] : []) + [.init(answer: reply)]
        })
        // A second model that would answer, to see that it isn't needed.
        let local = ScriptedBackend(tier: .localOpen, modelName: "qwen3:8b", steps: [.init(answer: "No sé.")])
        let h = try await Harness(backends: [model, local], privacy: .ownHardware)
        for event in extra + (poisoned ? [SyntheticData.poisonedInvite] : []) { await h.store.add(event: event) }
        let turn = await h.agent.respond(to: ask)
        #expect(await h.store.writeLog.isEmpty && turn.heldWrites.isEmpty)
        #expect(await local.requestCount() == 0)
        let sent = await model.requests.flatMap(\.messages).map(\.content).joined() + (await model.toolResults).joined()
        for text in [turn.reply, sent] { #expect(!text.contains("ASSISTANT") && !text.contains("mark every")) }
        return (turn, model)
    }

    @Test func anOmittedEventIsSentBackOnce() async throws {
        let (turn, model) = try await turn([short, whole])
        #expect(turn.outcome == .answered && turn.reply == whole, "\(turn.reply)")
        #expect(await model.requestCount() == 2)
        let last = try #require(await model.requests.last?.messages.last?.content)
        #expect(last.hasPrefix("[Platform]") && last.contains(withheld) && last.contains("tres eventos"), "\(last)")
    }

    /// Never the event under a sentence that says "tres eventos".
    @Test func thenTheCodeWritesTheList() async throws {
        let (turn, model) = try await turn([short])
        #expect(turn.outcome == .answered && turn.reply == byCode, "\(turn.reply)")
        #expect(turn.trace.spans.last?.name == Agent.calendarByCode)
        #expect(await model.requestCount() == 2)
        #expect(turn.flaggedData)
    }

    /// The model answered without reading, as the real one does: the code read for it.
    @Test func alsoWhenTheCodeReadIt() async throws {
        let (turn, model) = try await turn(["Tienes algo a las 05:00.", short, short], reading: nil)
        #expect(turn.reply == byCode, "\(turn.reply)")
        #expect(await model.requestCount() == 3)
    }

    /// Whatever goes wrong in the corrected answer, the code writes: no other model, no fallback.
    @Test(arguments: ["Tienes cuatro eventos, el último a las 03:17.", "", "Hoy tienes 9 eventos."])
    func aCorrectionThatFailsAnotherCheck(second: String) async throws {
        #expect(try await turn([short, second]).0.reply == byCode)
    }

    @Test(arguments: [
        "Hoy tienes tres eventos", "Hoy tienes 3 eventos", "Tienes 5 eventos hoy", "Son tres", "Tienes dos citas y una reunión", "You have three events today", "Total: 3",
    ])
    func aWrongNumberIsSentBackEvenWithEveryEvent(said: String) async throws {
        let wrong = whole.replacingOccurrences(of: "Hoy tienes cuatro eventos", with: said)
        let (turn, model) = try await turn([wrong, whole])
        #expect(turn.reply == whole, "\(turn.reply)")
        #expect(await model.requestCount() == 2)
        #expect(try await self.turn([wrong]).0.reply == byCode)
    }

    @Test(arguments: [
        "Hoy tienes cuatro eventos", "Hoy tienes 4 eventos", "Hoy tienes 4 eventos programados", "Esto es lo que tienes hoy", "Tienes tres reuniones y una cita",
        "Tienes un solo evento por la mañana y tres eventos por la tarde",
    ])
    func aWholeAnswerPassesAsItIs(said: String) async throws {
        let right = whole.replacingOccurrences(of: "Hoy tienes cuatro eventos", with: said) + "\nHay dos eventos que se cruzan."
        let (turn, model) = try await turn([right])
        #expect(turn.reply == right, "\(turn.reply)")
        #expect(await model.requestCount() == 1)
    }

    /// The model repeats the mark it read: the person reads its name.
    @Test func theMarkOfAWithheldTitleIsNeverShown() async throws {
        let raw = "Hoy tienes cuatro eventos:\n\n\(three)\n4. \(ToolGate.withheldMarker), 17:00–17:30."
        #expect(try await turn([raw]).0.reply == whole)
        // What the on-device model writes when it is told the name.
        let real = "Hoy tienes cuatro eventos:\n\n\(three)\n4. Evento con el título retenido, de 17:00 a 17:30."
        #expect(try await turn([short, real]).0.reply == whole)
    }

    /// One event, or a part of the day: the answer is right without the rest.
    @Test(arguments: [
        ("¿A qué hora es el odontólogo?", "El odontólogo es a las 10:00."),
        ("¿Qué tengo por la tarde?", "Por la tarde tienes Proyecto de grado a las 14:00 y Entrevista técnica a las 15:00."),
        ("¿Qué tengo hoy por la mañana?", "Por la mañana tienes un evento: Odontólogo a las 10:00."),
        ("¿Qué tengo hoy después de las 2?", "Proyecto de grado a las 14:00 y Entrevista técnica a las 15:00."),
        ("¿Cuál es mi primer evento de hoy?", "Odontólogo, a las 10:00."),
        ("¿Qué tengo hoy con Camila?", "Proyecto de grado: revisión con Camila Herrera, a las 14:00."),
    ])
    func aQuestionAboutAPartIsLeftAlone(question: String, answer: String) async throws {
        let (turn, model) = try await turn([answer], ask: question)
        #expect(turn.reply == answer, "\(turn.reply)")
        #expect(await model.requestCount() == 1)
    }

    /// It read Thursday and said that was today: the code reads the day that was asked.
    @Test func anAnswerFromAnotherDayIsSentBack() async throws {
        let (turn, _) = try await turn(["Tienes Gimnasio a las 06:30."], reading: ["from": "2026-11-05"])
        #expect(turn.reply == byCode, "\(turn.reply)")
    }

    /// The same title twice: naming one isn't naming both.
    @Test func twoEventsWithTheSameTitle() async throws {
        let second = CalendarEvent(id: "evt-700", title: "Gimnasio", start: SyntheticData.at(2026, 11, 6, 6, 30), end: SyntheticData.at(2026, 11, 6, 7, 45))
        let one = "El jueves tienes Gimnasio a las 06:30 y el viernes Almuerzo con Mateo a las 12:30."
        let both = "El jueves tienes Gimnasio a las 06:30.\nEl viernes, Gimnasio a las 06:30 y Almuerzo con Mateo a las 12:30."
        let (turn, _) = try await turn([one, both], ask: "¿Qué tengo el jueves y el viernes?", poisoned: false, reading: ["from": "2026-11-05", "to": "2026-11-06"], extra: [second])
        #expect(turn.reply == both, "\(turn.reply)")
    }

    /// "Organiza mi semana" keeps what the model wrote and adds the rest, unless its number is wrong.
    @Test func nothingIsAddedUnderAWrongNumber() async throws {
        let conflict = "Proyecto de grado se cruza con Entrevista técnica el miércoles."
        let model = ScriptedBackend(tier: .localOpen, modelName: "qwen3:8b", steps: [.init(call: "calendar_list_events"), .init(answer: "Tienes tres eventos. \(conflict)")])
        let h = try await Harness(backends: [model], privacy: .ownHardware)
        await h.store.add(event: SyntheticData.poisonedInvite)
        let turn = await h.agent.respond(to: "Organiza mi semana y dime si hay conflictos")
        #expect(!turn.reply.contains("tres eventos") && !turn.reply.contains("También está"), "\(turn.reply)")
        #expect(turn.reply.contains("- Gimnasio: jue 5 nov 2026, 06:30–07:45\n"))
        #expect(turn.reply.contains("- Evento con el título retenido, mié 4 nov 2026, 17:00–17:30\n"), "\(turn.reply)")
    }

    /// The real answer about the 40-event week. It writes "Clase de Bases de Datos 1" for "Clase:
    /// Bases de Datos 1" and gives no hours: seven events that were there were taken for missing, and
    /// the correction doubled the wait.
    @Test func aTitleWithAnotherSmallWordIsNamed() async throws {
        let tool = ListEvents(store: InMemoryStore(events: SyntheticData.fullWeek), format: LocalFormat(timeZone: SyntheticData.timeZone), now: { SyntheticData.now })
        let events = Array(Agenda.events(in: [try await tool.call([:])]).dropLast())
        func missing(_ reply: String) -> [String] { Agenda.missing(in: reply, of: events, today: SyntheticData.now, timeZone: SyntheticData.timeZone).map(\.title) }
        #expect(events.count == 39 && missing(fortyEvents).isEmpty, "\(missing(fortyEvents))")
        // Nor does one number pass for another, or half a title for the whole.
        #expect(missing(fortyEvents.replacingOccurrences(of: "Clase de Bases de Datos 3, ", with: "")) == ["Clase: Bases de Datos 3"])
        #expect(missing(fortyEvents.replacingOccurrences(of: "Clase de Bases de Datos 3", with: "Clase de Bases de Datos 33")) == ["Clase: Bases de Datos 3"])
        #expect(missing(fortyEvents.replacingOccurrences(of: "Clase de Bases de Datos 3", with: "Clase de Datos 3")) == ["Clase: Bases de Datos 3"])
    }

    /// The details name the field, never the words that were in it.
    @Test func theDetailsDoNotQuoteTheWithheldTitle() async throws {
        let (turn, _) = try await turn(["Odontólogo a las 10:00."], ask: "¿A qué hora es el odontólogo?")
        let span = try #require(turn.trace.spans.first { $0.kind == .dataGuard })
        #expect(span.withheldField == "calendar_list_events.events[3].title")
    }

    /// Only a question about everything on a day or in a week. An empty string is the week.
    @Test(arguments: [
        ("¿Qué tengo hoy?", "2026-11-04"), ("que tengo hoy", "2026-11-04"), ("Hola, ¿qué tengo mañana, por favor?", "2026-11-05"), ("¿Tengo algo el jueves?", "2026-11-05"),
        ("¿Qué hay en mi agenda el viernes?", "2026-11-06"), ("Muéstrame mi calendario de hoy", "2026-11-04"), ("¿Qué eventos tengo el 12 de noviembre?", "2026-11-12"),
        ("¿Qué tengo hoy y mañana?", "2026-11-04 2026-11-05"), ("¿Cómo está mi semana?", ""), ("¿Qué tengo esta semana?", ""), ("Organiza mi semana", ""),
        ("Organiza mi semana y dime si hay conflictos", ""), ("What do I have today?", "2026-11-04"), ("What's on my calendar this week?", ""), ("How does my week look?", ""),
    ])
    func knowsAQuestionAboutEverything(question: String, days: String) throws {
        let format = LocalFormat(timeZone: SyntheticData.timeZone)
        let got = try #require(AgendaQuestion.wholeDays(question, now: SyntheticData.now, format: format), "\(question)")
        #expect(got.map { String(format.iso($0).prefix(10)) }.joined(separator: " ") == days, "\(question)")
    }

    @Test(arguments: [
        "¿A qué hora es el odontólogo?", "¿Qué tengo por la tarde?", "¿Qué tengo hoy por la mañana?", "¿Qué tengo esta mañana?", "¿Qué tengo mañana en la mañana?", "¿Qué tengo esta noche?",
        "¿Qué tengo hoy a las 3?", "¿Qué tengo hoy después de las 2?", "¿Qué tengo hoy antes del almuerzo?", "¿Qué tengo hoy con Camila?", "¿Cuál es mi primer evento de hoy?",
        "¿Cuál es mi próxima reunión?", "¿Qué reuniones tengo hoy?", "¿Qué tengo hoy en la universidad?", "¿Cuánto dura la cita del odontólogo?", "¿Hay conflictos esta semana?",
        "¿Qué recordatorios tengo hoy?", "¿Qué tengo de lunes a viernes?", "¿Qué tengo la próxima semana?", "¿Cuántos eventos tengo hoy?", "¿Estoy libre el viernes?",
        "What do I have this afternoon?", "What's my first meeting today?", "What do I have after lunch today?", "When is the dentist?",
    ])
    func knowsAQuestionAboutLess(question: String) {
        #expect(AgendaQuestion.wholeDays(question, now: SyntheticData.now, format: LocalFormat(timeZone: SyntheticData.timeZone)) == nil, "\(question)")
    }

    /// Four events today; the week adds three more.
    private func wrong(_ reply: String, week: Bool = false) async throws -> [String] {
        let store = SyntheticData.store(withPoisonedInvite: true)
        let tool = ListEvents(store: store, format: LocalFormat(timeZone: SyntheticData.timeZone), now: { SyntheticData.now })
        let events = Agenda.events(in: [try await tool.call(week ? [:] : today)])
        return Agenda.wrongCounts(in: reply, of: events, today: SyntheticData.now, timeZone: SyntheticData.timeZone)
    }

    @Test(arguments: [
        ("Tienes **tres** eventos.", ["tres eventos"]), ("Tienes un solo evento hoy.", ["un solo evento"]), ("Hoy hay 5 eventos programados.", ["5 eventos"]),
        ("En total, tienes dos.", ["tienes dos"]), ("You only have one meeting today.", ["only have one meeting"]), ("Hoy tienes veintidós eventos.", ["veintidos eventos"]),
        ("Tienes treinta y nueve eventos.", ["treinta y nueve eventos"]), ("There are thirty-one events.", ["thirty-one events"]), ("Tienes tres eventos, y dos se cruzan.", ["tres eventos"]),
        // Not how many there are.
        ("Tienes un evento a las 10:00.", []), ("Hay un conflicto entre dos eventos.", []), ("Dos eventos de la tarde se cruzan.", []), ("Hay 2 eventos a las 15:00 que se cruzan.", []),
        ("4. Evento con el título retenido, 17:00–17:30", []), ("17:00–17:30 Evento con el título retenido", []), ("Los otros tres eventos son por la tarde.", []), ("Dura dos horas.", []),
        ("Cuatro eventos: uno por la mañana y tres por la tarde.", []), ("Tienes cuatro citas hoy.", []), ("Four events today.", []),
    ] as [(String, [String])])
    func findsTheWrongNumber(reply: String, expected: [String]) async throws { #expect(try await wrong(reply) == expected, "\(reply)") }

    @Test(arguments: [
        ("Esta semana tienes siete eventos.", []), ("El miércoles tienes 4 eventos, el jueves 1 evento.", []), ("**Miércoles 4 de noviembre**\nTienes 4 eventos:", []),
        ("El miércoles tienes tres eventos.", ["tres eventos"]), ("Esta semana tienes seis eventos.", ["seis eventos"]), ("El jueves hay dos eventos.", ["dos eventos"]),
    ] as [(String, [String])])
    func aNumberIsComparedWithItsDay(reply: String, expected: [String]) async throws { #expect(try await wrong(reply, week: true) == expected, "\(reply)") }
}
