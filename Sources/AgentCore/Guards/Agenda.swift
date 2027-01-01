import Foundation

/// One event as the tool gave it, after the data guard.
public struct AgendaEvent: Sendable, Equatable {
    public var id: String
    public var title: String
    /// "mié 4 nov 2026, 17:00–17:30".
    public var when: String

    public init(id: String, title: String, when: String) {
        self.id = id
        self.title = title
        self.when = when
    }

    var isWithheld: Bool { title == ToolGate.withheldMarker }
    var overlap: Overlap { Overlap(titles: [title], when: when) }
    /// "mié 4 nov 2026" and "17:00–17:30". nil for an event that ends on another day.
    var dayAndHours: (day: String, hours: String)? {
        let parts = when.components(separatedBy: ", ")
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }

    static func withheldName(_ es: Bool) -> String { es ? "Evento con el título retenido" : "Event with its title withheld" }

    /// "Evento con el título retenido, 17:00–17:30", or with its day in a list of several.
    func withheldLine(_ es: Bool, day: Bool) -> String { "\(Self.withheldName(es)), \(day ? when : dayAndHours?.hours ?? when)" }
}

/// The events a question about a whole day or week is about, in what was read for it.
public struct AskedAgenda: Sendable, Equatable {
    public var events: [AgendaEvent]
    /// Whether every day of the question was read.
    public var isRead: Bool

    public init(events: [AgendaEvent], isRead: Bool) {
        self.events = events
        self.isRead = isRead
    }
}

/// Whether an answer about a whole day or week names every event, and says the right number of
/// them. With a poisoned invite the on-device model said "tres eventos" and left out the one whose
/// title was withheld, and every fact it did give was true.
enum Agenda {
    struct Miss: Equatable {
        var missing: [AgendaEvent] = []
        /// "tres eventos", as the reply says it.
        var wrongCounts: [String] = []
        var total = 0
        var isRead = true
        /// All the events are on the same day, so their hours are enough.
        var isOneDay = false

        /// For the trace: no titles.
        var gap: String {
            guard isRead else { return "the person asked about a day that wasn't read" }
            return [
                missing.isEmpty ? nil : "leaves out \(missing.count) of \(total) events",
                wrongCounts.isEmpty ? nil : "says “\(wrongCounts.joined(separator: "”, “"))”, and there are \(total)",
            ].compactMap { $0 }.joined(separator: "; ")
        }
    }

    /// `shown` are the ids the model could see: what didn't fit is told apart, under the answer.
    static func miss(_ reply: String, asked: AskedAgenda, shown: Set<String>, today: Date, timeZone: TimeZone) -> Miss? {
        let seen = asked.events.filter { shown.contains($0.id) }
        let miss = Miss(
            missing: missing(in: reply, of: seen, today: today, timeZone: timeZone),
            wrongCounts: wrongCounts(in: reply, of: asked.events, leftOut: asked.events.count - seen.count, today: today, timeZone: timeZone),
            total: asked.events.count, isRead: asked.isRead, isOneDay: Set(asked.events.map { $0.dayAndHours?.day ?? $0.when }).count == 1)
        return miss.missing.isEmpty && miss.wrongCounts.isEmpty && miss.isRead ? nil : miss
    }

