import AgentCore
import Foundation

/// The five tools the agent and the MCP server expose. Reads return instants with the
/// person's offset plus a `_local` string; writes only describe what they'll do until the
/// person confirms.
public enum PersonalTools {
    /// `now` sets the default range of `calendar_list_events` (today and the six days after).
    public static func all(
        store: any PersonalDataStore, format: LocalFormat, now: @escaping @Sendable () -> Date = { Date() }
    ) -> [any ToolHandler] {
        [
            ListEvents(store: store, format: format, now: now),
            CreateEvent(store: store, format: format, now: now),
            ListReminders(store: store, format: format),
            CompleteReminder(store: store, format: format),
            SearchContacts(store: store),
        ]
    }

    static func eventJSON(_ e: CalendarEvent, _ f: LocalFormat) -> JSONValue {
        var o: [String: JSONValue] = [
            "id": .string(e.id),
            "title": .string(e.title),
            "start": .string(f.iso(e.start)),
            "end": .string(f.iso(e.end)),
            "when_local": .string(f.range(e.start, e.end)),
            "duration_minutes": .number((e.end.timeIntervalSince(e.start) / 60).rounded()),
            "calendar": .string(e.calendar),
        ]
        if let l = e.location { o["location"] = .string(l) }
        if let n = e.notes { o["notes"] = .string(n) }
        if !e.attendees.isEmpty { o["attendees"] = .array(e.attendees.map { .string($0) }) }
        return .object(o)
    }

    static func reminderJSON(_ r: Reminder, _ f: LocalFormat) -> JSONValue {
        var o: [String: JSONValue] = [
            "id": .string(r.id),
            "title": .string(r.title),
            "list": .string(r.list),
            "completed": .bool(r.isCompleted),
        ]
        if let due = r.due {
            o["due"] = .string(f.iso(due))
            o["due_local"] = .string(f.dateTime(due))
        }
        if r.priority == 1 { o["priority"] = "high" } else if r.priority == 5 { o["priority"] = "medium" } else if r.priority == 9 { o["priority"] = "low" }
        if let n = r.notes { o["notes"] = .string(n) }
        return .object(o)
    }
}

public struct ListEvents: ToolHandler {
    let store: any PersonalDataStore
    let format: LocalFormat
    var now: @Sendable () -> Date = { Date() }

    public let spec = ToolSpec(
        name: "calendar_list_events",
        description: "List the person's calendar events with title, local time, duration, place, attendees and notes, "
            + "and which of them overlap. Use it for any question about their schedule: what, when, how long, where, with whom, conflicts.",
        effect: .read,
        parameters: [
            ToolParameter("from", type: "date-time", description: "First day (2026-11-04) or instant with offset. Omit both for the coming week.", required: false),
            ToolParameter("to", type: "date-time", description: "Last day, included, or instant. Omit for just the from day.", required: false),
        ]
    )

    /// Small models often leave the range out or send only one end, so both are optional. A
    /// lone `from` means that day: asked "¿Tengo algo el jueves?" with the whole week in hand,
    /// the on-device model listed Friday's lunch under Thursday.
    public func call(_ arguments: JSONValue) async throws -> JSONValue {
        let (from, to) = try range(arguments)
        let events = try await store.events(from: from, to: to)
        return [
            "events": .array(events.map { PersonalTools.eventJSON($0, format) }),
            "count": .number(Double(events.count)),
            "overlaps": .array(Self.overlaps(events).map { a, b in
                [
                    "events": [.string(a.title), .string(b.title)],
                    "overlap_local": .string(format.range(b.start, min(a.end, b.end))),
                ]
            }),
            "range_local": .string("\(format.dateTime(from)) – \(format.dateTime(to))"),
        ]
    }

