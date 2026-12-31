import Foundation
import Testing

@testable import AgentCore
@testable import PersonalData

/// "Thursday, 4 November 2026" was a real answer about a Wednesday: the date was right, so it passed.
@Suite("Weekday next to its date")
struct WeekdayTests {
    private func wrong(_ reply: String, events: [CalendarEvent] = SyntheticData.events, now: Date = SyntheticData.now, user: String = "¿Qué tengo esta semana?") async throws -> [Claim] {
        let tool = ListEvents(store: InMemoryStore(events: events), format: LocalFormat(timeZone: SyntheticData.timeZone), now: { now })
        return OutputGuard(timeZone: SyntheticData.timeZone)
            .check(reply, evidence: Evidence(toolResults: [try await tool.call([:])], userText: user), today: now).unverified.filter { $0.kind == .weekday }
    }

    // 4 November 2026 is a Wednesday.
    @Test(arguments: [
        "Thursday, 4 November 2026", "Thursday, 4 November", "Mañana, viernes 5 de noviembre de 2026, a las 15:00.", "El viernes 5 de noviembre tienes Gimnasio.",
        "Friday, November 5, 2026: Gimnasio", "**Friday, November 5**", "jue 4 nov 2026, 10:00–10:45", "mié 3 nov", "mar 4 nov", "Mié. 5 nov", "Jueves, 4 de noviembre",
        "Jueves 4 noviembre, 10:00", "Sunday, 2026-11-07", "jueves (4 de noviembre)", "4 de noviembre (jueves)", "November 4, Thursday.", "Thu Nov 4", "Tues, Nov 4", "Thurs 6 Nov",
        "El sábado, el 6 de noviembre, almuerzas con Mateo.",
        // Ranges and lists: any of the two ends.
        "Del viernes 5 al sábado 7 de noviembre", "Del jueves 5 al domingo 7 de noviembre", "Del jueves 5 de noviembre al viernes 7 de noviembre", "Del jueves 5 de noviembre al viernes 7",
        "From Friday 5 to Saturday 7 November", "From Thursday, November 5 to Friday, November 7", "Miércoles 4, viernes 5 y viernes 6 de noviembre", "jue 5 – dom 7 nov",
        // The year that was said, not the one in the data: 4 November 2027 is a Thursday.
        "Wednesday, 4 November 2027", "Del miércoles 4 al viernes 6 de noviembre de 2027",
        // One right and one wrong, on two lines.
        "- Miércoles 4 de noviembre: Odontólogo\n- Viernes 5 de noviembre: Gimnasio",
    ])
    func aWrongWeekdayIsRejected(reply: String) async throws {
        #expect(try await !wrong(reply).isEmpty, "\(reply)")
    }

    @Test(arguments: [
        "Wednesday, 4 November 2026", "Wednesday, November 4", "Mañana, jueves 5 de noviembre, a las 15:00.", "mié 4 nov 2026, 10:00–10:45", "mar 3 nov", "Mar 3 nov 2026: Reunión",
        "Mar 10 nov", "Tue 3 Nov", "sáb 7 nov", "Miércoles, 4 de noviembre", "Sunday, 2026-11-08", "miércoles (4 de noviembre)", "4 de noviembre (miércoles)",
        "Del jueves 5 al sábado 7 de noviembre", "Del jueves 5 de noviembre al sábado 7", "From Thursday 5 to Saturday 7 November", "Miércoles 4, jueves 5 y viernes 6 de noviembre", "jue 5 – sáb 7 nov",
        "Thursday, 4 November 2027", "Del jueves 4 al sábado 6 de noviembre de 2027",
        // Not next to each other, or not a weekday: the 3rd of March, the next item of a list, an hour, a count.
        "El miércoles tienes tres eventos y el 5 de noviembre, uno.", "4 de noviembre, jueves 5 de noviembre", "November 4, Thursday, November 5", "1 mar, 3 nov", "El 3 de marzo",
        "4 de noviembre\nJueves: Gimnasio", "El viernes a las 12:30", "El jueves 3 eventos", "The 4 November Thursday's list", "18 de noviembre, miércoles",
    ])
    func aRightOneIsNot(reply: String) async throws {
        #expect(try await wrong(reply).isEmpty, "\(reply)")
    }

