import Foundation
import Testing

@testable import AgentCore
@testable import PersonalData

/// Facts that are true and no tool result spells out: how long an overlap lasts, and a day in the
/// range that was read with nothing on it. And what looks like them and must still be rejected.
@Suite("True facts the data doesn't spell out")
struct TrueFactsTests {
    /// The week as the tool gives it: today is Wednesday 4 November, and nothing is on 8, 9 or 10.
    private func verdict(_ reply: String, events: [CalendarEvent] = SyntheticData.events, arguments: JSONValue = [:], cutTo tokens: Int? = nil) async throws -> OutputVerdict {
        let tool = ListEvents(store: InMemoryStore(events: events), format: LocalFormat(timeZone: SyntheticData.timeZone), now: { SyntheticData.now })
        var result = try await tool.call(arguments)
        if let tokens { result = ResultFit.fit(result, tokens: tokens).result }
        return OutputGuard(timeZone: SyntheticData.timeZone, knownNames: SyntheticData.contacts.map(\.fullName))
            .check(reply, evidence: Evidence(toolResults: [result], userText: "¿Qué tengo esta semana?"), today: SyntheticData.now)
    }

    // MARK: - The length of an overlap: 15:00–15:30, 30 minutes

    @Test(arguments: [
        "Proyecto de grado y Entrevista técnica se cruzan durante 30 minutos.", "Se solapan 30 minutos.", "Hay un conflicto de 30 minutos el miércoles.",
        "Hay una superposición de 30 minutos entre Proyecto de grado y Entrevista técnica.", "El cruce dura 30 minutos.",
        "El cruce entre Proyecto de grado y Entrevista técnica dura 30 minutos.", "Son 30 minutos de superposición.",
        "Hay un conflicto el miércoles 4 de noviembre, de 15:00 a 15:30 (30 minutos).",
        "There is an overlap of 30 minutes on Wednesday.", "The two events overlap for 30 minutes.", "They overlap by 0.5 hours.",
        "The Entrevista técnica overlaps with Proyecto de grado by 30 minutes.", "The overlap lasts 30 minutes.", "That is 30 minutes of overlap.",
        "Both overlap from 15:00 to 15:30 (30 minutes).",
    ])
    func theLengthOfAnOverlapIsTrue(reply: String) async throws {
        let v = try await verdict(reply)
        #expect(v.passed, "\(reply) → \(v.unverified)")
    }

    @Test(arguments: [
        // The length of an event, which isn't 30 minutes.
        "La Entrevista técnica dura 30 minutos.", "Entrevista técnica (30 minutos).", "Tienes una reunión de 30 minutos.",
        "La Entrevista técnica dura 30 minutos y se cruza con Proyecto de grado.", "Proyecto de grado se cruza con la Entrevista técnica, que dura 30 minutos.",
        "La Entrevista técnica se cruza con una reunión de 30 minutos.", "Hay un conflicto y la Entrevista técnica dura 30 minutos.",
        "La Entrevista técnica se cruza con Proyecto de grado y dura 30 minutos.", "Hay un conflicto. Dura 30 minutos el Odontólogo.",
        "The interview overlaps with a meeting scheduled for 30 minutes.", "The 30 minutes meeting overlaps with the interview.",
        "Entrevista técnica, 15:00–15:30 (30 minutos), tiene un conflicto.",
        // Another length.
        "Se cruzan durante 20 minutos.", "The overlap lasts 5 hours.", "Hay un conflicto de 30 horas.",
    ])
    func anotherLengthIsNot(reply: String) async throws {
        #expect(try await verdict(reply).unverified.contains { $0.kind == .quantity }, "\(reply)")
    }

    @Test func withoutAnOverlapThereIsNoLength() async throws {
        #expect(try await !verdict("Se cruzan durante 30 minutos.", arguments: ["from": "2026-11-05"]).passed)
    }

    // MARK: - A day that was read and has nothing

