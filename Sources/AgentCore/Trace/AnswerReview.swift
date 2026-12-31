import Foundation

/// What to tell the person about an answer: how many facts in the model's words were checked, and
/// which part the code wrote. Read from the trace, so the app and the tests say the same.
public struct AnswerReview: Sendable, Equatable {
    public enum Kind: String, Sendable { case checked, nothingToCheck, code }

    public struct Label: Sendable, Equatable {
        public var kind: Kind
        public var text: String
    }

    /// Facts in the part of the answer a model wrote. nil when no model wrote any of it.
    public var checked: Int?
    /// "4 events", "1 overlap": what the code added, or all there is.
    public var byCode: [String]
    var isFromTheCard = false

    public var labels: [Label] {
        if isFromTheCard { return [Label(kind: .code, text: "Written from the event, not by a model")] }
        guard let checked else { return [Label(kind: .code, text: "All written by the code: \(byCode.joined(separator: ", "))")] }
        let facts = "\(checked) \(checked == 1 ? "fact" : "facts")"
        guard byCode.isEmpty else {
            return [Label(kind: .checked, text: "Checked \(facts) from the model"), Label(kind: .code, text: "Added by the code: \(byCode.joined(separator: ", "))")]
        }
        return [checked > 0 ? Label(kind: .checked, text: "Checked \(facts) against your data") : Label(kind: .nothingToCheck, text: "Nothing to check")]
    }
}

extension Trace {
    public var review: AnswerReview {
        // Every answer the code had a hand in was finished after the last model.
        let last = spans.lastIndex { $0.kind == .model } ?? spans.startIndex
        let code = spans[last...].filter(\.isByCode)
        let output = spans.last { $0.kind == .outputGuard && $0.status == .ok && !$0.isByCode }?.checkedClaims ?? 0
        // A note goes under the whole answer: what is above it was counted before.
        let body = code.last { $0.name != Agent.notesByCode }
        return AnswerReview(
            checked: body.map(\.checkedClaims) ?? output, byCode: code.flatMap(\.partsByCode), isFromTheCard: body?.name == Agent.writtenByCode)
    }
}

extension Span {
    /// A step where the code wrote the answer, or a part of it.
    public var isByCode: Bool {
        kind == .outputGuard && status == .ok
            && [Agent.writtenByCode, Agent.calendarByCode, Agent.overlapsByCode, Agent.agendaByCode, Agent.notesByCode].contains(name)
    }

    /// Facts from a model that are in the answer after this step. nil when nothing is.
    var checkedClaims: Int? { detail["claims_checked"].flatMap(Int.init) }

    var partsByCode: [String] {
        let parts = [("events", "event"), ("overlaps", "overlap"), ("notes", "note")].compactMap { key, one -> String? in
            guard let n = detail[key].flatMap(Int.init), n > 0 else { return nil }
            return "\(n) \(n == 1 ? one : key)"
        }
        return parts.isEmpty && name == Agent.calendarByCode ? ["no events"] : parts
    }

    /// For the details of an answer. nil for a step the code didn't write.
    public var codeExplanation: String? {
        guard isByCode else { return nil }
        if name == Agent.writtenByCode { return "The code wrote this answer from the event on the card. Nothing in it comes from a model." }
        let parts = partsByCode.joined(separator: " and ")
        guard let n = checkedClaims else { return "The code wrote all of this answer from your data: \(parts). Nothing in it comes from a model." }
        return "The code added \(parts) to the model's answer, which has \(n) \(n == 1 ? "fact" : "facts") checked against your data."
    }
}
