import Foundation

/// Two events that happen at the same time, as a tool found them. The titles come from a result
/// that already passed the data guard.
public struct Overlap: Codable, Sendable, Equatable {
    public var titles: [String]
    /// "mié 4 nov 2026, 15:00–15:30".
    public var when: String

    public init(titles: [String], when: String) {
        self.titles = titles
        self.when = when
    }

    /// One line, for a prompt or an answer: titles are data, so no line breaks and no essays.
    func line(_ and: String) -> String {
        let short = titles.map { t in
            let one = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return one.count > 80 && t != ToolGate.withheldMarker ? one.prefix(80) + "…" : one
        }
        return "- \(short.joined(separator: " \(and) ")): \(when)"
    }
}

/// Whether an answer tells the person about the overlaps their calendar has. The tool computes
/// them; Qwen 8B still answered "no hay conflictos" over a real one in 3 of 10 runs.
enum OverlapCheck {
    enum Miss: String {
        case denied = "says there are no overlaps, and the calendar has some"
        case leftOut = "the person asked about overlaps and the reply leaves some out"
    }

    static let word = #"(?:conflict\w*|choca(?:n|r|ndo)?\b|choqu\w*|cruza\w*|cruces?\b|crucen\b|solap\w*|traslap\w*|superp(?:on|os|uest)\w*|coincid\w*|simultane\w*"#
        + #"|al\s+mismo\s+tiempo|a\s+la\s+misma\s+hora|overlap\w*|clash\w*|double[- ]book\w*|same\s+time)"#
    /// "No hay conflictos", "ninguno de tus eventos se cruza", "libre de conflictos", "without overlaps".
    static let denial = #"(?:\b(?:no|ni|sin|ningun[oa]?|nada|nunca|cero|not|nothing|without|none|never|zero|\w+n't|free\s+of|free\s+from|libres?\s+de)\b|\b0\b)"#
        + #"(?:\s+(?!pero\b|but\b|aunque\b|sino\b)[\w']+){0,7}?\s+"# + word
    /// "Conflictos: ninguno".
    static let listedNone = word + #"[^:\n]{0,30}:\s*(?:-\s*)?(?:ningun[oa]?|no|none|cero|0|sin)\b"#
    /// "No hay otros conflictos", "salvo el miércoles, no hay conflictos": can be true next to a
    /// real one. "El jueves no hay conflictos" can be too, and `DaysSaid` compares the day.
    static let scoped = #"\b(?:otr[oa]s?|mas|demas|resto|adicional\w*|fuera\s+de|aparte|salvo|excepto|other|else|rest|more|further|additional|except|apart|besides)\b"#

