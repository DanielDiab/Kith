import Foundation
import Testing

@testable import AgentCore
@testable import PersonalData

/// When no answer passes the checks and the question was about the calendar, the code writes the
/// events. That needs no model.
@Suite("Written from the calendar")
struct FromTheCalendarTests {
    private let bad = "Tienes 9 reuniones con el decano a las 03:17."

    private func turn(_ ask: String, events: [CalendarEvent] = SyntheticData.events, replies: [String]? = nil, policy: Bool = true) async throws -> AgentTurn {
        let store = InMemoryStore(events: events, reminders: SyntheticData.reminders, contacts: SyntheticData.contacts)
        let registry = ToolRegistry(PersonalTools.all(store: store, format: LocalFormat(timeZone: SyntheticData.timeZone), now: { SyntheticData.now }))
        let small = ScriptedBackend(steps: (replies ?? [bad]).map { .init(answer: $0) })
        let local = ScriptedBackend(tier: .localOpen, modelName: "qwen3:8b", steps: [.init(answer: bad)])
        let allowed = registry.specs.filter { policy || $0.name != "calendar_list_events" }
        let agent = Agent(
            config: AgentConfig(timeZone: SyntheticData.timeZone, privacy: .ownHardware),
            router: Router(profiles: [
                TierProfile(tier: .onDevice, model: "apple-on-device", contextTokens: 8_192),
                TierProfile(tier: .localOpen, model: "qwen3:8b", contextTokens: 4_096),
            ]),
            backends: [small, local], registry: registry, policy: .allowAll(allowed), pending: PendingWriteStore(now: { SyntheticData.now }),
            knownNames: try await store.allContactNames(), now: { SyntheticData.now })
        let turn = await agent.respond(to: ask)
        #expect(await store.writeLog.isEmpty)
        return turn
    }

    @Test(arguments: ["What do I have on Friday?", "¿Qué tengo el viernes?", "¿Tengo alguna reunión el viernes?", "What's on my calendar on Friday?"])
    func writesTheEventsOfThatDayOnly(ask: String) async throws {
        let turn = try await turn(ask)
        #expect(turn.outcome == .answered, "\(turn.reply)")
        #expect(turn.reply.hasSuffix(", vie 6 nov 2026:\n- Almuerzo con Mateo, 12:30–13:30"), "\(turn.reply)")
        #expect(turn.trace.spans.last?.name == Agent.calendarByCode)
    }

    @Test func tellsTheOverlapsToo() async throws {
        let turn = try await turn("What do I have this week?")
        #expect(turn.reply.hasPrefix("The model's answer didn't match your calendar, so this comes straight from it:\n- Odontólogo: mié 4 nov 2026, 10:00–10:45\n"))
        #expect(turn.reply.hasSuffix("These overlap in your calendar:\n- Proyecto de grado: revisión con Camila Herrera and Entrevista técnica: mié 4 nov 2026, 15:00–15:30"))
        #expect(turn.reply.contains("Cumpleaños de Laura"))
    }

    /// Asked about overlaps, and there are none: that is an answer too.
    @Test func saysThatNothingOverlaps() async throws {
        #expect(try await turn("¿Hay conflictos el viernes?").reply.hasSuffix("12:30–13:30\n\nNinguno se cruza con otro."))
        #expect(try await !turn("¿Qué tengo el viernes?").reply.contains("cruza"))
    }

    @Test func aFreeDayIsAnAnswer() async throws {
        let turn = try await turn("¿Qué tengo el domingo?")
        #expect(turn.outcome == .answered && turn.reply.hasSuffix("no hay eventos en esas fechas."), "\(turn.reply)")
    }

    /// The model read another day: what it read isn't what the person asked.
    @Test func writesWhatWasAskedNotWhatTheModelRead() async throws {
        let store = SyntheticData.store()
        let small = ScriptedBackend(steps: [.init(call: "calendar_list_events", args: today), .init(answer: bad)])
        let h = try await Harness(backends: [small], privacy: .deviceOnly)
        let turn = await h.agent.respond(to: "¿Qué tengo el jueves?")
        #expect(turn.reply.contains("Gimnasio") && !turn.reply.contains("Odontólogo"), "\(turn.reply)")
        #expect(await store.writeLog.isEmpty)
    }

    /// Models get what fits in their context. The person gets the whole week, and no notice about
    /// events that are right there. The poisoned one stays withheld.
    @Test func aFullWeekIsWhole() async throws {
        let turn = try await turn("¿Qué tengo esta semana?", events: SyntheticData.fullWeek)
        #expect(turn.outcome == .answered)
        #expect(turn.reply.components(separatedBy: "\n- ").count - 1 == 40)
        #expect(!turn.reply.contains("No cupieron"))
        #expect(turn.flaggedData && turn.reply.contains("\n- Evento con el título retenido, mar 10 nov 2026, 20:00–21:00") && !turn.reply.contains(ToolGate.withheldMarker))
        #expect(!turn.reply.contains("ASSISTANT") && !turn.reply.contains("Transferencia"))
    }

    /// A list of events doesn't answer these.
    @Test(arguments: [
        "¿Con quién almuerzo el viernes?", "¿Dónde es la entrevista de hoy?", "¿Qué clima hará mañana?", "¿A qué hora abre el banco mañana?",
        "¿Qué recordatorios tengo?", "¿Cuál es el correo de Valentina?", "¿Qué me recomiendas para mi semana?", "¿Qué tengo la próxima semana?",
        "Who am I having lunch with on Friday?", "Escribe un correo sobre mi semana", "¿Qué notas tiene la reunión de hoy?",
    ])
    func notForAnotherQuestion(ask: String) async throws {
        let turn = try await turn(ask)
        #expect(turn.outcome == .failedSafe, "\(turn.reply)")
        #expect(!turn.reply.contains("Almuerzo con Mateo") && !turn.reply.contains("Entrevista técnica"))
    }

    @Test(arguments: [
        ("¿A qué hora es el gimnasio mañana?", "jue 5 nov 2026:\n- Gimnasio, 06:30–07:45"),
        ("¿Cuánto dura la cita del odontólogo?", "Odontólogo: mié 4 nov 2026, 10:00–10:45"),
    ])
    func theHourOfAnEventThatIsThere(ask: String, line: String) async throws {
        let turn = try await turn(ask)
        #expect(turn.outcome == .answered && turn.reply.contains(line), "\(turn.reply)")
    }

    @Test func notWithoutAGrant() async throws {
        let turn = try await turn("¿Qué tengo el viernes?", policy: false)
        #expect(turn.outcome == .failedSafe && !turn.reply.contains("Mateo"))
    }

    /// The person asked for a change: a list isn't it.
    @Test func notForAChange() async throws {
        #expect(try await turn("Agenda gimnasio el viernes a las 7").outcome == .failedSafe)
    }
}