    /// Without a year, the one of what was read: a week that starts in one year and ends in the next.
    @Test func theYearComesFromTheData() async throws {
        let now = SyntheticData.at(2026, 12, 30, 8, 0)
        let class1 = CalendarEvent(id: "e", title: "Clase", start: SyntheticData.at(2027, 1, 4, 9, 0), end: SyntheticData.at(2027, 1, 4, 10, 0), calendar: "Personal")
        #expect(try await wrong("Lunes 4 de enero: Clase. Miércoles 30 de diciembre: libre.", events: [class1], now: now).isEmpty)
        #expect(try await wrong("Domingo 4 de enero: Clase", events: [class1], now: now).map(\.text) == ["domingo 4 de enero → lunes"])
        // And from the range that was read, when it has no events.
        #expect(try await wrong("Lunes 4 de enero: libre", events: [], now: now).isEmpty)
        #expect(try await !wrong("Domingo 4 de enero: libre", events: [], now: now).isEmpty)
    }

    /// The person's own mistake isn't evidence; a title that has one is.
    @Test func whatCountsAsEvidence() async throws {
        #expect(try await !wrong("Viernes 5 de noviembre a las 15:00.", user: "Agenda algo el viernes 5 de noviembre").isEmpty)
        let party = CalendarEvent(id: "e", title: "Fiesta viernes 5 de noviembre", start: SyntheticData.at(2026, 11, 5, 9, 0), end: SyntheticData.at(2026, 11, 5, 10, 0), calendar: "Personal")
        #expect(try await wrong("Fiesta viernes 5 de noviembre, a las 09:00.", events: [party]).isEmpty)
    }

    @Test(arguments: [("Thursday, 4 November 2026", "thursday, 4 november 2026 → Wednesday"), ("jue 4 nov", "jue 4 nov → miércoles"), ("Domingo 7 de noviembre", "domingo 7 de noviembre → sábado")])
    func saysWhichDayItIs(reply: String, claim: String) async throws {
        #expect(try await wrong(reply).map(\.text) == [claim])
    }

    /// The case of Laura: the card was right and the answer wasn't.
    @Test func theModelIsToldTheRightDay() async throws {
        let event = ScriptedBackend.Step(call: "calendar_create_event", args: ["title": "Reunión con Laura", "start": "2026-11-05T15:00:00-05:00"])
        let fixed = "La reunión con Laura está propuesta para mañana, jueves 5 de noviembre, a las 15:00. Espera tu confirmación en la app."
        let bad = fixed.replacingOccurrences(of: "jueves", with: "viernes")
        let ask = "Agenda reunirme con Laura mañana a las 3 y dime cómo queda"
        let model = ScriptedBackend(attempts: [[event, .init(answer: bad)], [.init(answer: fixed)]])
        let h = try await Harness(backends: [model], privacy: .deviceOnly)
        let turn = await h.agent.respond(to: ask)
        #expect(turn.reply == fixed && turn.outcome == .awaitingConfirmation && turn.heldWrites.count == 1, "\(turn.reply)")
        let correction = try #require(await model.requests.last?.messages.last?.content)
        #expect(correction.contains("viernes 5 de noviembre → jueves") && correction.contains("wrong day of the week"), "\(correction)")
        #expect(!correction.contains("not in any tool result"))

        // It insists: the code announces the card, without the wrong day.
        let stubborn = try await Harness(backends: [ScriptedBackend(steps: [event, .init(answer: bad)])], privacy: .deviceOnly)
        let last = await stubborn.agent.respond(to: ask)
        #expect(last.reply.hasPrefix("Pendiente de tu confirmación en la app: “Reunión con Laura” · jue 5 nov 2026, 15:00–16:00"), "\(last.reply)")
    }
}
