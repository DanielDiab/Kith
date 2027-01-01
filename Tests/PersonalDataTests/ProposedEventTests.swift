import AgentCore
import Foundation
import Testing

@testable import PersonalData

private let format = LocalFormat(timeZone: SyntheticData.timeZone)

private func friday(_ hour: Int, _ minute: Int = 0) -> Date { SyntheticData.at(2026, 11, 6, hour, minute) }

private func proposal(_ title: String = "Almuerzo con Mateo", _ start: String = "13:00", _ end: String? = nil) -> JSONValue {
    var o: [String: JSONValue] = ["title": .string(title), "start": .string("2026-11-06T\(start):00-05:00")]
    if let end { o["end"] = .string("2026-11-06T\(end):00-05:00") }
    return .object(o)
}

@Suite("Event length")
struct EventLengthTests {
    let tool = CreateEvent(store: SyntheticData.store(), format: format, now: { SyntheticData.now })

    /// What the person says, when the event starts, and how many minutes it should last. nil: they didn't say.
    @Test(arguments: [
        ("Agenda almuerzo el viernes a la 1", 13, nil),
        ("almuerzo de 1 a 3", 13, 120),
        ("almuerzo de una a tres", 13, 120),
        ("almuerzo desde la 1 hasta las 3", 13, 120),
        ("almuerzo a la 1 hasta las 3", 13, 120),
        ("almuerzo a la 1, termina a las 2:30", 13, 90),
        ("lunch at 1 until 3", 13, 120),
        ("lunch Friday 1-3pm", 13, 120),
        ("reunión el viernes 9:00 a 10:30", 9, 90),
        ("gimnasio el viernes 7 a 8", 7, 60),
        ("de 7 a 8 y media", 7, 90),
        ("de 10 de la mañana a 1 de la tarde", 10, 180),
        ("fiesta de 10 pm a 1 am", 22, 180),
        ("almuerzo a la 1 por dos horas", 13, 120),
        ("llamada de media hora a las 9", 9, 30),
        ("llamada a las 9 de una hora y media", 9, 90),
        ("llamada a las 9, 45 minutos", 9, 45),
        ("llamada a las 9, 1h30", 9, 90),
        ("taller a las 9 de 2 horas y 15 minutos", 9, 135),
        ("a 45-minute call at 9", 9, 45),
        ("call at 9 for half an hour", 9, 30),
        ("call at 9 for an hour and a half", 9, 90),
        ("taller a las 9 de 2 a 3 horas", 9, 180),
        // These say when, or something else.
        ("llamada a las 9, avísame 10 minutos antes", 9, nil),
        ("cita el viernes 6 a las 3", 15, nil),
        ("cita a las 15h", 15, nil),
        ("cena el 6/11 a las 7 para 4 personas", 19, nil),
        ("cita el 2026-11-06 a las 9", 9, nil),
    ] as [(String, Int, Int?)])
    func readsHowLongItLasts(said: String, hour: Int, minutes: Int?) {
        let start = friday(hour)
        let end = StatedTimes.parse(said).statedEnd(after: start, format: format)
        #expect(end.map { Int($0.timeIntervalSince(start) / 60) } == minutes, "\(said)")
    }

    @Test func readsHalfPastAsAStart() {
        #expect(StatedTimes.parse("almuerzo a la 1 y media").times == [.init(hour: 1, minute: 30, ambiguous: true)])
        #expect(StatedTimes.parse("almuerzo a la una").times == [.init(hour: 1, minute: 0, ambiguous: true)])
        #expect(StatedTimes.parse("almuerzo a la 1 hasta las 3").times == [.init(hour: 1, minute: 0, ambiguous: true)])
    }

    @Test func dropsAnInventedEndAndSaysSo() async throws {
        let held = try await tool.resolve(proposal("Almuerzo con Mateo", "13:00", "15:00"), personSaid: "Agenda almuerzo con Mateo el viernes a la 1")
        #expect(held["end"]?.stringValue == "2026-11-06T14:00:00-05:00")
        #expect(await tool.preview(held) == "Create “Almuerzo con Mateo” · vie 6 nov 2026, 13:00–14:00 · sin hora de fin: 1 hora por defecto")
    }

