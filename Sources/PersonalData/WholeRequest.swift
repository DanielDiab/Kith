import AgentCore
import Foundation

/// Whether an event is everything a message asked for, so the answer needs no model.
///
/// It errs toward "no": every word of the message has to be accounted for by the held event
/// (its title, its place, its day and hours) or be one that asks for nothing ("por favor").
/// Anything else, such as "y dime si hay conflictos", a second event, "todos los viernes" or a
/// person the title left out, means a model answers, as it did before.
enum WholeRequest {
    static let verbs: Set<String> = [
        "crea", "creame", "crear", "agenda", "agendame", "agendar", "programa", "programame", "programar", "anade", "anadir", "agrega",
        "agregame", "agregar", "pon", "ponme", "apunta", "apuntame", "create", "add", "schedule", "book", "put",
    ]
    static let filler: Set<String> = [
        "a", "al", "la", "las", "el", "lo", "un", "una", "de", "del", "desde", "hasta", "en", "por", "para", "con", "mi", "me",
        "the", "an", "at", "on", "in", "from", "to", "until", "for", "with", "my",
        "por", "favor", "porfa", "please", "hola", "hi", "hello", "hey", "gracias", "thanks", "kith", "puedes", "podrias", "can", "could", "you",
        "evento", "event", "calendario", "calendar",
    ]
    /// Units and parts of the day. The hours themselves are checked against the event.
    static let clock: Set<String> = [
        "am", "pm", "h", "hs", "hrs", "hr", "min", "mins", "hora", "horas", "hour", "hours", "minuto", "minutos", "minute", "minutes",
        "tarde", "noche", "morning", "afternoon", "evening", "tonight",
    ]
    static let days: Set<String> = [
        "hoy", "manana", "este", "esta", "today", "tomorrow", "this", "domingo", "lunes", "martes", "miercoles", "jueves", "viernes", "sabado",
        "sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday",
    ]

    static func isOnly(_ event: EventDraft, in message: String, format: LocalFormat, now: Date) -> Bool {
        let stated = StatedTimes.parse(message)
        // Without a stated hour the model chose it, and has to say so.
        guard stated.range != nil || stated.times.count == 1 else { return false }
        let today = StatedTimes.days(in: message, today: format.weekday(now))
        guard today.count <= 1 || today == [0, 7] else { return false }

        var text = message.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        text = text.replacing(try! Regex(#"\b([ap])\.\s?m\b\.?"#)) { "\($0.output[1].substring ?? "")m" }
        text = text.replacing(try! Regex(#"\bpasado\s+manana\b"#)) { _ in " manana " }
        text = text.replacing(try! Regex(#"\b(\d{1,2})(am|pm|h|min)\b"#)) { "\($0.output[1].substring ?? "") \($0.output[2].substring ?? "")" }
        let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let named = Set(TextMatch.normalized(event.title) + TextMatch.normalized(event.location ?? ""))
        // Nor may the event say anything the person didn't.
        guard !named.isEmpty, named.isSubset(of: Set(words)) else { return false }

        let numbers = Self.numbers(of: event, format: format)
        let rest = words.enumerated().filter { !named.contains($0.element) }
        guard rest.filter({ verbs.contains($0.element) }).count == 1 else { return false }
        return rest.allSatisfy { i, word in
            if verbs.contains(word) || filler.contains(word) || clock.contains(word) || days.contains(word) { return true }
            if word == "media" || word == "cuarto" || word == "half" || word == "quarter" { return true }
            // "la 1 y media", "una hora y 15 minutos": never "y" before anything else.
            if word == "y" || word == "and" {
                let next = i + 1 < words.count ? words[i + 1] : ""
                return ["media", "cuarto", "half", "quarter"].contains(next) || Self.number(next).map(numbers.contains) == true
            }
            return Self.number(word).map(numbers.contains) ?? false
        }
    }

    private static func number(_ word: String) -> Int? {
        Int(word) ?? StatedTimes.numbers.first { $0.0 == word }?.1
    }

    /// Every number the message may use to describe this event.
    private static func numbers(of event: EventDraft, format: LocalFormat) -> Set<Int> {
        let (sh, sm) = format.hourMinute(event.start)
        let (eh, em) = format.hourMinute(event.end)
        let minutes = Int(event.end.timeIntervalSince(event.start) / 60)
        var out: Set<Int> = [sm, em, minutes, minutes / 60, minutes % 60, format.calendar.component(.day, from: event.start)]
        for h in [sh, eh] { out.formUnion([h, h % 12 == 0 ? 12 : h % 12]) }
        return out
    }
}