    @Test(arguments: [
        "El 8 de noviembre no hay eventos.", "El 8 de noviembre no tienes nada programado.", "El domingo 8 de noviembre estás libre.",
        "No tienes eventos el 9 de noviembre de 2026.", "No hay eventos ni reuniones el 10 de noviembre.", "El 8, 9 y 10 de noviembre no hay eventos.",
        "Del 8 al 10 de noviembre no hay eventos programados.", "**Domingo 8 de noviembre:** Sin eventos", "- 8 de noviembre: libre\n- 9 de noviembre: libre",
        "**Sunday, 8 November 2026:**\n- No events\n\n**Monday, 9 November 2026:**\n- No events scheduled.\n\n**Tuesday, 10 November 2026:**\n- No events",
        "**Domingo 8 de noviembre**\n\n**Lunes 9 de noviembre**\n\nNada programado.", "There are no events on November 8.", "You have nothing scheduled on 9 November 2026.",
        "You don't have any events on November 10.", "Tu semana del 4 al 10 de noviembre de 2026:", "Here is your schedule from 4 November to 10 November 2026:",
        "**Saturday, 7 November 2026:**\n- 20:00–23:00: Cumpleaños de Laura\n\n**Sunday, 8 November 2026:**\n- No events",
    ])
    func aDayWithNothingIsTrue(reply: String) async throws {
        let v = try await verdict(reply)
        #expect(v.passed, "\(reply) → \(v.unverified)")
    }

    @Test(arguments: [
        // The lunch is on the 6th.
        "Almuerzo con Mateo el 8 de noviembre.", "El 8 de noviembre tienes Almuerzo con Mateo.", "El 8 de noviembre almuerzas con Mateo Jiménez.",
        "**8 de noviembre:**\n- Almuerzo con Mateo", "**8 de noviembre:**\n\n- 12:30–13:30: Almuerzo", "- Almuerzo con Mateo\n  - Fecha: 8 de noviembre",
        "| 8 de noviembre | Almuerzo con Mateo |", "**Domingo 8 de noviembre:** libre\n- 12:30 Almuerzo con Mateo",
        // An event nobody has, an hour, a name.
        "El 8 de noviembre tienes una reunión.", "Tienes un evento el 8 de noviembre.", "El 8 de noviembre a las 10:00.", "El 8 de noviembre: Camila.",
        "**8 de noviembre:**\n- Reunión con el decano", "El 8 de noviembre no hay eventos y tienes una cita.", "No hay eventos el 8 de noviembre a las 10:00.",
        "No olvides la reunión del 8 de noviembre.", "No hay eventos el 8 de noviembre, salvo una reunión.", "El 8 de noviembre.", "Tu próximo evento es el 8 de noviembre.",
        // Outside what was read, or another year.
        "El 12 de noviembre no hay eventos.", "El 3 de noviembre no hay eventos.", "El 8 de noviembre de 2027 no hay eventos.", "El 8 de diciembre no hay eventos.",
        // The denial takes in days that do have events.
        "Del 4 al 10 de noviembre no hay eventos.", "El 7 y el 8 de noviembre no hay eventos.", "El sábado y el 8 de noviembre no tienes nada.",
        // 8 November is a Sunday. And the reminders weren't read.
        "El viernes 8 de noviembre no hay eventos.", "El 8 de noviembre no hay eventos ni recordatorios.",
    ])
    func anEventOnThatDayIsNot(reply: String) async throws {
        #expect(try await verdict(reply).unverified.contains { $0.kind == .date }, "\(reply)")
    }

    /// Asked for one day, the others weren't read.
    @Test func onlyWhatWasRead() async throws {
        #expect(try await !verdict("El 8 de noviembre no hay eventos.", arguments: ["from": "2026-11-05"]).passed)
        #expect(try await verdict("El 8 de noviembre no hay eventos.", arguments: ["from": "2026-11-08"]).passed)
    }

    /// Its events may be the ones that were cut, so "nothing that day" can't be checked.
    @Test func notWhenSomeEventsDidNotFit() async throws {
        #expect(try await !verdict("El 10 de noviembre no hay eventos.", events: SyntheticData.fullWeek, cutTo: 2_000).passed)
    }

    @Test func anEventThatLastsDaysFillsThem() async throws {
        let trip = CalendarEvent(id: "evt-t", title: "Viaje a Cali", start: SyntheticData.at(2026, 11, 7, 8, 0), end: SyntheticData.at(2026, 11, 9, 18, 0), calendar: "Personal")
        #expect(try await !verdict("El 8 de noviembre no hay eventos.", events: [trip]).passed)
        #expect(try await verdict("El 10 de noviembre no hay eventos.", events: [trip]).passed)
    }
}