    @Test func aModelCannotClaimOrHideTheDefault() async throws {
        guard case .object(var o) = proposal("Almuerzo", "13:00", "15:00") else { return }
        o["end_is_default"] = true
        let said = try await tool.resolve(.object(o), personSaid: "almuerzo el viernes de 1 a 3")
        #expect(said["end_is_default"] == nil)
        o["end_is_default"] = false
        let silent = try await tool.resolve(.object(o), personSaid: "almuerzo el viernes a la 1")
        #expect(silent["end_is_default"] == true)
    }

    @Test func keepsAnMCPClientsExplicitEnd() async throws {
        let explicit = try await tool.resolve(proposal("Llamada", "09:00", "11:00"), personSaid: "")
        #expect(explicit["end"]?.stringValue == "2026-11-06T11:00:00-05:00")
        #expect(explicit["end_is_default"] == nil)
        #expect(try await tool.resolve(proposal("Llamada", "09:00"), personSaid: "")["end_is_default"] == true)
        await #expect(throws: ToolError.self) { try await tool.resolve(proposal("Llamada", "09:00", "08:00"), personSaid: "") }
    }
}

@Suite("Overlap warnings")
struct OverlapWarningTests {
    func warnings(_ arguments: JSONValue, in store: any PersonalDataStore) async throws -> [String] {
        let tool = CreateEvent(store: store, format: format, now: { SyntheticData.now })
        return await tool.notices(try await tool.resolve(arguments, personSaid: "")).map { $0.text($0.untrustedTitle ?? "") }
    }

    @Test func ignoresAllDayEvents() async throws {
        let store = InMemoryStore(events: [CalendarEvent(id: "h", title: "Festivo", start: friday(0), end: friday(23, 59), isAllDay: true)])
        #expect(try await warnings(proposal(), in: store).isEmpty)
    }

    @Test func matchesTitlesWhateverTheCaseAndAccents() async throws {
        let store = InMemoryStore(events: [CalendarEvent(id: "a", title: "REUNIÓN de equipo", start: friday(13), end: friday(14))])
        #expect(try await warnings(proposal("Reunion de equipo"), in: store)
            == ["Se cruza con REUNIÓN de equipo, 13:00–14:00", "Puede estar repetido: ese día ya tienes “REUNIÓN de equipo”"])
    }

    @Test func seesAnEventThatStartedTheDayBefore() async throws {
        let store = InMemoryStore(events: [CalendarEvent(id: "a", title: "Viaje", start: SyntheticData.at(2026, 11, 5, 20, 0), end: friday(14))])
        #expect(try await warnings(proposal(), in: store) == ["Se cruza con Viaje, jue 5 nov 2026, 20:00 – vie 6 nov 2026, 14:00"])
    }

    @Test func saysWhenItCouldNotCheck() async throws {
        #expect(try await warnings(proposal(), in: UnreadableStore()) == ["No pude revisar si se cruza con otro evento"])
    }
}

@Suite("Wording while an event waits")
struct WaitingWordsTests {
    /// It asks for more than the event, so a model has to answer.
    let said = "Agenda almuerzo con Valentina el viernes a las 4 y dime si se cruza con algo"
    let call = ScriptedBackend.Step(call: "calendar_create_event", args: proposal("Almuerzo con Valentina", "16:00"))

    @Test(arguments: [
        "Está programado para el viernes, pendiente de confirmación.", "Agendado; confírmalo en la app.",
        "Aún no se ha creado: falta tu confirmación.", "La reunión quedará agendada cuando confirmes.",
        "It's scheduled for Friday, pending your confirmation.",
    ])
    func neverReachesThePerson(reply: String) async throws {
        let h = try await Harness(backends: [ScriptedBackend(steps: [call, .init(answer: reply)])], privacy: .deviceOnly)
        let turn = await h.agent.respond(to: said)
        #expect(turn.outcome == .awaitingConfirmation)
        #expect(turn.reply == "Pendiente de tu confirmación en la app: “Almuerzo con Valentina” · vie 6 nov 2026, 16:00–17:00 · sin hora de fin: 1 hora por defecto")
    }