    private func range(_ arguments: JSONValue) throws -> (from: Date, to: Date) {
        let fromText = arguments["from"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let toText = arguments["to"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let from: Date
        if let fromText {
            guard let parsed = format.parse(fromText) else { throw Self.badDate }
            from = parsed
        } else {
            from = format.startOfDay(now())
        }
        let to: Date
        if let toText {
            guard let parsed = format.parse(toText, endOfDay: true) else { throw Self.badDate }
            to = parsed
        } else {
            to = format.startOfDay(from, addingDays: fromText == nil ? 7 : 1)
        }
        guard to > from else { throw ToolError.invalidArguments("to must be after from.") }
        guard to.timeIntervalSince(from) <= 31 * 86_400 else {
            throw ToolError.invalidArguments("The range can be at most 31 days.")
        }
        return (from, to)
    }

    /// The days come from the question, not from what the model read: it may have read others.
    public func agenda(_ question: String, in reads: [ToolRead]) -> AskedAgenda? {
        guard let days = AgendaQuestion.wholeDays(question, now: now(), format: format) else { return nil }
        let read = reads.compactMap { try? range($0.arguments) }
        func isRead(_ from: Date, _ to: Date) -> Bool { read.contains { $0.from <= from && $0.to >= to.addingTimeInterval(-60) } }
        var events: [(start: Date, event: AgendaEvent)] = []
        for item in reads.flatMap({ $0.result["events"]?.arrayValue ?? [] }) {
            guard let id = item["id"]?.stringValue, let title = item["title"]?.stringValue, let when = item["when_local"]?.stringValue,
                  let start = item["start"]?.stringValue.flatMap(ISODate.parseInstant), let end = item["end"]?.stringValue.flatMap(ISODate.parseInstant) else { continue }
            let event = AgendaEvent(id: id, title: title, when: when)
            let isAsked = days.isEmpty || days.contains { start < format.startOfDay($0, addingDays: 1) && (end > $0 || start >= $0) }
            if isAsked, !events.contains(where: { $0.event == event }) { events.append((start, event)) }
        }
        let today = format.startOfDay(now())
        let isWhole: Bool
        if days.isEmpty {
            // "Esta semana" ends on Sunday; the default read, seven days, goes past it.
            isWhole = isRead(today, format.startOfDay(today, addingDays: (8 - format.weekday(today)) % 7 + 1))
        } else {
            // "El miércoles", said on a Wednesday, is today or in a week: one of them is enough.
            isWhole = days.allSatisfy { day in
                [day, format.startOfDay(day, addingDays: 7), format.startOfDay(day, addingDays: -7)].contains { days.contains($0) && isRead($0, format.startOfDay($0, addingDays: 1)) }
            }
        }
        return AskedAgenda(events: events.sorted { $0.start < $1.start }.map(\.event), isRead: isWhole)
    }

    public func reads(for question: String) -> [JSONValue] {
        AgendaQuestion.reads(for: question, now: now(), format: format)
    }

    public func answers(_ question: String, results: [JSONValue]) -> Bool {
        AgendaQuestion.wholeDays(question, now: now(), format: format) != nil || AgendaQuestion.isAnsweredByAList(question, titles: results.flatMap { $0["events"]?.arrayValue ?? [] }.compactMap { $0["title"]?.stringValue })
    }

    /// "¿Hay conflictos el viernes?" isn't about Wednesday's, and "¿el gimnasio se cruza con algo?"
    /// is only about the gym: the right "no" to either has to pass.
    public func overlaps(in result: JSONValue, askedIn question: String) -> [Overlap] {
        let found = (result["overlaps"]?.arrayValue ?? []).compactMap { o -> Overlap? in
            guard let titles = o["events"]?.arrayValue?.compactMap(\.stringValue), let when = o["overlap_local"]?.stringValue else { return nil }
            return Overlap(titles: titles, when: when)
        }
        guard !found.isEmpty else { return [] }
        let folded = question.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let days = AgendaQuestion.days(in: folded, now: now(), format: format).map { format.day($0) + "," }
        let onThoseDays = days.isEmpty ? found : found.filter { o in days.contains(where: o.when.contains) }
        if folded.firstMatch(of: try! Regex(#"\b(?:semana|agenda|calendario|todos?|todas?|week|schedule|calendar|all|any)\b"#)) != nil { return onThoseDays }
        let asked = Set(TextMatch.normalized(question).filter { $0.count >= 4 })
        func isNamed(_ title: String) -> Bool { !asked.isDisjoint(with: TextMatch.normalized(title)) }
        let titles = (result["events"]?.arrayValue ?? []).compactMap { $0["title"]?.stringValue }
        return titles.contains(where: isNamed) ? onThoseDays.filter { $0.titles.contains(where: isNamed) } : onThoseDays
    }

    /// Pairs of events that overlap in time. Computed here because small models can't be
    /// trusted with interval arithmetic: asked for conflicts, the on-device model and Qwen 8B
    /// both missed a 14:00–15:30 review overlapping a 15:00 interview.
    static func overlaps(_ events: [CalendarEvent]) -> [(CalendarEvent, CalendarEvent)] {
        let sorted = events.sorted { $0.start < $1.start }
        var out: [(CalendarEvent, CalendarEvent)] = []
        for (i, a) in sorted.enumerated() {
            for b in sorted[(i + 1)...] where b.start < a.end { out.append((a, b)) }
        }
        return out
    }

    static let badDate = ToolError.invalidArguments("from and to must look like 2026-11-04 or 2026-11-04T09:00:00-05:00.")
}

public struct CreateEvent: ToolHandler {
    let store: any PersonalDataStore
    let format: LocalFormat
    var now: @Sendable () -> Date = { Date() }

    public let spec = ToolSpec(
        name: "calendar_create_event",
        description: "Propose a new calendar event when the person asks to schedule something. It is held until they confirm it in the app.",
        effect: .write,
        parameters: [
            ToolParameter("title", type: "string", description: "Event title."),
            ToolParameter("start", type: "date-time", description: "Start, ISO 8601 with offset (2026-11-06T07:00:00-05:00)."),
            ToolParameter("end", type: "date-time", description: "End, same format.", required: false),
            ToolParameter("location", type: "string", description: "Optional place.", required: false),
        ]
    )

    static let defaultLength: TimeInterval = 3600

    /// The event as held, after `resolve` settled its end.
    func draft(_ a: JSONValue) throws -> EventDraft {
        let (title, start) = try titleAndStart(a)
        guard let end = a["end"]?.stringValue.flatMap({ format.parse($0) }), end > start else {
            throw ToolError.invalidArguments("end must be after start, as 2026-11-04T09:00:00-05:00.")
        }
        return EventDraft(title: title, start: start, end: end, location: a["location"]?.stringValue)
    }

    func titleAndStart(_ a: JSONValue) throws -> (String, Date) {
        guard let title = a["title"]?.stringValue, !title.isEmpty, let start = a["start"]?.stringValue.flatMap({ format.parse($0) }) else {
            throw ToolError.invalidArguments("Need title, and start as 2026-11-04T09:00:00-05:00.")
        }
        return (title, start)
    }

    public func call(_ arguments: JSONValue) async throws -> JSONValue {
        let event = try await store.createEvent(try draft(arguments))
        return ["created": PersonalTools.eventJSON(event, format)]
    }

    /// The day and the start must be the ones the person said, when they said any. The end is
    /// never the model's: it's what the person said ("de 1 a 3", "hasta las 3", "por dos horas")
    /// or an hour after the start, marked so the card says it's a default. Qwen 8B once held
    /// "almuerzo a la 1" until 15:00. An MCP client's end is explicit, so it's kept.
    public func resolve(_ arguments: JSONValue, personSaid: String) async throws -> JSONValue {
        let (title, start) = try titleAndStart(arguments)
        let proposed = arguments["end"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let stated = StatedTimes.parse(personSaid)
        try checkDay(start, personSaid: personSaid)
        try checkTimes(start, proposedEnd: proposed.flatMap { format.parse($0) }, stated: stated)

        var end = stated.statedEnd(after: start, format: format)
        if end == nil, personSaid.isEmpty, let proposed {
            guard let e = format.parse(proposed), e > start else {
                throw ToolError.invalidArguments("end must be after start, as 2026-11-04T09:00:00-05:00.")
            }
            end = e
        }
        var held: [String: JSONValue] = [
            "title": .string(title), "start": .string(format.iso(start)),
            "end": .string(format.iso(end ?? start.addingTimeInterval(Self.defaultLength))),
        ]
        if end == nil { held["end_is_default"] = true }
        if let place = arguments["location"]?.stringValue, !place.isEmpty { held["location"] = .string(place) }
        return .object(held)
    }

    private func checkDay(_ start: Date, personSaid: String) throws {
        let today = now()
        let days = StatedTimes.days(in: personSaid, today: format.weekday(today))
        guard !days.isEmpty, !days.contains(format.daysBetween(today, start)) else { return }
        let said = days.sorted().map { format.isoDay(format.startOfDay(today, addingDays: $0)) }.joined(separator: " or ")
        throw ToolError.invalidArguments(
            "The person asked for \(said), but start is on \(format.isoDay(start)). Call again on the day they said.")
    }

    private func checkTimes(_ start: Date, proposedEnd: Date?, stated: StatedTimes) throws {
        let (sh, sm) = format.hourMinute(start)
        if let range = stated.range {
            // No end at all is fine: the code knows it from the message.
            let endMatches = proposedEnd.map { e in
                let (eh, em) = format.hourMinute(e)
                return range.end.matches(hour: eh, minute: em)
            } ?? true
            guard range.start.matches(hour: sh, minute: sm), endMatches else {
                throw ToolError.invalidArguments(
                    "The person asked for \(range.start.label) to \(range.end.label), but start is \(format.time(start))"
                        + (proposedEnd.map { " and end is \(format.time($0))" } ?? "") + ". Call again with exactly those times.")
            }
        } else if !stated.times.isEmpty, !stated.times.contains(where: { $0.matches(hour: sh, minute: sm) }) {
            let said = stated.times.map(\.label).joined(separator: ", ")
            throw ToolError.invalidArguments(
                "The person said \(said), but start is \(format.time(start)). Call again with the start they asked for.")
        }
    }

    public func preview(_ arguments: JSONValue) async -> String {
        guard let d = try? draft(arguments) else { return "Create an event (invalid arguments)" }
        let place = d.location.map { " · \($0)" } ?? ""
        let length = arguments["end_is_default"]?.boolValue == true
            ? (format.language == .es ? " · sin hora de fin: 1 hora por defecto" : " · no end given: 1 hour by default") : ""
        return "Create “\(d.title)” · \(format.range(d.start, d.end))\(length)\(place)"
    }

    public func unsaid(_ arguments: JSONValue, personSaid: String) -> [String] {
        TitleWords.unsaid(in: arguments["title"]?.stringValue ?? "", said: personSaid)
    }

    public func corrects(_ old: JSONValue, with new: JSONValue, personSaid: String) -> Bool {
        guard let start = old["start"], start == new["start"], let a = old["title"]?.stringValue, let b = new["title"]?.stringValue else { return false }
        return TitleWords.keeps(b, whatWasSaidIn: a, said: personSaid)
    }

    public func unsaidNotice(_ words: String) -> String {
        format.language == .es ? "Revisa el título: no dijiste \(words)" : "Check the title: you didn't say \(words)"
    }

    public func isWholeRequest(_ arguments: JSONValue, personSaid: String) -> Bool {
        guard let d = try? draft(arguments) else { return false }
        return WholeRequest.isOnly(d, in: personSaid, format: format, now: now())
    }

    /// Events at the same time, and whether one that day has the same title. All-day events
    /// (birthdays, holidays) don't take up the hour, so they aren't overlaps.
    public func notices(_ arguments: JSONValue) async -> [ProposalNotice] {
        let source = "calendar_list_events"
        let es = format.language == .es
        guard let d = try? draft(arguments) else { return [] }
        let day = format.startOfDay(d.start)
        guard let events = try? await store.events(from: day, to: max(d.end, format.startOfDay(d.start, addingDays: 1))) else {
            return [ProposalNotice(.unchecked, source: source) { _ in
                es ? "No pude revisar si se cruza con otro evento" : "Couldn't check for overlaps with other events"
            }]
        }
        let overlapping = events.filter { !$0.isAllDay && $0.start < d.end && $0.end > d.start }
        guard !overlapping.isEmpty else { return [] }
        var out = overlapping.prefix(3).map { e in
            let sameDay = format.daysBetween(d.start, e.start) == 0 && format.daysBetween(d.start, e.end) == 0
            let when = sameDay ? "\(format.time(e.start))–\(format.time(e.end))" : format.range(e.start, e.end)
            return ProposalNotice(.overlap, source: source, untrustedTitle: e.title) { es ? "Se cruza con \($0), \(when)" : "Overlaps \($0), \(when)" }
        }
        if overlapping.count > 3 {
            let more = overlapping.count - 3
            out.append(ProposalNotice(.overlap, source: source) { _ in es ? "Se cruza con \(more) más" : "Overlaps \(more) more" })
        }
        let words = TextMatch.normalized(d.title)
        if !words.isEmpty, let twin = events.first(where: { format.daysBetween(d.start, $0.start) == 0 && TextMatch.normalized($0.title) == words }) {
            out.append(ProposalNotice(.duplicate, source: source, untrustedTitle: twin.title) {
                es ? "Puede estar repetido: ese día ya tienes “\($0)”" : "Possible duplicate: that day already has “\($0)”"
            })
        }
        return out
    }
}

public struct ListReminders: ToolHandler {
    let store: any PersonalDataStore
    let format: LocalFormat

    public let spec = ToolSpec(
        name: "reminders_list",
        description: "List the person's reminders (tasks) with due date and priority. Open ones by default.",
        effect: .read,
        parameters: [
            ToolParameter("include_completed", type: "boolean", description: "Also list completed reminders.", required: false)
        ]
    )

    public func call(_ arguments: JSONValue) async throws -> JSONValue {
        let all = try await store.reminders(includeCompleted: arguments["include_completed"]?.boolValue ?? false)
        return ["reminders": .array(all.map { PersonalTools.reminderJSON($0, format) }), "count": .number(Double(all.count))]
    }
}

public struct CompleteReminder: ToolHandler {
    let store: any PersonalDataStore
    let format: LocalFormat

    public let spec = ToolSpec(
        name: "reminders_complete",
        description: "Propose marking a reminder as done when the person asks. It is held until they confirm it in the app.",
        effect: .write,
        parameters: [
            ToolParameter("title", type: "string", description: "Words from the reminder's title, like pasaporte.", required: false),
            ToolParameter("id", type: "string", description: "Or its id from reminders_list.", required: false),
        ]
    )

    /// Runs only after confirmation, and by then `resolve` has replaced any title with an id.
    public func call(_ arguments: JSONValue) async throws -> JSONValue {
        let id = try await resolveID(arguments)
        let r = try await store.completeReminder(id: id)
        return ["completed": PersonalTools.reminderJSON(r, format)]
    }

    /// A title is looked up among open reminders and must name exactly one, so the held write
    /// carries an id and the confirmation card shows the reminder that will change.
    public func resolve(_ arguments: JSONValue, personSaid: String) async throws -> JSONValue {
        ["id": .string(try await resolveID(arguments))]
    }

    func resolveID(_ arguments: JSONValue) async throws -> String {
        if let id = arguments["id"]?.stringValue, !id.isEmpty {
            guard (try? await store.reminder(id: id)) != nil else { throw ToolError.notFound("No reminder has the id \(id).") }
            return id
        }
        guard let title = arguments["title"]?.stringValue, title.count >= 3 else {
            throw ToolError.invalidArguments("Give title (words from the reminder) or id.")
        }
        let words = TextMatch.words(title)
        let open = try await store.reminders(includeCompleted: false)
        let matches = open.filter { r in
            let have = Set(TextMatch.words(r.title))
            return !words.isEmpty && words.allSatisfy { w in have.contains { $0.hasPrefix(w) || w.hasPrefix($0) } }
        }
        switch matches.count {
        case 1: return matches[0].id
        case 0: throw ToolError.notFound("No open reminder matches “\(title)”. Call reminders_list to see them.")
        default:
            let names = matches.prefix(5).map { "\($0.title) (\($0.id))" }.joined(separator: ", ")
            throw ToolError.invalidArguments("Several reminders match: \(names). Call again with the id.")
        }
    }

    public func preview(_ arguments: JSONValue) async -> String {
        guard let id = arguments["id"]?.stringValue else { return "Complete a reminder (missing id)" }
        if let r = try? await store.reminder(id: id) { return "Mark “\(r.title)” as done" }
        return "Mark reminder \(id) as done (not found)"
    }
}

/// Word matching for titles named in a request: folded, short words and articles dropped.
enum TextMatch {
    static let stop: Set<String> = ["el", "la", "los", "las", "de", "del", "un", "una", "the", "a", "an", "of", "my", "mi", "to", "para"]

    /// Two titles that differ only in case, accents or punctuation are the same title.
    static func normalized(_ s: String) -> [String] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func words(_ s: String) -> [String] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count >= 3 && !stop.contains($0) }
    }
}

public struct SearchContacts: ToolHandler {
    let store: any PersonalDataStore

    public let spec = ToolSpec(
        name: "contacts_search",
        description: "Find the person's contacts by name, organization or email: emails, phones, organization.",
        effect: .read,
        parameters: [ToolParameter("query", type: "string", description: "Part of a name, organization or email.")]
    )

    public func call(_ arguments: JSONValue) async throws -> JSONValue {
        guard let q = arguments["query"]?.stringValue, q.count >= 2 else {
            throw ToolError.invalidArguments("The query needs at least two characters.")
        }
        let found = try await store.searchContacts(q).prefix(10)
        let items: [JSONValue] = found.map { c in
            var o: [String: JSONValue] = ["id": .string(c.id), "name": .string(c.fullName)]
            if !c.emails.isEmpty { o["emails"] = .array(c.emails.map { .string($0) }) }
            if !c.phones.isEmpty { o["phones"] = .array(c.phones.map { .string($0) }) }
            if let org = c.organization { o["organization"] = .string(org) }
            if let note = c.note { o["note"] = .string(note) }
            return .object(o)
        }
        return ["contacts": .array(items), "count": .number(Double(items.count))]
    }
}
