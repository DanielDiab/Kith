import AgentCore
import Foundation

/// The calendar reads a question asks for, decided in code from the message. Used only after a
/// model answered such a question without reading the calendar.
///
/// It errs toward "none", and then the model is asked to read, as before: a question about
/// reminders or contacts, or a time this doesn't work out ("la próxima semana", "ayer").
enum AgendaQuestion {
    static let calendar = #"\b(?:agenda|calendario|calendar|schedule|eventos?|events?|reunion(?:es)?|meetings?|citas?|appointments?|clases?"#
        + #"|(?:mi|my)\s+(?:dia|semana|day|week)|(?:que|algo)\s+(?:mas\s+)?(?:tengo|hay)|tengo\s+(?:algo|algun\w*|un|una)|(?:what|anything)\s+(?:else\s+)?do\s+i\s+have"#
        + #"|do\s+i\s+have|a\s+que\s+hora|what\s+time|cuando\s+(?:es|son|tengo)|when\s+(?:is|are|do)|cuanto\s+dura|how\s+long|con\s+quien"#
        + #"|libre|ocupad[oa]|free|busy|conflictos?|conflicts?|overlap\w*|se\s+(?:me\s+)?cruza\w*)\b"#
    static let otherData = #"\b(?:recordatorios?|pendientes?|tareas?|venc\w+|reminders?|tasks?|to-?dos?|due|correos?|e-?mails?|telefonos?|celular|phone|numero|number|contactos?|contacts?)\b"#
    /// Times a message can name that aren't one of the coming seven days or a date.
    static let otherTime = #"\b(?:ayer|anteayer|anoche|yesterday|pasad[oa]s?(?!\s+manana)|last|mes|meses|month|months|ano|year|fin(?:es)?\s+de\s+semana|weekend|quincena"#
        + #"|proxim[oa]s?\s+(?:semana|dias|domingo|lunes|martes|miercoles|jueves|viernes|sabado)|(?:semana|domingo|lunes|martes|miercoles|jueves|viernes|sabado)\s+que\s+viene"#
        + #"|next\s+(?:week|\w+day)|(?:en|dentro\s+de|in)\s+(?:\d+|un[oa]?|dos|tres|cuatro|two|three|four)\s+(?:dias?|semanas?|days?|weeks?))\b"#

    /// Arguments for `calendar_list_events`: one read per day named, or the coming week when the
    /// message names none.
    static func reads(for message: String, now: Date, format: LocalFormat) -> [JSONValue] {
        let text = message.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        func has(_ pattern: String) -> Bool { text.firstMatch(of: try! Regex(pattern)) != nil }
        guard !has(otherData), !has(otherTime) else { return [] }
        let days = days(in: text, now: now, format: format)
        guard has(calendar) || (!days.isEmpty && message.contains("?")) else { return [] }
        guard let first = days.first, let last = days.last else { return [[:]] }
        if days.count <= ToolGate.maxCallsPerTool { return days.map { ["from": .string(format.isoDay($0)), "to": .string(format.isoDay($0))] } }
        return [["from": .string(format.isoDay(first)), "to": .string(format.isoDay(last))]]
    }

    /// The hour or the length of one event: a list answers if that event is in it.
    static let aboutOne = #"\b(?:a\s+que\s+hora|what\s+time|cuando\s+(?:es|son|tengo)|when\s+(?:is|are|do)|cuanto\s+dura|how\s+long)\b"#
    /// What a list of titles and hours doesn't say.
    static let notInAList = #"\b(?:quien(?:es)?|whom?|donde|where|lugar|place|direccion|address|notas?|notes?|por\s+que|why|clima|weather|deberia\w*|should"#
        + #"|(?:recom|aconsej|suger|sugier|suggest|escrib|redact|traduc|translat|expli|expla|compar)\w*|write|draft)\b"#

    /// Whether the events, listed with their hours, answer the message. Used when no model's answer
    /// passed the checks. `reads` is wider: there a model still answers.
    static func isAnsweredByAList(_ message: String, titles: [String]) -> Bool {
        let text = message.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard text.firstMatch(of: try! Regex(notInAList)) == nil else { return false }
        if text.replacing(try! Regex(aboutOne), with: { _ in " " }).firstMatch(of: try! Regex(calendar)) != nil { return true }
        let said = Set(TextMatch.normalized(message).filter { $0.count >= 4 })
        return text.firstMatch(of: try! Regex(aboutOne)) != nil && titles.contains { !said.isDisjoint(with: TextMatch.normalized($0)) }
    }

    /// Local midnights, in order. A date wins over a weekday: "el viernes 13" isn't this Friday.
    static func days(in folded: String, now: Date, format: LocalFormat) -> [Date] {
        let today = format.startOfDay(now)
        let year = format.calendar.component(.year, from: now)
        var dates: [Date] = StatedDates.find(in: folded).compactMap { d in
            // Without a year, the closest one.
            (d.year.map { [$0] } ?? [year - 1, year, year + 1])
                .compactMap { format.calendar.date(from: DateComponents(year: $0, month: d.month, day: d.day)) }
                .min { abs($0.timeIntervalSince(today)) < abs($1.timeIntervalSince(today)) }
        }
        if dates.isEmpty {
            // "el 12", "el viernes 13": the next day with that number.
            let number = #"\b(?:el|dia|the|domingo|lunes|martes|miercoles|jueves|viernes|sabado|\w+day)\s+(\d{1,2})(?:st|nd|rd|th)?\b(?!\s*(?::|/|h\b|am\b|pm\b|[ap]\.))"#
            dates = folded.matches(of: try! Regex(number)).compactMap { m in
                guard let day = m.output[1].substring.flatMap({ Int($0) }), (1...31).contains(day) else { return nil }
                return (0..<62).lazy.map { format.startOfDay(today, addingDays: $0) }.first { format.calendar.component(.day, from: $0) == day }
            }
        }
        if dates.isEmpty {
            // "mañana por la mañana" is tomorrow, and "el viernes por la mañana" is only Friday.
            let text = folded.replacing(try! Regex(#"\besta\s+manana\b"#)) { _ in "hoy" }
                .replacing(try! Regex(#"\b(?:a|de|por|en)\s+la\s+manana\b"#)) { _ in " " }
            dates = StatedTimes.days(in: text, today: format.weekday(now)).map { format.startOfDay(today, addingDays: $0) }
        }
        return Array(Set(dates)).sorted()
    }
}