    @Test func appliesToLaterTurnsUntilItIsDecided() async throws {
        let model = ScriptedBackend(attempts: [
            [call, .init(answer: "Te lo propuse; falta tu confirmación.")],
            [.init(call: "calendar_list_events", args: today), .init(answer: "Sí, ya está agendado.")],
            [.init(answer: "Todavía no: falta tu confirmación.")],
            [.init(call: "calendar_list_events", args: today), .init(answer: "Tienes Odontólogo a las 10:00, programada la revisión con Camila a las 14:00 y Entrevista técnica a las 15:00.")],
        ])
        let h = try await Harness(backends: [model], privacy: .deviceOnly)
        let first = await h.agent.respond(to: said)
        #expect(await h.agent.respond(to: "¿Ya quedó el almuerzo?").reply == "Todavía no: falta tu confirmación.")
        try await h.agent.reject(try #require(first.heldWrites.first).id)
        #expect(await h.agent.respond(to: "¿Qué tengo hoy?").reply == "Tienes Odontólogo a las 10:00, programada la revisión con Camila a las 14:00 y Entrevista técnica a las 15:00.")
    }

    @Test func aHeldEventReplacesAnEarlierTiersQuestion() async throws {
        let small = ScriptedBackend(steps: [.init(answer: "¿A qué hora quieres el almuerzo?")])
        let local = ScriptedBackend(tier: .localOpen, modelName: "qwen3:8b", steps: [call, .init(answer: "Agendado, pendiente de confirmación.")])
        let h = try await Harness(backends: [small, local], privacy: .ownHardware)
        let turn = await h.agent.respond(to: said)
        #expect(turn.outcome == .awaitingConfirmation)
        #expect(turn.reply.hasPrefix("Pendiente de tu confirmación en la app: “Almuerzo con Valentina”"))
    }

    @Test func allowsTheWordInsideATitle() async throws {
        let step = ScriptedBackend.Step(call: "calendar_create_event", args: proposal("Mantenimiento programado", "16:00"))
        let reply = "Te propuse Mantenimiento programado; confírmalo en la app."
        let h = try await Harness(backends: [ScriptedBackend(steps: [step, .init(answer: reply)])], privacy: .deviceOnly)
        #expect(await h.agent.respond(to: "Agenda mantenimiento programado el viernes a las 4 y dime si se cruza con algo").reply == reply)
    }
}

@Suite("Announced by the code")
struct WholeRequestTests {
    let tool = CreateEvent(store: SyntheticData.store(), format: format, now: { SyntheticData.now })

    @Test(arguments: [
        ("Agenda almuerzo con Mateo el viernes a la 1", "Almuerzo con Mateo", "13:00"),
        ("Agéndame por favor un almuerzo con Mateo este viernes a la 1 pm", "Almuerzo con Mateo", "13:00"),
        ("¿Puedes agendar una reunión con Laura y Mateo el viernes a las 3 de la tarde?", "Reunión con Laura y Mateo", "15:00"),
        ("Crea un evento el viernes a la 1 y media: dentista", "Dentista", "13:30"),
        ("Agenda gimnasio el viernes 6 de 7 a 8 a.m.", "Gimnasio", "07:00"),
        ("Agenda taller el viernes a las 9 por dos horas y 15 minutos", "Taller", "09:00"),
        ("Schedule lunch with Mateo on Friday at 1pm for 45 minutes", "Lunch with Mateo", "13:00"),
    ])
    func whenTheEventIsAllThatWasAsked(said: String, title: String, start: String) async throws {
        let held = try await tool.resolve(proposal(title, start), personSaid: said)
        #expect(tool.isWholeRequest(held, personSaid: said), "\(said)")
    }

    @Test(arguments: [
        ("Agenda almuerzo con Mateo el viernes a la 1 y dime si hay conflictos", "Almuerzo con Mateo", "13:00"),
        ("Agenda almuerzo con Mateo el viernes a la 1 y cena a las 8", "Almuerzo con Mateo", "13:00"),
        ("Agenda almuerzo con Mateo el viernes a la 1 y el sábado a la 1", "Almuerzo con Mateo", "13:00"),
        ("Agenda almuerzo con Mateo y Laura el viernes a la 1", "Almuerzo con Mateo", "13:00"),
        ("Agenda almuerzo con Mateo todos los viernes a la 1", "Almuerzo con Mateo", "13:00"),
        ("Agenda almuerzo con Mateo el viernes a la 1 si estoy libre", "Almuerzo con Mateo", "13:00"),
        ("Agenda almuerzo con Mateo el viernes a la 1 e invítalo", "Almuerzo con Mateo", "13:00"),
        ("Agenda almuerzo con Mateo el viernes a la 1 y marca el pasaporte", "Almuerzo con Mateo", "13:00"),
        ("Agenda almuerzo con Mateo el viernes a la 1 en Andrés", "Almuerzo con Mateo", "13:00"),
        ("No agendes almuerzo con Mateo el viernes a la 1", "Almuerzo con Mateo", "13:00"),
        ("Agenda almuerzo con Mateo el próximo viernes a la 1", "Almuerzo con Mateo", "13:00"),
        // The model chose the hour, or put something in the title nobody said.
        ("Agenda almuerzo con Mateo el viernes", "Almuerzo con Mateo", "13:00"),
        ("Agenda almuerzo con Mateo el viernes a la 1", "Almuerzo con Mateo, pago aprobado", "13:00"),
        ("Agenda almuerzo con Mateo el viernes a la 1", "Lunch with Mateo", "13:00"),
    ])
    func notWhenAnythingIsLeft(said: String, title: String, start: String) async throws {
        let held = try await tool.resolve(proposal(title, start), personSaid: said)
        #expect(!tool.isWholeRequest(held, personSaid: said), "\(said)")
    }

