import Foundation

/// Clock times the person stated in their message: "de 7 a 8", "a las 10:30", "7 pm",
/// "from 9 to 10". A proposed event is checked against them before it is held, so a model
/// that turns "de 7 a 8" into 07:00–09:00 is told to fix it instead of putting the wrong
/// event on the confirmation card.
struct StatedTimes: Equatable {
    struct Time: Equatable {
        var hour: Int
        var minute: Int
        /// "7" without am/pm could be 07:00 or 19:00.
        var ambiguous: Bool

        func matches(hour h: Int, minute m: Int) -> Bool {
            guard m == minute else { return false }
            return h == hour || (ambiguous && hour < 12 && h == hour + 12)
        }

        var label: String {
            let base = String(format: "%02d:%02d", hour, minute)
            return ambiguous && hour < 12 ? "\(base) (or \(String(format: "%02d:%02d", hour + 12, minute)))" : base
        }
    }

    /// "de 7 a 8": both ends.
    var range: (start: Time, end: Time)?
    /// Every other time mentioned ("a las 7", "10:30").
    var times: [Time] = []
    /// "hasta las 3", when the start was said apart from it or not at all.
    var end: Time?
    /// "por dos horas", "media hora", "for 45 minutes".
    var minutes: Int?

    var isEmpty: Bool { range == nil && times.isEmpty && end == nil && minutes == nil }

    /// Days the person named, as offsets from today: "hoy" 0, "mañana" 1, "el viernes" from a
    /// Wednesday 2. A weekday that is today could mean today or a week later, so both count.
    static func days(in message: String, today weekday: Int) -> Set<Int> {
        let text = " " + message.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .map { $0.isLetter ? $0 : " " } + " "
        var out: Set<Int> = []
        if text.contains(" pasado manana ") { out.insert(2) } else if text.contains(" manana ") || text.contains(" tomorrow ") { out.insert(1) }
        if text.contains(" hoy ") || text.contains(" today ") || text.contains(" tonight ") || text.contains(" esta noche ") { out.insert(0) }
        // Calendar weekday numbers: Sunday 1 … Saturday 7.
        let names: [(Int, [String])] = [
            (1, ["domingo", "sunday"]), (2, ["lunes", "monday"]), (3, ["martes", "tuesday"]), (4, ["miercoles", "wednesday"]),
            (5, ["jueves", "thursday"]), (6, ["viernes", "friday"]), (7, ["sabado", "saturday"]),
        ]
        for (n, words) in names where words.contains(where: { text.contains(" \($0) ") }) {
            let ahead = (n - weekday + 7) % 7
            out.insert(ahead)
            if ahead == 0 { out.insert(7) }
        }
        return out
    }

    static func == (a: StatedTimes, b: StatedTimes) -> Bool {
        a.times == b.times && a.range?.start == b.range?.start && a.range?.end == b.range?.end
            && a.end == b.end && a.minutes == b.minutes
    }

    static let clock = #"(\d{1,2})(?:[:h](\d{2}))?\s*(a\.?\s?m\.?|p\.?\s?m\.?)?"#

