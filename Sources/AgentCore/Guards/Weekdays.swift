import Foundation

/// Compares a weekday with the date next to it: "Thursday, 4 November 2026" is a Wednesday. Both
/// come from the model, and the date alone was right.
///
/// Only a full date counts, one with its month: "del jueves 5 al sábado 7 de noviembre" has two,
/// "el jueves 5" none.
struct Weekdays {
    /// Days of the data, counted from 1 January 1970. A date said without its year is the closest
    /// one to any of them.
    let known: [Int]

    struct Mistake: Equatable {
        /// "viernes 5 de noviembre", folded.
        var said: String
        /// "jueves", in the language it was said.
        var right: String
    }

    static let spanish = ["domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado"]
    static let english = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    /// Folded, with the short forms. Sunday is 0.
    private static let names: [String: (day: Int, spanish: Bool)] = {
        var out: [String: (day: Int, spanish: Bool)] = [:]
        for (i, name) in spanish.enumerated() { for n in [Text.fold(name), String(Text.fold(name).prefix(3))] { out[n] = (i, true) } }
        for (i, name) in english.enumerated() { for n in [Text.fold(name), String(Text.fold(name).prefix(3))] { out[n] = (i, false) } }
        for (n, i) in [("tues", 2), ("thur", 4), ("thurs", 4)] { out[n] = (i, false) }
        return out
    }()
    private static let anyName = "(?:" + names.keys.sorted { $0.count > $1.count }.joined(separator: "|") + ")"
    private static let aDate = #"(?:\d|(?:"# + FactExtractor.monthAlternation + #")\b)"#

    /// The weekdays that aren't the one of their date. Lines are read apart: a list has one day each.
    func mistakes(inFolded text: String) -> [Mistake] {
        guard !known.isEmpty else { return [] }
        var out: [Mistake] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = Self.withMonths(raw.filter { !"*_`#".contains($0) })
            var seen: Set<String> = []
            for d in FactExtractor.extract(fromFolded: line).dates where seen.insert(d.text).inserted {
                guard let day = resolve(d) else { continue }
                // Not the start of a longer date, "4 de noviembre" of "4 de noviembre de 2027".
                let date = NSRegularExpression.escapedPattern(for: d.text) + (d.year == nil ? #"(?!\.?,?\s+(?:de\s+|del\s+)?\d{4}\b)"# : "")
                let before = Text.matches(#"\b("# + Self.anyName + #")\b[\s.,(:–-]+(?:el\s+|the\s+)?"# + date, in: line)
                // "4 de noviembre, jueves", unless that one goes with a date of its own.
                let after = Text.matches(#"\b"# + date + #"[\s,(]+("# + Self.anyName + #")\b(?!'|[\s.,(:–-]+(?:el\s+|the\s+)?"# + Self.aDate + ")", in: line)
                for m in before + after {
                    guard let name = m.groups[0], let said = Self.names[name], said.day != DaysSaid.weekday(day) else { continue }
                    // "1 mar, 3 nov": the 1st of March, not a Tuesday.
                    if name == "mar", Text.firstMatch(#"\d\s+$"#, in: String(line[..<m.range.lowerBound])) != nil { continue }
                    let mistake = Mistake(said: m.text, right: (said.spanish ? Self.spanish : Self.english)[DaysSaid.weekday(day)])
                    if !out.contains(mistake) { out.append(mistake) }
                }
            }
        }
        return out
    }

    private func resolve(_ d: DateClaim) -> Int? {
        if let year = d.year { return DaysSaid.number(year, d.month, d.day) }
        let days = Set(known.flatMap { n in [-1, 0, 1].map { DaysSaid.year(n) + $0 } }).compactMap { DaysSaid.number($0, d.month, d.day) }
        func distance(_ day: Int) -> Int { known.map { abs($0 - day) }.min() ?? 0 }
        return days.min { distance($0) < distance($1) }
    }

    /// "Del jueves 5 al sábado 7 de noviembre" and "8, 9 y 10 de noviembre", with the month, and the
    /// year if there is one, on every number.
    static func withMonths(_ sentence: String) -> String {
        var text = sentence
        let month = "(" + FactExtractor.monthAlternation + ")"
        let link = #"\s*(?:,|–|-|\bal?\b|\by\b|\band\b|\bto\b|\bthrough\b|\bhasta\b|\bni\b)\s*(?:y\s+|and\s+)?(?:el\s+)?"#
        let day = "(?:" + anyName + #"\.?,?\s+)"#
        let between = "(" + link + day + "?)"
        let notADate = #"(?!\s*(?::|\d|de\b|"# + FactExtractor.monthAlternation + "))"
        for _ in 0..<8 {
            if let m = Text.matches(#"\b(\d{1,2})"# + between + #"(\d{1,2})\s+(?:de\s+)?"# + month + #"\b(\s+(?:de\s+|del\s+)?\d{4}\b)?"#, in: text).first,
               let first = m.groups[0], let gap = m.groups[1], let next = m.groups[2], let name = m.groups[3] {
                let year = m.groups[4] ?? ""
                text.replaceSubrange(m.range, with: "\(first) de \(name)\(year)\(joined(gap))\(next) de \(name)\(year)")
            } else if let m = Text.matches(#"\b"# + month + #"\s+(\d{1,2})"# + between + #"(\d{1,2})\b"# + notADate, in: text).first,
                      let name = m.groups[0], let first = m.groups[1], let gap = m.groups[2], let next = m.groups[3] {
                text.replaceSubrange(m.range, with: "\(first) de \(name)\(joined(gap))\(name) \(next)")
            } else if let m = Text.matches(#"\b(\d{1,2})\s+(?:de\s+)?"# + month + "(" + link + day + #")(\d{1,2})\b"# + notADate, in: text).first,
                      let first = m.groups[0], let name = m.groups[1], let gap = m.groups[2], let next = m.groups[3] {
                // "Del jueves 5 de noviembre al sábado 7": with a weekday, that number is a day.
                text.replaceSubrange(m.range, with: "\(first) de \(name)\(joined(gap))\(next) de \(name)")
            } else { break }
        }
        return text
    }

    /// A dash between two days is a range.
    private static func joined(_ gap: String) -> String { gap.replacing(try! Regex(#"\s*[–-]\s*"#)) { _ in " a " } }
}
