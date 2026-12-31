import Foundation

/// The words of a proposed title that the person never said. The on-device model once turned "una
/// llamada con Mateo" into "Cálculo con Mateo".
///
/// Other forms of a word they did say are fine: "reunirme" and "Reunión", "almorzar" and
/// "Almuerzo", "cumple" and "Cumpleaños". Names aren't stretched: "Daniela" isn't "Daniel".
enum TitleWords {
    /// Words that add nothing the person has to check.
    static let neutral: Set<String> = [
        "evento", "cita", "event", "appointment", "con", "por", "para", "del", "las", "los", "una", "uno", "sobre", "entre", "desde", "hasta",
        "and", "the", "with", "for", "from", "about",
    ]
    /// Different words for one thing.
    static let same: [Set<String>] = [
        ["reunion", "reunirme", "reunirnos", "encuentro", "encontrarme", "encontrarnos", "encontrarse", "verme", "vernos", "verse", "juntarme", "juntarnos", "junta"],
        ["meeting", "meet", "catch"], ["gym", "gimnasio"], ["tel", "telefono", "llamada", "llamar"], ["doctor", "doctora", "medico", "medica"],
        ["odontologo", "odontologa", "dentista"], ["juego", "jugar"], ["carrera", "correr"], ["u", "universidad"],
    ]

    /// As written in the title, in order, once each. Empty when there is no message to compare with.
    static func unsaid(in title: String, said: String) -> [String] {
        let spoken = Set(TextMatch.normalized(said))
        guard !spoken.isEmpty else { return [] }
        var seen: Set<String> = []
        return title.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { word in
            let w = TextMatch.normalized(word).joined()
            guard w.count >= 3, w.contains(where: \.isLetter), !neutral.contains(w), seen.insert(w).inserted else { return false }
            return !spoken.contains { sameWord(w, $0) }
        }
    }

    /// Whether `new` still has every word of `old` that the person did say. Without that, it's
    /// another event at the same hour, not the same one with a better title.
    static func keeps(_ new: String, whatWasSaidIn old: String, said: String) -> Bool {
        let unsaid = Set(unsaid(in: old, said: said).flatMap(TextMatch.normalized))
        let kept = TextMatch.normalized(old).filter { $0.count >= 3 && !neutral.contains($0) && !unsaid.contains($0) }
        let words = TextMatch.normalized(new)
        return kept.allSatisfy { k in words.contains { sameWord(k, $0) } }
    }

    static func sameWord(_ a: String, _ b: String) -> Bool {
        if a == b || same.contains(where: { $0.contains(a) && $0.contains(b) }) { return true }
        // Short for it: "cumple", "profe". A single extra letter is another name.
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        if short.count >= 5, long.hasPrefix(short), long.count - short.count >= 3 { return true }
        if plural(short) == long || plural(short, "es") == long { return true }
        // A verb and its noun, or two forms of the verb. One of the two has to be a verb, or
        // "Mario" would be "María".
        let verbs = (stem(of: a, verbEndings), stem(of: b, verbEndings))
        if let verb = verbs.0, verb == verbs.1 || verb == stem(of: b, nounEndings) { return true }
        if let verb = verbs.1, verb == stem(of: a, nounEndings) { return true }
        return false
    }

    private static func plural(_ s: String, _ ending: String = "s") -> String { s + ending }

    static let verbEndings = ["arme", "erme", "irme", "arnos", "ernos", "irnos", "arlo", "erlo", "irlo", "arla", "erla", "irla", "arle", "erle", "irle",
                              "arse", "erse", "irse", "arte", "erte", "irte",
                              "ar", "er", "ir", "ing"]
    static let nounEndings = ["aciones", "amientos", "imientos", "acion", "icion", "amiento", "imiento", "iones", "ion", "adas", "idas", "ada", "ida",
                              "ados", "idos", "ado", "ido", "os", "as", "es", "o", "a", "e", ""]

    /// "almorzar" and "almuerzo" both give "almorz": the vowel that splits when stressed is put back.
    private static func stem(of word: String, _ endings: [String]) -> String? {
        guard let ending = endings.first(where: { word.hasSuffix($0) && word.count - $0.count >= 3 }) else { return nil }
        return String(word.dropLast(ending.count)).replacingOccurrences(of: "ue", with: "o").replacingOccurrences(of: "ie", with: "e")
    }
}