    static func isAsked(in userText: String) -> Bool { Text.firstMatch(#"\b"# + word, in: Text.fold(userText)) != nil }

    static func miss(_ reply: String, overlaps: [Overlap], asked: Bool, today: Date, timeZone: TimeZone) -> (kind: Miss, overlaps: [Overlap])? {
        guard !overlaps.isEmpty else { return nil }
        let parts = segments(reply, overlaps, today: today, timeZone: timeZone)
        let all = parts.map(\.folded).joined(separator: " ")
        let missing = overlaps.filter { !isTold($0, in: parts, all: all) }
        let denied = overlaps.filter { o in parts.contains { $0.denied.contains(o) } }
        if !denied.isEmpty { return (.denied, missing.isEmpty ? denied : missing) }
        return asked && !missing.isEmpty ? (.leftOut, missing) : nil
    }

    /// The reply without the sentences that deny an overlap: what the code keeps when it has to
    /// write the overlaps itself. Removing a sentence can't add a fact.
    static func withoutDenials(_ reply: String, overlaps: [Overlap], today: Date, timeZone: TimeZone) -> String {
        segments(reply, overlaps, today: today, timeZone: timeZone).filter(\.denied.isEmpty).map(\.raw).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Reading the reply

    struct Segment {
        var raw: String
        var folded: String
        /// The overlaps this says don't exist.
        var denied: [Overlap]
        /// Says that something overlaps.
        var affirms: Bool
    }

    /// Sentences and list lines, with their punctuation and line breaks.
    static func segments(_ reply: String, _ overlaps: [Overlap], today: Date, timeZone: TimeZone) -> [Segment] {
        var raws: [String] = []
        var rest = reply[...]
        while let end = rest.firstMatch(of: try! Regex(#"\n+|[.;!?]+(?=\s|$)"#)) {
            raws.append(String(rest[..<end.range.upperBound]))
            rest = rest[end.range.upperBound...]
        }
        if !rest.isEmpty { raws.append(String(rest)) }
        // "Conflictos:" and "- Ninguno" on the next line are one statement.
        var joined: [String] = []
        for raw in raws {
            let heading = joined.last.map { plain($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            if heading.hasSuffix(":"), Text.firstMatch(word, in: heading) != nil,
               Text.firstMatch(#"^\s*(?:-\s*)?(?:ningun[oa]?|no|none|cero|0|sin)\b"#, in: plain(raw)) != nil {
                joined[joined.count - 1] += raw
            } else {
                joined.append(raw)
            }
        }
        return joined.map { raw in
            let text = plain(raw)
            // "No olvides que se cruzan" and "no puedo mover el conflicto" deny nothing.
            let quiet = text.replacing(try! Regex(#"\b(?:no\s+(?:olvid\w+|pierd\w+|solo|puedo|podr\w+|es\s+el\s+unic\w+)|(?:don't|not)\s+(?:forget|only)|can't|cannot)\b"#)) { _ in " " }
            let denials = Text.matches(denial, in: quiet).map(\.range) + Text.matches(listedNone, in: quiet).map(\.range)
            let left = denials.isEmpty ? quiet : quiet.replacing(try! Regex(denial)) { _ in " " }.replacing(try! Regex(listedNone)) { _ in " " }
            var denied: [Overlap] = []
            if !denials.isEmpty, Text.firstMatch(scoped, in: text) == nil {
                let said = DaysSaid(in: text, today: today, timeZone: timeZone)
                denied = overlaps.filter(said.denies)
            }
            return Segment(
                raw: raw, folded: text, denied: denied,
                affirms: Text.firstMatch(#"\b"# + word, in: left) != nil)
        }
    }

    private static func plain(_ s: String) -> String { Text.fold(s).filter { $0 != "*" && $0 != "_" && $0 != "`" && $0 != "#" } }

    /// Both events named around a sentence that says there is an overlap; or its two times there,
    /// with the events named anywhere else in the reply.
    private static func isTold(_ overlap: Overlap, in parts: [Segment], all: String) -> Bool {
        let times = Text.matches(#"\d{1,2}:\d{2}"#, in: overlap.when).map(\.text)
        return parts.indices.contains { i in
            guard parts[i].affirms else { return false }
            let near = parts[max(0, i - 1)...min(parts.count - 1, i + 5)].map(\.folded).joined(separator: " ")
            return names(overlap, in: near) || (!times.isEmpty && times.allSatisfy(near.contains) && names(overlap, in: all))
        }
    }

    /// A title counts as named by one of the words that tell it apart from the other: "la
    /// entrevista", "Laura" for "Reunión con Laura" against "Reunión con Mateo".
    private static func names(_ overlap: Overlap, in text: String) -> Bool {
        let said = words(text)
        let titles = overlap.titles.filter { $0 != ToolGate.withheldMarker }.map(words)
        return titles.enumerated().allSatisfy { i, title in
            let others = titles.enumerated().filter { $0.offset != i }.reduce(into: Set<String>()) { $0.formUnion($1.element) }
            let own = title.subtracting(others)
            return title.isEmpty || !(own.isEmpty ? title : own).isDisjoint(with: said)
        }
    }

    static func words(_ s: String) -> Set<String> {
        Set(Text.fold(s).split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 4 })
    }
}

/// "Organiza mi semana y dime si hay conflictos" asks for two things. `OverlapCheck` looks after the
/// overlaps; this, after the week.
enum Agenda {
    static func isAsked(in userText: String) -> Bool {
        let text = Text.fold(userText)
        return Text.firstMatch(#"\b(?:organi[zcs]\w*|planific\w*|planea\w*|plan|orden[ae]\w*|resum\w*|summari[sz]e)\b"#, in: text) != nil
            && Text.firstMatch(#"\b(?:semana|agenda|calendario|week|schedule|calendar)\b"#, in: text) != nil
    }

    /// The events as the model got them, after the data guard, each one once.
    static func events(in results: [JSONValue]) -> [Overlap] {
        var found: [Overlap] = []
        for event in results.flatMap({ $0["events"]?.arrayValue ?? [] }) {
            guard let title = event["title"]?.stringValue, let when = event["when_local"]?.stringValue else { continue }
            let one = Overlap(titles: [title], when: when)
            if !found.contains(one) { found.append(one) }
        }
        return found
    }

    /// Those the reply doesn't give: neither the whole title, nor both its times next to part of it.
    /// Saying one twice is better than leaving one out.
    static func unsaid(in reply: String, results: [JSONValue], told: [String] = []) -> [Overlap] {
        let lines = Text.fold(reply).split(separator: "\n").map(String.init)
        let said = OverlapCheck.words(reply)
        return events(in: results).filter { event in
            if event.titles[0] != ToolGate.withheldMarker, told.contains(event.titles[0]) { return false }
            let title = OverlapCheck.words(event.titles[0])
            if event.titles[0] != ToolGate.withheldMarker, !title.isEmpty, title.isSubset(of: said) { return false }
            let times = Text.matches(#"\d{1,2}:\d{2}"#, in: event.when).map(\.text)
            return times.isEmpty || !lines.contains { line in
                times.allSatisfy(line.contains) && (title.isEmpty || !title.isDisjoint(with: OverlapCheck.words(line)))
            }
        }
    }
}