    static func parse(_ message: String) -> StatedTimes {
        let folded = message.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        var out = StatedTimes()
        out.minutes = duration(in: folded)
        var text = clockText(folded)
        // Not "de 2 a 3 horas" or "de 4 a 6 personas".
        let after = #"(?!\d)(?!\s*(?:horas?|hours?|hrs?|h|min\w*|personas|people)\b)"#
        let before = #"(?:^|[^\d/:.\-])"#
        let ranges = [
            #"\b(?:de|desde|from|entre|between)\s+(?:las?\s+)?"# + clock + #"\s*(?:a|hasta|to|y|and|-|–)\s*(?:las?\s+)?"# + clock + after,
            // Without "de" the first number must look like a time ("9:00 a 10:30", "1pm to 3"):
            // "el viernes 6 a las 3" is a date and a time.
            before + #"(?=\d{1,2}(?:[:h]\d{2}|\s*[ap]\.?\s?m))"# + clock + #"\s*(?:a|hasta|to|until|-|–)\s*(?:las?\s+)?"# + clock + after,
            // "1-3pm", and "7 a 8" when nothing after it could be what is being counted.
            before + clock + #"\s*(?:a|to|-|–)\s*(?=\d{1,2}(?::\d{2})?\s*[ap]\.?\s?m)"# + clock + after,
            before + clock + #"\s*(?:a|to|-|–)\s*"# + clock
                + #"(?=\s*(?:$|[.,;!?)]|(?:el|on|con|with|hoy|manana|today|tomorrow|this|next|este)\b))"#,
        ]
        if let m = ranges.lazy.compactMap({ text.firstMatch(of: try! Regex($0)) }).first(where: { time($0, 1) != nil && time($0, 4) != nil }),
           let start = time(m, 1), var end = time(m, 4) {
            // "de 7 a 8 pm": the meridiem written once applies to both ends.
            var start = start
            if start.ambiguous, !end.ambiguous, end.hour >= 12, start.hour < 12, start.hour + 12 <= end.hour {
                start.hour += 12
                start.ambiguous = false
            }
            if end.ambiguous, !start.ambiguous, start.hour >= 12, end.hour < 12 { end.hour += 12; end.ambiguous = false }
            out.range = (start, end)
            return out
        }
        // Read first and taken out, so "termina a las 3" isn't also a possible start.
        let ending = #"\b(?:hasta|until|till|termin\w*|acab\w*|end(?:s|ing)?)\s+(?:a\s+|at\s+)?(?:las?\s+)?"# + clock + after
        if let m = text.firstMatch(of: try! Regex(ending)), let t = time(m, 1) {
            out.end = t
            text.removeSubrange(m.range)
        }
        let single = [
            #"\b(?:a\s+las?|a\s+la|at|desde\s+las?)\s+"# + clock + #"(?!\d)"#,
            #"\b(\d{1,2}):(\d{2})\s*(a\.?\s?m\.?|p\.?\s?m\.?)?"#,
            #"\b(\d{1,2})()\s*(a\.?\s?m\.?|p\.?\s?m\.?)(?=\W|$)"#,
        ]
        for p in single {
            for m in text.matches(of: try! Regex(p)) {
                if let t = time(m, 1), !out.times.contains(t) { out.times.append(t) }
            }
        }
        return out
    }

    /// When the event ends, if the person said so: the first such time after `start`.
    func statedEnd(after start: Date, format: LocalFormat) -> Date? {
        if let end = range?.end ?? end {
            let hours = end.ambiguous && end.hour < 12 ? [end.hour, end.hour + 12] : [end.hour]
            let candidates = [0, 1].flatMap { day in
                hours.map { format.startOfDay(start, addingDays: day).addingTimeInterval(Double($0 * 3600 + end.minute * 60)) }
            }
            return candidates.filter { $0 > start }.min()
        }
        return minutes.map { start.addingTimeInterval(Double($0) * 60) }
    }

    // MARK: Words

    static let numbers: [(String, Int)] = [
        ("cuarenta y cinco", 45), ("forty-five", 45), ("forty five", 45), ("una", 1), ("un", 1), ("one", 1), ("an", 1), ("a", 1),
        ("dos", 2), ("two", 2), ("tres", 3), ("three", 3), ("cuatro", 4), ("four", 4), ("cinco", 5), ("five", 5), ("seis", 6), ("six", 6),
        ("siete", 7), ("seven", 7), ("ocho", 8), ("eight", 8), ("nueve", 9), ("nine", 9), ("diez", 10), ("ten", 10), ("once", 11),
        ("eleven", 11), ("doce", 12), ("twelve", 12), ("quince", 15), ("fifteen", 15), ("veinte", 20), ("twenty", 20), ("treinta", 30),
        ("thirty", 30), ("cuarenta", 40), ("forty", 40), ("cincuenta", 50), ("fifty", 50), ("sesenta", 60), ("sixty", 60),
        ("noventa", 90), ("ninety", 90),
    ]

