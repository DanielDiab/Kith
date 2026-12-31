import Foundation

/// How many tokens a text takes, without a tokenizer.
///
/// "Four characters per token" holds for prose and is half the truth for a calendar as JSON:
/// every digit is a token, and dates are digits (728 estimated, 1,324 real in Qwen, 1,305 in
/// Apple's model). This counts digits, letters and punctuation apart, and lands within about
/// 10 % of both tokenizers on calendar data and prose.
public enum Tokens {
    public static func estimate(_ text: String) -> Int {
        var tenths = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x30...0x39: tenths += 10
            case 0x20: break
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F: tenths += 3
            case 0..<0x80: tenths += 5
            default: tenths += 15
            }
        }
        return (tenths + 9) / 10
    }
}

/// What a tool result had that didn't fit in the model's context.
public struct LeftOut: Codable, Sendable, Equatable {
    /// "events", "reminders" or "contacts".
    public var kind: String
    public var total: Int
    public var items: Int
    public var notes: Int
}

/// Makes a tool result fit: first the notes go, then the items, always from the last one back, so
/// what is soonest stays. It runs after the data guard, which has seen every field, including
/// the ones that are cut here.
enum ResultFit {
    static let lists = ["events", "reminders", "contacts"]
    static let notes = ["notes", "note"]

    /// What a model writes about one item when it lists them. Apple's model read forty events and
    /// ran out of context writing them, with room for sixteen.
    static let tokensToTell = 50

    /// `reserve` is what `tokens` already leaves free for the answer.
    static func fit(_ result: JSONValue, tokens: Int, reserve: Int = ContextRoom.answerReserve(multiStep: false)) -> (result: JSONValue, leftOut: LeftOut?) {
        func cost(_ result: JSONValue, items: Int) -> Int { Tokens.estimate(result.jsonString()) + max(0, items * tokensToTell - reserve) }
        guard case .object(var fields) = result,
              let kind = lists.first(where: { fields[$0]?.arrayValue != nil }), var items = fields[kind]?.arrayValue, !items.isEmpty,
              cost(result, items: items.count) > tokens
        else { return (result, nil) }

        var out = LeftOut(kind: kind, total: items.count, items: 0, notes: 0)
        var withoutNote: Set<Int> = []
        func build() -> JSONValue {
            out.items = out.total - items.count
            out.notes = withoutNote.filter { $0 < items.count }.count
            fields[kind] = .array(items)
            if out.items > 0, let overlaps = result["overlaps"]?.arrayValue {
                // Without its events the model couldn't say anything about an overlap.
                let titles = Set(items.compactMap { $0["title"]?.stringValue })
                fields["overlaps"] = .array(overlaps.filter { ($0["events"]?.arrayValue ?? []).allSatisfy { titles.contains($0.stringValue ?? "") } })
            }
            fields["left_out"] = .object([
                kind: ["count": .number(Double(out.items))], "notes": ["count": .number(Double(out.notes))],
                "why": "They didn't fit here, and count is the real total. Items left out come after the last one here. Say so; don't guess what they are.",
            ])
            return .object(fields)
        }
        func fits() -> Bool { cost(build(), items: items.count) <= tokens }

        for i in items.indices.reversed() {
            guard case .object(var item) = items[i], let key = notes.first(where: { item[$0] != nil }) else { continue }
            item[key] = nil
            items[i] = .object(item)
            withoutNote.insert(i)
            if fits() { return (build(), out) }
        }
        while !items.isEmpty {
            items.removeLast()
            if fits() { break }
        }
        return (build(), out)
    }
}

/// The room of one model call. Before each call the agent adds up everything the model will read;
/// the gate then hands out what is left, one tool result at a time.
public struct ContextRoom: Sendable, Equatable {
    /// The model's whole context.
    public var context: Int
    /// Kept free for what the model writes, reasoning included.
    public var reserve: Int
    /// The rules, the tools, the conversation and what the tools returned so far.
    public var used: Int

    var left: Int { max(0, context - reserve - used) }

    /// Kept for tool results before the conversation may take more: the router's reserve.
    static let forResults = 1_500

    static func answerReserve(multiStep: Bool) -> Int { multiStep ? 1_200 : 800 }

    /// The conversation that fits. Earlier turns go first, oldest first; the rules, the tools and
    /// `latest` (the person's message, and any correction after it) are never cut.
    static func conversation(_ history: [ChatMessage], latest: [ChatMessage], fixed: Int, context: Int, reserve: Int) -> [ChatMessage] {
        func cost(_ messages: ArraySlice<ChatMessage>) -> Int { messages.reduce(0) { $0 + Tokens.estimate($1.content) + 5 } }
        let results = max(0, forResults - reserve)
        var kept = history[...]
        while !kept.isEmpty, fixed + cost(kept) + cost(latest[...]) + results + reserve > context { kept.removeFirst() }
        return kept + latest
    }
}