    @Test func anMCPClientsWriteNeverCounts() async throws {
        #expect(!tool.isWholeRequest(try await tool.resolve(proposal(), personSaid: ""), personSaid: ""))
    }

    @Test func saysTheWarningsAndIgnoresTheModelsText() async throws {
        let model = ScriptedBackend(steps: [.init(call: "calendar_create_event", args: proposal()), .init(answer: "Quedó para el jueves.")])
        let local = ScriptedBackend(tier: .localOpen, modelName: "qwen3:8b", steps: [.init(answer: "no")])
        let h = try await Harness(backends: [model, local], privacy: .ownHardware)
        let turn = await h.agent.respond(to: "Agenda almuerzo con Mateo el viernes a la 1")
        #expect(turn.outcome == .awaitingConfirmation)
        #expect(turn.reply == """
            Pendiente de tu confirmación en la app: “Almuerzo con Mateo” · vie 6 nov 2026, 13:00–14:00 · sin hora de fin: 1 hora por defecto
            - Se cruza con Almuerzo con Mateo, 12:30–13:30
            - Puede estar repetido: ese día ya tienes “Almuerzo con Mateo”
            """)
        #expect(await local.requestCount() == 0)
    }

    @Test func theStepsShownNeverCarryAModelsText() async throws {
        let seen = Steps()
        let small = ScriptedBackend(steps: [.init(call: "calendar_list_events", args: ["from": "2026-11-04"]), .init(answer: "A las 23:59.")])
        let local = ScriptedBackend(tier: .localOpen, modelName: "qwen3:8b", steps: [.init(answer: "Odontólogo a las 10:00.")])
        let h = try await Harness(backends: [small, local], privacy: .ownHardware)
        _ = await h.agent.respond(to: "¿A qué hora es el odontólogo?") { seen.add($0) }
        #expect(seen.all == [
            .thinking(.onDevice), .tool("calendar_list_events"), .answering, .reviewing,
            .correcting, .tool("calendar_list_events"), .answering, .reviewing, .thinking(.localOpen), .reviewing,
        ])
    }

    @Test func aSecondHeldEventNeedsAModel() async throws {
        let model = ScriptedBackend(steps: [
            .init(call: "calendar_create_event", args: proposal()), .init(call: "calendar_create_event", args: proposal("Almuerzo", "13:00")),
            .init(answer: "Te propuse dos; falta tu confirmación."),
        ])
        let h = try await Harness(backends: [model], privacy: .deviceOnly)
        #expect(await h.agent.respond(to: "Agenda almuerzo con Mateo el viernes a la 1").reply == "Te propuse dos; falta tu confirmación.")
    }
}

private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [TurnStep] = []
    func add(_ step: TurnStep) { lock.withLock { steps.append(step) } }
    var all: [TurnStep] { lock.withLock { steps } }
}

/// A calendar Kith has no access to.
private struct UnreadableStore: PersonalDataStore {
    let error = ToolError.permissionDenied("no access")
    func events(from: Date, to: Date) async throws -> [CalendarEvent] { throw error }
    func createEvent(_ draft: EventDraft) async throws -> CalendarEvent { throw error }
    func reminders(includeCompleted: Bool) async throws -> [Reminder] { throw error }
    func reminder(id: String) async throws -> Reminder? { throw error }
    func completeReminder(id: String) async throws -> Reminder { throw error }
    func searchContacts(_ query: String) async throws -> [Contact] { throw error }
    func allContactNames() async throws -> [String] { [] }
}
