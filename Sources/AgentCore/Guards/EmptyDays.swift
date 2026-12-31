import Foundation

/// The days a tool read and found nothing on: "el 8 de noviembre no hay eventos" is true, though 8
/// November is in no event.
///
/// It backs such a date only in three places, and any word it doesn't know turns it down, so an
/// event, a name or an hour next to the date is rejected as before:
/// - a sentence that says there is nothing that day, over days that are all empty;
/// - that day as a heading, with that sentence under it;
/// - "tu semana del 4 al 10 de noviembre", when everything that was read falls inside.
struct EmptyDays {
    private var ranges: [ClosedRange<Int>] = []
    /// When the events that were read are, as the tool says it.
    private var busy: [Overlap] = []
    private let today: Date
    private let timeZone: TimeZone

    init(_ results: [JSONValue], today: Date, timeZone: TimeZone) {
        (self.today, self.timeZone) = (today, timeZone)
        for result in results {
            for event in result["events"]?.arrayValue ?? [] {
                if let when = event["when_local"]?.stringValue { busy.append(Overlap(titles: [], when: when)) }
            }
            // An event that didn't fit could be on any of the days after.
            guard result["events"] != nil, (result["left_out"]?["events"]?["count"]?.intValue ?? 0) == 0,
                  let read = result["range_local"]?.stringValue else { continue }
            let facts = FactExtractor.extract(fromFolded: Text.fold(read))
            let days = facts.dates.compactMap { d in d.year.flatMap { DaysSaid.number($0, d.month, d.day) } }
            guard days.count == 2, facts.times.count == 2 else { continue }
            // Only whole days.
            let first = facts.times[0].hour == 0 && facts.times[0].minute == 0 ? days[0] : days[0] + 1
            let last = facts.times[1].hour == 23 && facts.times[1].minute == 59 ? days[1] : days[1] - 1
            if first <= last { ranges.append(first...last) }
        }
    }