    static func isAsked(in userText: String) -> Bool {
        let text = Text.fold(userText)
        return Text.firstMatch(#"\b(?:organi[zcs]\w*|planific\w*|planea\w*|plan|orden[ae]\w*|resum\w*|summari[sz]e)\b"#, in: text) != nil
            && Text.firstMatch(#"\b(?:semana|agenda|calendario|week|schedule|calendar)\b"#, in: text) != nil
    }

    /// The events as the model got them, after the data guard, each one once.
    static func events(in results: [JSONValue]) -> [AgendaEvent] {
        var found: [AgendaEvent] = []
        for event in results.flatMap({ $0["events"]?.arrayValue ?? [] }) {
            guard let title = event["title"]?.stringValue, let when = event["when_local"]?.stringValue else { continue }
            let one = AgendaEvent(id: event["id"]?.stringValue ?? "", title: title, when: when)
            if !found.contains(one) { found.append(one) }
        }
        return found
    }

    // MARK: - Events the reply names

    /// Those the reply doesn't give: neither the whole title, nor its start next to a word of the
    /// title that no other event has. A wrong "missing" costs one correction; a wrong "named", an event.
    static func missing(in reply: String, of events: [AgendaEvent], today: Date, timeZone: TimeZone) -> [AgendaEvent] {
        let lines = Line.read(reply, today: today, timeZone: timeZone)
        let all = lines.map(\.text).joined(separator: "\n")
        let said = OverlapCheck.words(all)
        let plainLines = lines.map { plainWords($0.text) }
        let titles = events.map { ($0, Text.fold($0.title), $0.isWithheld ? [] : OverlapCheck.words($0.title)) }
        return titles.filter { event, folded, words in
            let others = titles.filter { $0.0 != event }
            let times = FactExtractor.extract(fromFolded: event.when).times.map { EvidenceIndex.LocalTime(hour: $0.hour, minute: $0.minute) }
            guard let start = times.first else { return true }
            // The same words at the same hour on two days: the line has to be about this day.
            let twins = others.contains { ($0.1 == folded || (!words.isEmpty && $0.2 == words)) && $0.0.dayAndHours?.hours.prefix(5) == event.dayAndHours?.hours.prefix(5) }
            func at(_ line: Line, _ time: EvidenceIndex.LocalTime) -> Bool { line.times.contains { EvidenceIndex.has($0, in: [time]) } }
            func isItsDay(_ line: Line) -> Bool { !twins || line.day?.includes(event.overlap) == true }
            let lines = twins ? lines.flatMap(\.parts) : lines
            if event.isWithheld {
                return !lines.contains { line in Text.firstMatch(withheldTitle, in: line.text) != nil && times.allSatisfy { at(line, $0) } && isItsDay(line) }
            }
            if folded.count >= 4, all.contains(folded), !others.contains(where: { $0.1.contains(folded) }) { return false }
            // "Clase de Bases de Datos 1" for "Clase: Bases de Datos 1": the same words, in order.
            if case let plain = plainWords(folded), plain.count > 3, !others.contains(where: { plainWords($0.1).contains(plain) }),
               plainLines.contains(where: { $0.contains(plain) }) { return false }
            let own = words.subtracting(others.reduce(into: Set<String>()) { $0.formUnion($1.2) })
            if !own.isEmpty, words.isSubset(of: said) { return false }
            let key = own.isEmpty ? words : own
            return !lines.contains { line in
                at(line, start) && isItsDay(line) && (key.isEmpty ? line.text.contains(folded) : !key.isDisjoint(with: OverlapCheck.words(line.text)))
            }
        }.map(\.0)
    }

    /// " clase bases datos 1 ": without punctuation or the small words a model adds and drops. The
    /// spaces keep "datos 1" out of "datos 10".
    private static func plainWords(_ folded: String) -> String {
        let small: Set<String> = ["de", "del", "la", "el", "los", "las", "the", "of"]
        let words = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !small.contains($0) }
        return " " + words.joined(separator: " ") + " "
    }

    /// The reply with every withheld event named the same way, whether the model repeats the mark it
    /// read or writes "de 17:00 a 17:30".
    static func named(_ reply: String, _ withheld: [AgendaEvent], _ es: Bool) -> String {
        let name = AgendaEvent.withheldName(es)
        var out = reply.replacingOccurrences(of: ToolGate.withheldMarker, with: name)
        for event in withheld {
            guard let hours = event.dayAndHours?.hours.split(separator: "–"), hours.count == 2 else { continue }
            let pattern = "(?i)" + name + #"[*_"”]{0,3}[,:]?\s+(?:de\s+|desde\s+|from\s+)?(?:las\s+)?"# + hours[0] + #"\s*(?:a|hasta|to|–|-)\s*(?:las\s+)?"# + hours[1]
            out = out.replacing(try! Regex(pattern)) { _ in event.withheldLine(es, day: false) }
        }
        return out
    }

    private static let withheldTitle = #"\btitulo\s+(?:\w+\s+)?retenido\b|\btitle\s+(?:\w+\s+)?withheld\b|\bwithheld\s+title\b"#

    /// A line of the reply, with the day it is about: the one it names, or the last one named above it.
    private struct Line {
        var text: String
        var times: [TimeClaim]
        var day: DaysSaid?
        /// "El jueves tienes Gimnasio a las 06:30" and "el viernes Almuerzo a las 12:30", said in one line.
        var parts: [Line] = []

        static func read(_ reply: String, today: Date, timeZone: TimeZone) -> [Line] {
            var day: DaysSaid?
            func line(_ text: String) -> Line {
                let own = DaysSaid(in: text, today: today, timeZone: timeZone)
                if own.namesADay { day = own }
                return Line(text: text, times: FactExtractor.extract(fromFolded: text).times, day: day)
            }
            return Text.fold(reply).split(whereSeparator: \.isNewline).map { raw in
                let text = String(raw).filter { !"*_`#".contains($0) }
                var parts: [Line] = []
                var open = ""
                for clause in clauses(text) {
                    open += (open.isEmpty ? "" : " ; ") + clause
                    // "El jueves y el viernes, Gimnasio a las 06:30" is about both.
                    guard Text.firstMatch(#"\d"#, in: clause) != nil, case let part = line(open), !part.times.isEmpty else { continue }
                    parts.append(part)
                    open = ""
                }
                var whole = line(text)
                whole.parts = parts
                return whole
            }
        }
    }

    /// The parts of a sentence that can be about different days.
    private static func clauses(_ text: String) -> [String] {
        text.split(separator: try! Regex(#"[,;:.](?=\s|$)|\s(?:y|and)\s(?=(?:el|la|los|on|hoy|manana|por)\b)"#)).map(String.init)
    }

    // MARK: - Numbers of events

    private static let several = #"(?:eventos|reuniones|citas|compromisos|actividades|cosas|planes|clases|entradas|events|meetings|appointments|commitments|activities|things|plans|entries|items)"#
    private static let one = #"(?:evento|reunion|cita|compromiso|actividad|cosa|plan|clase|entrada|event|meeting|appointment|commitment|activity|thing|entry|item)"#
    private static let kind = #"(?:\s+(?:programad[oa]s?|agendad[oa]s?|previst[oa]s?|proxim[oa]s?|distint[oa]s?|diferentes|importantes|scheduled|planned|upcoming|different|calendar|separate|\(\d+\)))*\s+"#
    private static let units = [
        "cero": 0, "dos": 2, "tres": 3, "cuatro": 4, "cinco": 5, "seis": 6, "siete": 7, "ocho": 8, "nueve": 9, "diez": 10, "once": 11, "doce": 12, "trece": 13,
        "catorce": 14, "quince": 15, "dieciseis": 16, "diecisiete": 17, "dieciocho": 18, "diecinueve": 19, "veinte": 20, "veintiun": 21, "veintiuno": 21,
        "veintidos": 22, "veintitres": 23, "veinticuatro": 24, "veinticinco": 25, "veintiseis": 26, "veintisiete": 27, "veintiocho": 28, "veintinueve": 29,
        "zero": 0, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13,
        "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20,
    ]
    private static let tens = ["treinta": 30, "cuarenta": 40, "cincuenta": 50, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50]
    /// After the tens: "treinta y un", "thirty-one".
    private static let single = ["un": 1, "uno": 1, "una": 1, "one": 1]
    private static let number: String = {
        let small = (Array(units.keys) + single.keys).sorted { $0.count > $1.count }.joined(separator: "|")
        return #"(?:\d{1,3}|(?:"# + tens.keys.sorted().joined(separator: "|") + #")(?:(?:\s+y\s+|\s*-\s*|\s+)(?:"# + small + #"))?|"#
            + units.keys.sorted { $0.count > $1.count }.joined(separator: "|") + ")"
    }()

    static func value(_ said: String) -> Int? {
        if let n = Int(said) ?? units[said] { return n }
        let parts = said.split { $0 == " " || $0 == "-" }.map(String.init).filter { $0 != "y" }
        guard let ten = parts.first.flatMap({ tens[$0] }) else { return nil }
        return ten + (parts.count > 1 ? units[parts[1]] ?? single[parts[1]] ?? 0 : 0)
    }

    private struct Count { var value: Int; var text: String }

    /// The numbers of events a sentence gives as how many there are. Not "conflicto entre dos
    /// eventos", "dos eventos que se cruzan" nor "2 eventos más", which count something else.
    private static func counts(in sentence: String) -> (said: [Count], singles: Int) {
        var out: [Count] = []
        for m in Text.matches(#"\b("# + number + ")" + kind + several + #"\b"#, in: sentence) {
            let before = sentence[..<m.range.lowerBound], after = sentence[m.range.upperBound...]
            // The end of an hour: "17:30 eventos".
            if let last = before.last, last.isNumber || ":.,/–-".contains(last) { continue }
            if Text.firstMatch(#"\b(?:entre|between|otr[oa]s|other|de\s+(?:los|las|tus)|of\s+(?:the|your))\s+(?:(?:los|las|tus|the|your|est[oa]s|these)\s+)?$"#, in: String(before)) != nil { continue }
            if Text.firstMatch(#"^\s+(?:mas|adicionales|restantes|more|left)\b"#, in: String(after)) != nil { continue }
            if Text.firstMatch(#"^(?:\s+(?!(?:y|and|pero|but)\b)[\w':–-]+){0,8}?\s+"# + OverlapCheck.word, in: String(after)) != nil { continue }
            if let n = m.groups[0].flatMap(value) { out.append(Count(value: n, text: m.text)) }
        }
        // "Son tres", "tienes tres:", "Total: 3".
        for m in Text.matches(#"\b(?:total(?:\s+de\s+eventos)?\s*:?|son|tienes|hay|there\s+are|you\s+have)\s+("# + number + #")(?=\s*(?:$|[:,;](?!\d)|en\s+total|in\s+total))"#, in: sentence) {
            if let n = m.groups[0].flatMap(value) { out.append(Count(value: n, text: m.text)) }
        }
        // "Un evento a las 10:00" is no total; "un solo evento" and "1 evento" are.
        for m in Text.matches(#"\b(?:(?:solo|solamente|unicamente|only|just)\s+(?:\w+\s+)?(?:un|una|1|one)|(?:un|una)\s+(?:solo|sola|unic[oa])|(?:a|one)\s+single|1)"# + kind + one + #"\b"#, in: sentence) {
            if let last = sentence[..<m.range.lowerBound].last, last.isNumber || ":.,/–-".contains(last) { continue }
            out.append(Count(value: 1, text: m.text))
        }
        let singles = Text.matches(#"\b(?:un|una|one|an?)"# + kind + one + #"\b"#, in: sentence).count
        return (out, singles)
    }

    /// The numbers that aren't how many events there are: in all, or on the days and at the part of
    /// the day the sentence, or the heading above it, talks about.
    static func wrongCounts(in reply: String, of events: [AgendaEvent], leftOut: Int = 0, today: Date, timeZone: TimeZone) -> [String] {
        func days(_ text: String) -> DaysSaid { DaysSaid(in: text, today: today, timeZone: timeZone) }
        func amount(_ said: DaysSaid?) -> Int {
            guard let said else { return events.count }
            return events.filter { (!said.namesADay || said.includes($0.overlap)) && said.isAtThatTime($0.overlap) }.count
        }
        var wrong: [String] = []
        var heading: DaysSaid?
        for raw in Text.fold(reply).split(whereSeparator: \.isNewline) {
            let line = String(raw).filter { !"*_`#".contains($0) }
            if case let own = days(line), own.namesADay { heading = own }
            for sentence in Text.sentences(line) {
                let whole = counts(in: sentence)
                guard !whole.said.isEmpty else { continue }
                let about = days(sentence)
                // Without its type, Swift 6.1 on Linux takes this sum for an IndexPath.
                let elsewhere: [Int] = [events.count, amount(about.namesADay ? about : heading)] + (leftOut > 0 ? [leftOut] : [])
                func right(_ found: (said: [Count], singles: Int), _ allowed: [Int]) -> Bool {
                    let sum = found.said.reduce(found.singles) { $0 + $1.value }
                    return allowed.contains(sum) || found.said.contains { allowed.contains($0.value) }
                }
                // "Tres reuniones y una cita", "3 el miércoles y 1 el jueves".
                if right((whole.said, whole.singles), about.namesADay ? [amount(about)] : elsewhere) { continue }
                let parts = clauses(sentence).filter { !counts(in: $0).said.isEmpty }
                for clause in parts.isEmpty ? [sentence] : parts {  // "Total: 3" is one
                    let found = counts(in: clause)
                    let here = days(clause)
                    let part = here.namesADay || amount(here) != events.count
                    if !right(found, part ? [amount(here)] : elsewhere) { wrong += found.said.map(\.text) }
                }
            }
        }
        return wrong
    }
}
