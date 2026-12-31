import Foundation

/// How long the overlaps last, worked out from what the calendar tool found: "se cruzan durante 30
/// minutos" is true when they share 15:00–15:30, though no result says 30.
///
/// It only backs a length said of an overlap. "La entrevista dura 30 minutos" is about the event,
/// and stays rejected even when an overlap of hers lasts that long.
struct OverlapLength {
    private var found: [(minutes: Double, start: String, end: String)] = []

    init(_ results: [JSONValue]) {
        for when in results.flatMap({ $0["overlaps"]?.arrayValue ?? [$0] }).compactMap({ $0["overlap_local"]?.stringValue }) {
            let times = Text.matches(#"\b(\d{1,2}):(\d{2})\b"#, in: when)
            let clock = times.compactMap { t in Int(t.groups[0] ?? "").flatMap { h in Int(t.groups[1] ?? "").map { h * 60 + $0 } } }
            // Over midnight there are two dates; those aren't backed.
            guard clock.count == 2, clock[0] < clock[1] else { continue }
            found.append((Double(clock[1] - clock[0]), times[0].text, times[1].text))
        }
    }

    private static let noun = #"\b(?:conflictos?|conflicts?|cruces?|choques?|superposicion(?:es)?|solapamientos?|solapes?|traslap[eo]s?|coincidencias?|overlaps?|clash)\b"#
    private static let verb = #"\b(?:(?:cruza|solapa|traslapa|superpone|coincide|choca)\w*|overlap\w*|clash\w*)\b"#
    private static let about = #"(?:(?:unos|solo|about|only|just)\s+)?"#
    /// Words that hand the length to something else: "una reunión que dura 30 minutos".
    private static let another = #"\b(?:que|which|that|y|and|dura\w*|lasts?|long|larg\w*|takes?|program\w*|agend\w*|schedul\w*)\b"#

    /// Whether every time the answer gives this length, it gives it to an overlap that lasts that.
    func backs(_ claim: QuantityClaim, inFolded text: String) -> Bool {
        let real = found.filter { claim.unit != nil && EvidenceIndex.matches(claim, Quantity(value: $0.minutes, unit: .minute)) }
        guard !real.isEmpty else { return false }
        let length = #"\b"# + NSRegularExpression.escapedPattern(for: claim.text) + #"(?=\W|$)"#
        let said = Text.sentences(text).filter { Text.firstMatch(length, in: $0) != nil }
        return !said.isEmpty && said.allSatisfy { sentence in
            Text.matches(length, in: sentence).count == 1 && isOfAnOverlap(length, in: sentence, real.map { ($0.start, $0.end) })
        }
    }

    private func isOfAnOverlap(_ length: String, in sentence: String, _ hours: [(String, String)]) -> Bool {
        func has(_ pattern: String) -> Bool { Text.firstMatch(pattern, in: sentence) != nil }
        /// The words between the overlap and its length don't name another thing that could last it.
        func clean(_ pattern: String, allowing ands: Int = 0) -> Bool {
            Text.matches(pattern, in: sentence).contains { Text.matches(Self.another, in: $0.groups[0] ?? "").filter { $0.text != "y" && $0.text != "and" }.isEmpty
                && Text.matches(#"\b(?:y|and)\b"#, in: $0.groups[0] ?? "").count <= ands }
        }
        // "Un conflicto de 30 minutos", "30 minutos de superposición".
        if has(Self.noun + #"(?:\s+de\s+(?:horarios?|tiempo))?\s+(?:de|of)\s+"# + Self.about + length) || has(length + #"\s+(?:de|of)\s+"# + Self.noun) { return true }
        // "Se cruzan 30 minutos", "se cruza con la entrevista durante 30 minutos".
        if has(Self.verb + #"\s+"# + Self.about + length) || clean(Self.verb + #"([^,;()]{0,160}?)\s+(?:durante|por|for|by)\s+"# + Self.about + length) { return true }
        // "El cruce entre A y B dura 30 minutos".
        if clean(Self.noun + #"((?:\s+(?:entre|between)\s+[^,;()]{1,160}?)?)\s+(?:dura|duran|lasts?|es\s+de|is)\s+"# + Self.about + length, allowing: 1) { return true }
        // "Se cruzan de 15:00 a 15:30 (30 minutos)".
        return hours.contains { start, end in
            has("(?:" + Self.noun + "|" + Self.verb + #")[^(;]*?\b"# + start + #"\s*(?:–|-|al?|to|until|hasta(?:\s+las)?)\s*"# + end + #"\s*[(,:]?\s*"# + length)
        }
    }
}
