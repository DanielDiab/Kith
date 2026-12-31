import Foundation

/// The days and parts of the day a sentence talks about, compared with the day of an event:
/// "no hay conflictos el miércoles" is false when the overlap is on Wednesday, and true when it is
/// on Thursday.
///
/// Days are counted from 1 January 1970, so ranges and weekdays are plain arithmetic.
struct DaysSaid {
    private enum Mention {
        case day(Int)
        case date(year: Int?, month: Int, day: Int)
        /// "El 4".
        case number(Int)
        /// Sunday 0 … Saturday 6. Any of them: which Wednesday depends on what was read.
        case weekday(Int)
    }

    private var mentions: [Mention] = []
    /// "De martes a jueves", "a partir de mañana", "hasta el viernes".
    private enum Span { case between, from, until }
    private var span: Span?
    private var parts: [Range<Int>] = []
    private let today: Int

    /// "Por la mañana", "this morning". Not "mañana", which is a day.
    private(set) var saysMorning = false
    var namesADay: Bool { !mentions.isEmpty }
    /// "Del 4 al 10 de noviembre".
    var isASpan: Bool { span == .between }

    /// Whether "there are no overlaps", said with these words, denies this one. No day named: it does.
    func denies(_ overlap: Overlap) -> Bool {
        if namesADay { return includes(overlap) && isAtThatTime(overlap) }
        return !saysMorning || isAtThatTime(overlap)
    }

    private static let weekdays: [(String, Int)] = [
        ("domingo", 0), ("lunes", 1), ("martes", 2), ("miercoles", 3), ("jueves", 4), ("viernes", 5), ("sabado", 6),
        ("sunday", 0), ("monday", 1), ("tuesday", 2), ("wednesday", 3), ("thursday", 4), ("friday", 5), ("saturday", 6),
    ]