    func backs(_ claim: DateClaim, inFolded text: String) -> Bool {
        guard !ranges.isEmpty, wasRead(claim) else { return false }
        let lines = text.split(separator: "\n").map { $0.filter { !"*_`#|".contains($0) }.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let date = #"\b"# + NSRegularExpression.escapedPattern(for: claim.text)
        var said = 0
        for (i, line) in lines.enumerated() {
            for sentence in Text.sentences(line) where Text.firstMatch(date, in: sentence) != nil {
                said += 1
                let next = i + 1 < lines.count ? lines[i + 1] : nil
                let ok = Self.isHeading(line) ? next.map { Self.startsWithADate($0) || (isEmpty(line + " " + $0) && nothingListed(after: i + 1, lines)) } ?? false
                    : (isEmpty(sentence) && nothingListed(after: i, lines)) || introducesTheWeek(sentence)
                if !ok { return false }
            }
        }
        return said > 0
    }

    // MARK: - Reading a sentence

    private static let events = #"(?:eventos?|reunion(?:es)?|citas?|compromisos?|actividad(?:es)?|planes|clases?|events?|meetings?|appointments?|plans?|activit(?:y|ies)|commitments?)"#
    private static let anyEvents = events + #"(?:\s+(?:ni|o|or|nor)\s+"# + events + ")*"
    private static let nothing = [
        #"\bno\s+(?:hay|tienes?|aparecen?|figuran?|se\s+encontraron)\s+(?:ningun[oa]?\s+)?(?:nada|"# + anyEvents + ")",
        #"\b(?:sin|ningun[oa]?)\s+(?:ningun[oa]?\s+)?"# + anyEvents, #"\bnada\b"#, #"\bningun[oa]\b"#, #"\b(?:libres?|vaci[oa]s?|despejad[oa]s?)\b"#,
        #"\b(?:(?:there\s+are|you\s+have)\s+)?no\s+(?:scheduled\s+|planned\s+)?"# + anyEvents, #"\b(?:(?:there\s+is|there's|you\s+have)\s+)?nothing\b"#,
        #"\b(?:you\s+)?(?:don't|do\s+not)\s+have\s+(?:anything|any\s+(?:scheduled\s+|planned\s+)?"# + anyEvents + ")", #"\b(?:free|empty|none)\b"#,
    ].joined(separator: "|")
    private static let weekdays = ["domingo", "lunes", "martes", "miercoles", "jueves", "viernes", "sabado", "sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let filler: Set<String> = Set(weekdays + """
        el la los las en tu tus su para de del al a y e o por dia dias semana fecha fechas calendario agenda horario programado programada programados programadas
        agendado agendada agendados agendadas previsto prevista previstos previstas estas esta estan completamente totalmente ahora todo tampoco tambien entre desde hasta
        the on in for your you are is and or to from day days week date dates calendar schedule scheduled planned at all of between through until completely also so far
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let introduction: Set<String> = filler.union("""
        aqui tienes te muestro resumen eventos evento organizada organizado esto es lo que here what have here's s events event summary overview this
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static func leftover(_ text: String, dropping patterns: [String] = []) -> Set<String> {
        var rest = text
        for date in FactExtractor.extract(fromFolded: rest).dates.sorted(by: { $0.text.count > $1.text.count }) { rest = rest.replacingOccurrences(of: date.text, with: " ") }
        for pattern in patterns { rest = rest.replacing(try! Regex(pattern)) { _ in " " } }
        return Set(rest.split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init))
    }

    /// Says there is nothing, says nothing else, and it is so for every day it names.
    private func isEmpty(_ sentence: String) -> Bool {
        let text = Self.withMonths(sentence)
        guard Text.firstMatch(Self.nothing, in: text) != nil, Self.leftover(text, dropping: [Self.nothing]).isSubset(of: Self.filler), weekdaysAreRight(text) else { return false }
        let days = DaysSaid(in: text, today: today, timeZone: timeZone)
        return FactExtractor.extract(fromFolded: text).dates.allSatisfy(wasRead) && !busy.contains(where: days.includes)
    }

    /// "Tu semana del 4 al 10 de noviembre:". What follows is the whole list, so all of it has to
    /// be in that range.
    private func introducesTheWeek(_ sentence: String) -> Bool {
        let text = Self.withMonths(sentence)
        let days = DaysSaid(in: text, today: today, timeZone: timeZone)
        return days.isASpan && !busy.isEmpty && busy.allSatisfy(days.includes) && Self.leftover(text).isSubset(of: Self.introduction)
    }

    private static func isHeading(_ line: String) -> Bool {
        !FactExtractor.extract(fromFolded: line).dates.isEmpty && leftover(line).isSubset(of: Set(weekdays + ["el", "the", "on"]))
    }

    private static func startsWithADate(_ line: String) -> Bool {
        FactExtractor.extract(fromFolded: line).dates.contains { d in
            line.range(of: d.text).map { leftover(String(line[..<$0.lowerBound])).isSubset(of: Set(weekdays + ["el", "the", "on"])) } ?? false
        }
    }

    /// "8 de noviembre: libre" and, under it, "- Almuerzo con Mateo" puts the lunch on that day.
    private func nothingListed(after i: Int, _ lines: [String]) -> Bool {
        for line in lines.dropFirst(i + 1) {
            guard Text.firstMatch(#"^(?:[-•+]|\d+[.)])\s"#, in: line) != nil, FactExtractor.extract(fromFolded: line).dates.isEmpty,
                  Self.leftover(line).isDisjoint(with: Self.weekdays) else { return true }
            if !Self.leftover(line, dropping: [Self.nothing]).isSubset(of: Self.filler) { return false }
        }
        return true
    }

    // MARK: - Days

    private func wasRead(_ d: DateClaim) -> Bool {
        ranges.contains { range in
            let years = d.year.map { [$0] } ?? [range.lowerBound, range.upperBound].map(DaysSaid.year)
            return years.contains { DaysSaid.number($0, d.month, d.day).map(range.contains) ?? false }
        }
    }

    /// "El viernes 8 de noviembre", when it is a Sunday.
    private func weekdaysAreRight(_ text: String) -> Bool {
        let names = Self.weekdays.joined(separator: "|")
        return FactExtractor.extract(fromFolded: text).dates.allSatisfy { d in
            let date = NSRegularExpression.escapedPattern(for: d.text)
            let said = Text.matches(#"\b("# + names + #"),?\s+(?:el\s+|the\s+)?"# + date + "|" + date + #"[\s,(]+("# + names + #")\b(?!\s+(?:el\s+)?\d)"#, in: text)
                .compactMap { ($0.groups[0] ?? $0.groups[1]).flatMap(Self.weekdays.firstIndex) }.map { $0 % 7 }
            guard !said.isEmpty else { return true }
            let years = d.year.map { [$0] } ?? ranges.flatMap { [DaysSaid.year($0.lowerBound), DaysSaid.year($0.upperBound)] }
            return years.compactMap { DaysSaid.number($0, d.month, d.day) }.contains { n in ranges.contains { $0.contains(n) } && said.allSatisfy { $0 == DaysSaid.weekday(n) } }
        }
    }

    /// "Del 4 al 10 de noviembre" and "8, 9 y 10 de noviembre", with the month on every number.
    private static func withMonths(_ sentence: String) -> String {
        var text = sentence
        let month = "(" + FactExtractor.monthAlternation + ")"
        let between = #"(\s*(?:,|–|-|\bal?\b|\by\b|\band\b|\bto\b|\bthrough\b|\bhasta\b|\bni\b)\s*(?:el\s+)?)"#
        for _ in 0..<8 {
            if let m = Text.matches(#"\b(\d{1,2})"# + between + #"(\d{1,2})\s+(?:de\s+)?"# + month + #"\b"#, in: text).first(where: { !$0.text.contains("§") }),
               let day = m.groups[0], let gap = m.groups[1], let next = m.groups[2], let name = m.groups[3] {
                text.replaceSubrange(m.range, with: "\(day) de \(name)\(joined(gap))\(next) de \(name)")
            } else if let m = Text.matches(#"\b"# + month + #"\s+(\d{1,2})"# + between + #"(\d{1,2})\b(?!\s*(?::|\d|de\b|"# + FactExtractor.monthAlternation + "))", in: text).first,
                      let name = m.groups[0], let day = m.groups[1], let gap = m.groups[2], let next = m.groups[3] {
                text.replaceSubrange(m.range, with: "\(day) de \(name)\(joined(gap))\(name) \(next)")
            } else { break }
        }
        return text
    }
    private static func joined(_ gap: String) -> String { gap.contains("–") || gap.contains("-") ? " a " : gap }
}