    /// Clock times the way `clock` reads them: "de una a tres" is "de 1 a 3", "7 y media" is
    /// "7:30", "3 de la tarde" is "3 pm".
    static func clockText(_ folded: String) -> String {
        var text = folded
        for (word, n) in numbers where n <= 12 && !["un", "an", "a"].contains(word) {
            // "once" is eleven in Spanish and an adverb in English.
            let lead = word == "once" ? #"\b(las\s+|de\s+|a\s+)"# : #"\b()"#
            text = text.replacing(try! Regex(lead + word + #"\b"#)) { "\($0.output[1].substring ?? "")\(n)" }
        }
        text = text.replacing(try! Regex(#"\b(\d{1,2})\s+y\s+(media|cuarto)\b"#)) {
            "\($0.output[1].substring ?? ""):\($0.output[2].substring == "media" ? "30" : "15")"
        }
        let part = #"\b(\d{1,2})(:\d{2})?\s+(?:de\s+la|por\s+la|in\s+the)\s+(manana|tarde|noche|morning|afternoon|evening)\b"#
        return text.replacing(try! Regex(part)) { m in
            let hour = m.output[1].substring ?? "", when = m.output[3].substring ?? ""
            let morning = when == "manana" || when == "morning" || (when == "noche" && hour == "12")
            return "\(hour)\(m.output[2].substring ?? "") \(morning ? "am" : "pm")"
        }
    }

    /// How long the person said it lasts, in minutes. "En dos horas" and "10 minutos antes"
    /// say when, not how long, and are skipped.
    static func duration(in folded: String) -> Int? {
        let n = #"(\d{1,3}(?:[.,]\d{1,2})?|"# + numbers.map(\.0).joined(separator: "|") + ")"
        func value(_ s: Substring?) -> Double? {
            guard let s else { return nil }
            return Double(s.replacingOccurrences(of: ",", with: ".")) ?? numbers.first { $0.0 == s }.map { Double($0.1) }
        }
        typealias Match = Regex<AnyRegexOutput>.Match
        let forms: [(String, (Match) -> Double?)] = [
            (#"\b(?:tres\s+cuartos\s+de\s+hora|three\s+quarters\s+of\s+an\s+hour)\b"#, { _ in 45 }),
            (#"\b(?:cuarto\s+de\s+hora|quarter\s+of\s+an\s+hour)\b"#, { _ in 15 }),
            (#"\b"# + n + #"\s+(?:y\s+media|and\s+a\s+half)\s+(?:horas|hours)\b"#, { value($0.output[1].substring).map { $0 * 60 + 30 } }),
            (#"\b(?:media\s+hora|half\s+an\s+hour|half[\s-]hour)\b"#, { _ in 30 }),
            (#"\b(?:"# + n + #"[\s-]+)?(?:hora|horas|hour|hours)\s+(?:y|and)\s+(media|a\s+half|cuarto|a\s+quarter)\b"#, { m in
                let extra = m.output[2].substring.map { $0.hasSuffix("media") || $0.hasSuffix("half") ? 30.0 : 15.0 } ?? 0
                return (value(m.output[1].substring) ?? 1) * 60 + extra
            }),
            (#"\b"# + n + #"[\s-]*(?:horas?|hours?|hrs?|h)\s*(?:y\s+|and\s+)?"# + n + #"[\s-]*(?:minutos?|minutes?|mins?|m)\b"#, { m in
                value(m.output[1].substring).flatMap { h in value(m.output[2].substring).map { h * 60 + $0 } }
            }),
            (#"\b(\d{1,2})h(\d{2})\b"#, { m in value(m.output[1].substring).flatMap { h in value(m.output[2].substring).map { h * 60 + $0 } } }),
            (#"\b"# + n + #"[\s-]*(?:horas?|hours?|hrs?)\b"#, { value($0.output[1].substring).map { $0 * 60 } }),
            // "15h" is more likely three in the afternoon than fifteen hours.
            (#"\b(\d{1,2})\s?h\b"#, { value($0.output[1].substring).flatMap { $0 <= 6 ? $0 * 60 : nil } }),
            (#"\b"# + n + #"[\s-]*(?:minutos?|minutes?|mins?)\b"#, { value($0.output[1].substring) }),
        ]
        let when = try! Regex(#"(?:^|\s)(?:en|dentro\s+de|in|within|cada|every|hace|a\s+las?|at|desde\s+las?|hasta\s+las?|de\s+las)\s*$"#)
        let relative = try! Regex(#"^\s*(?:antes|despues|mas\s+tarde|before|after|later|earlier|ago)\b"#)
        for (pattern, read) in forms {
            for m in folded.matches(of: try! Regex(pattern)) {
                if folded[..<m.range.lowerBound].firstMatch(of: when) != nil || folded[m.range.upperBound...].firstMatch(of: relative) != nil { continue }
                if let minutes = read(m), (5...1440).contains(minutes) { return Int(minutes.rounded()) }
            }
        }
        return nil
    }

    /// Reads hour, minute and meridiem from three capture groups starting at `first`.
    private static func time(_ m: Regex<AnyRegexOutput>.Match, _ first: Int) -> Time? {
        func group(_ i: Int) -> String? { m.output[i].substring.map(String.init).flatMap { $0.isEmpty ? nil : $0 } }
        guard let h = group(first).flatMap(Int.init) else { return nil }
        let minute = group(first + 1).flatMap(Int.init) ?? 0
        guard (0...23).contains(h), (0...59).contains(minute) else { return nil }
        let marker = group(first + 2)?.filter(\.isLetter) ?? ""
        var hour = h
        if marker == "pm", hour < 12 { hour += 12 }
        if marker == "am", hour == 12 { hour = 0 }
        return Time(hour: hour, minute: minute, ambiguous: marker.isEmpty && hour <= 12)
    }
}