    init(in folded: String, today: Date, timeZone: TimeZone) {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = timeZone
        let c = local.dateComponents([.year, .month, .day], from: today)
        self.today = Self.number(c.year ?? 1970, c.month ?? 1, c.day ?? 1) ?? 0

        func has(_ pattern: String) -> Bool { Text.firstMatch(pattern, in: folded) != nil }
        if has(#"\b(?:a|de|por|en)\s+la\s+manana\b|\besta\s+manana\b|\bmorning\b"#) {
            saysMorning = true
            parts.append(0..<720)
        }
        if has(#"\b(?:la|esta)\s+tarde\b|\bafternoon\b"#) { parts.append(720..<1_200) }
        if has(#"\b(?:la|esta)\s+noche\b|\b(?:evening|tonight|night)\b"#) { parts.append(1_080..<1_440) }

        var text = folded.replacing(try! Regex(#"\besta\s+(?:manana|tarde|noche)\b|\bthis\s+(?:morning|afternoon|evening)\b|\btonight\b"#)) { _ in "hoy" }
            .replacing(try! Regex(#"\b(?:a|de|por|en)\s+la\s+manana\b"#)) { _ in " " }
        // Each mention leaves a mark where it was, to read the words between two of them.
        var found: [Mention] = []
        func take(_ pattern: String, _ mention: ([String?]) -> Mention?) {
            while let m = Text.matches(pattern, in: text).first(where: { mention($0.groups) != nil }), let one = mention(m.groups) {
                text.replaceSubrange(m.range, with: " §\(Self.letter(found.count)) ")
                found.append(one)
            }
        }
        let weekday = Self.weekdays.map(\.0).joined(separator: "|")
        // "Miércoles 4 de noviembre" is one day, not any Wednesday.
        for d in FactExtractor.extract(fromFolded: text).dates {
            take(#"(?:\b(?:"# + weekday + #"),?\s+)?(?:\bel\s+)?"# + NSRegularExpression.escapedPattern(for: d.text)) { _ in .date(year: d.year, month: d.month, day: d.day) }
        }
        take(#"\b(?:el|dia|the|"# + weekday + #")\s+(\d{1,2})(?:st|nd|rd|th)?\b(?!\s*(?::|/|h\b|am\b|pm\b|[ap]\.)|\s+(?:[a-z]+\s+)?"# + FactExtractor.countNouns + ")") {
            $0[0].flatMap(Int.init).flatMap { (1...31).contains($0) ? .number($0) : nil }
        }
        let now = self.today
        take(#"\b(?:pasado\s+manana|day\s+after\s+tomorrow)\b"#) { _ in .day(now + 2) }
        take(#"\b(?:manana|tomorrow)\b"#) { _ in .day(now + 1) }
        take(#"\b(?:hoy|today)\b"#) { _ in .day(now) }
        take(#"\b("# + weekday + #")\b"#) { g in Self.weekdays.first { $0.0 == g[0] }.map { .weekday($0.1) } }
        guard !found.isEmpty else { return }

        // In the order they were said.
        mentions = Text.matches(#"§([a-z])"#, in: text).compactMap { m in m.groups[0].flatMap(Self.index).flatMap { found.indices.contains($0) ? found[$0] : nil } }
        let one = #"(?:el\s+|the\s+)?§[a-z]"#
        if mentions.count == 2 {
            let between = #"\b(?:entre|between)\s+"# + one + #"\s+(?:y|and)\s+"# + one + #"|"# + one + #"\s+(?:al?|hasta|to|through|until)\s+"# + one
            if Text.firstMatch(between, in: text) != nil { span = .between }
        } else if mentions.count == 1 {
            if Text.firstMatch(#"\b(?:a\s+partir\s+de|desde|from|starting|since)\s+"# + one, in: text) != nil { span = .from }
            if Text.firstMatch(#"\b(?:hasta|until|through)\s+"# + one, in: text) != nil { span = .until }
        }
    }

    /// Whether one of the days said is one the overlap is on.
    func includes(_ overlap: Overlap) -> Bool {
        let dates = StatedDates.find(in: overlap.when).compactMap { d in d.year.flatMap { Self.number($0, d.month, d.day) } }
        // A day this can't read counts: better a correction too many.
        guard let first = dates.first, let last = dates.last, first <= last else { return true }
        return (first...last).contains(where: includes)
    }

    private func includes(_ day: Int) -> Bool {
        switch span {
        case .between:
            let start = resolve(mentions[0], from: day - 6, near: day), end = resolve(mentions[1], from: start, near: day)
            return start <= day && day <= end
        case .from: return resolve(mentions[0], from: today, near: day) <= day
        case .until: return day <= resolve(mentions[0], from: today, near: day)
        case nil:
            return mentions.contains { m in
                if case .weekday(let w) = m { return Self.weekday(day) == w }
                return resolve(m, from: today, near: day) == day
            }
        }
    }

    /// Whether the overlap is in a part of the day the sentence names, or it names none.
    func isAtThatTime(_ overlap: Overlap) -> Bool {
        let times = Text.matches(#"\b(\d{1,2}):(\d{2})\b"#, in: overlap.when).compactMap { m in Int(m.groups[0] ?? "").flatMap { h in Int(m.groups[1] ?? "").map { h * 60 + $0 } } }
        guard !parts.isEmpty, times.count == 2, times[0] < times[1] else { return true }
        return parts.contains { $0.overlaps(times[0]..<times[1]) }
    }

    // MARK: - Days as numbers

    /// The first day on or after `from` for a weekday; the closest to `near` when the year or the
    /// month wasn't said.
    private func resolve(_ mention: Mention, from: Int, near: Int) -> Int {
        switch mention {
        case .day(let n): return n
        case .weekday(let w): return from + (w - Self.weekday(from) + 7) % 7
        case .number(let n): return (0...45).lazy.flatMap { [near - $0, near + $0] }.first { Self.dayOfMonth($0) == n } ?? Int.min
        case .date(let year, let month, let day):
            if let year { return Self.number(year, month, day) ?? Int.min }
            let y = Self.utc.component(.year, from: Date(timeIntervalSince1970: Double(near) * 86_400))
            return [y - 1, y, y + 1].compactMap { Self.number($0, month, day) }.min { abs($0 - near) < abs($1 - near) } ?? Int.min
        }
    }

    private static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    static func number(_ y: Int, _ m: Int, _ d: Int) -> Int? {
        utc.date(from: DateComponents(year: y, month: m, day: d)).map { Int(($0.timeIntervalSince1970 / 86_400).rounded(.down)) }
    }
    static func year(_ n: Int) -> Int { utc.component(.year, from: Date(timeIntervalSince1970: Double(n) * 86_400)) }
    private static func dayOfMonth(_ n: Int) -> Int { utc.component(.day, from: Date(timeIntervalSince1970: Double(n) * 86_400)) }
    /// 1 January 1970 was a Thursday.
    static func weekday(_ n: Int) -> Int { ((n + 4) % 7 + 7) % 7 }

    private static func letter(_ n: Int) -> String { String(UnicodeScalar(UInt8(97 + min(n, 25)))) }
    private static func index(_ s: String) -> Int? { s.unicodeScalars.first.map { Int($0.value) - 97 } }
}
