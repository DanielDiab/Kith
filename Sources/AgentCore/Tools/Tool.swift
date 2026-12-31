import Foundation

/// Whether a tool only reads the user's data or changes it. The effect is declared in
/// the tool catalog, not by whoever enables the tool: every `.write` is held for the
/// user's confirmation, and no permission setting can turn that off.
public enum ToolEffect: String, Codable, Sendable {
    case read
    case write
}

public struct ToolParameter: Codable, Sendable, Equatable {
    public var name: String
    /// "string", "integer", "boolean", or "date-time" (ISO 8601 with offset).
    public var type: String
    public var description: String
    public var required: Bool

    public init(_ name: String, type: String, description: String, required: Bool = true) {
        self.name = name
        self.type = type
        self.description = description
        self.required = required
    }
}

public struct ToolSpec: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var description: String
    public var effect: ToolEffect
    public var parameters: [ToolParameter]

    public var id: String { name }

    public init(name: String, description: String, effect: ToolEffect, parameters: [ToolParameter] = []) {
        self.name = name
        self.description = description
        self.effect = effect
        self.parameters = parameters
    }

    /// JSON Schema for the arguments, in the shape MCP `tools/list` expects.
    public var inputSchema: JSONValue {
        var properties: [String: JSONValue] = [:]
        for p in parameters {
            var prop: [String: JSONValue] = ["description": .string(p.description)]
            switch p.type {
            case "integer": prop["type"] = "integer"
            case "boolean": prop["type"] = "boolean"
            case "date-time":
                prop["type"] = "string"
                prop["format"] = "date-time"
            default: prop["type"] = "string"
            }
            properties[p.name] = .object(prop)
        }
        return [
            "type": "object",
            "properties": .object(properties),
            "required": .array(parameters.filter(\.required).map { .string($0.name) }),
        ]
    }

    /// Returns the names of required arguments that are missing.
    public func missingArguments(in arguments: JSONValue) -> [String] {
        parameters.filter { p in
            guard p.required else { return false }
            switch arguments[p.name] {
            case nil, .null?: return true
            case .string(let s)?: return s.trimmingCharacters(in: .whitespaces).isEmpty
            default: return false
            }
        }.map(\.name)
    }
}

public enum ToolError: Error, Equatable, Sendable {
    case invalidArguments(String)
    case notFound(String)
    case permissionDenied(String)
    case backend(String)

    public var message: String {
        switch self {
        case .invalidArguments(let m), .notFound(let m), .permissionDenied(let m), .backend(let m): return m
        }
    }
}

/// A tool the agent can call. Implementations live next to the data they reach
/// (`PersonalData` for the fakes, the EventKit adapter in the app).
public protocol ToolHandler: Sendable {
    var spec: ToolSpec { get }
    func call(_ arguments: JSONValue) async throws -> JSONValue
    /// One line a person reads before confirming a write ("Create “Dentist” on Wed 4 Nov, 10:00–10:45").
    func preview(_ arguments: JSONValue) async -> String
    /// Turns a write's arguments into the exact ones that will run, before it is held: a
    /// reminder named by title becomes its id, so what the person confirms can't change later.
    /// `personSaid` is the person's message inside the agent, empty for MCP clients, whose
    /// arguments are already explicit; a write can check its arguments against it. Throws
    /// `ToolError` when the arguments don't name exactly one thing or contradict the message.
    func resolve(_ arguments: JSONValue, personSaid: String) async throws -> JSONValue
    /// What the person should know before confirming a write, found in their own data (an event
    /// it overlaps). It never blocks the write.
    func notices(_ arguments: JSONValue) async -> [ProposalNotice]
    /// Words of a write that the person will read as theirs (an event's title) and never said.
    /// The model is asked once to fix them; after that the card points them out. `personSaid` is
    /// everything the person wrote in the conversation.
    func unsaid(_ arguments: JSONValue, personSaid: String) -> [String]
    /// The warning for the card, given those words once they passed the data guard.
    func unsaidNotice(_ words: String) -> String
    /// Whether `new` is the write `old` was meant to be, with another title: "Llamada con Mateo"
    /// after "Cálculo con Mateo" at the same time. Then only `new` waits for the person.
    func corrects(_ old: JSONValue, with new: JSONValue, personSaid: String) -> Bool
    /// Whether this write, as resolved, is everything the person's message asked for. Then the
    /// code can announce it and no model has to. When in doubt, false.
    func isWholeRequest(_ arguments: JSONValue, personSaid: String) -> Bool
    /// The arguments of the reads that answer this question, when it is clearly about this tool's
    /// data. The code runs them if a model answered without reading. When in doubt, none.
    func reads(for question: String) -> [JSONValue]
    /// Whether the items those reads returned answer the question by themselves, listed as they are.
    /// "¿Qué tengo el viernes?", yes; "¿con quién almuerzo?", no. When in doubt, false.
    func answers(_ question: String, results: [JSONValue]) -> Bool
    /// Of the overlaps in this tool's own result, the ones the question is about. An answer that
    /// denies one, or leaves it out when asked, is rejected.
    func overlaps(in result: JSONValue, askedIn question: String) -> [Overlap]
    /// When the question asks for everything on a day or in a week: the events it is about, in the
    /// reads the answer rests on. nil for one event, a part of the day, or when in doubt.
    func agenda(_ question: String, in reads: [ToolRead]) -> AskedAgenda?
}

/// A read that worked: what was asked of the tool, and all it gave back, after the data guard.
public struct ToolRead: Sendable, Equatable {
    public var arguments: JSONValue
    public var result: JSONValue

    public init(arguments: JSONValue, result: JSONValue) {
        self.arguments = arguments
        self.result = result
    }
}

/// A warning for the confirmation card, as a tool finds it. Titles come from data that other
/// people can write (an invite), so the tool hands over the raw title and how to phrase the
/// warning around it, and only the gate puts them together, after the data guard.
public struct ProposalNotice: Sendable {
    public var kind: WriteNotice.Kind
    /// The read tool whose data this reveals. A client that can't use it isn't told.
    public var source: String
    public var untrustedTitle: String?
    public var text: @Sendable (_ title: String) -> String

    public init(_ kind: WriteNotice.Kind, source: String, untrustedTitle: String? = nil, text: @escaping @Sendable (String) -> String) {
        self.kind = kind
        self.source = source
        self.untrustedTitle = untrustedTitle
        self.text = text
    }
}

extension ToolHandler {
    public func notices(_ arguments: JSONValue) async -> [ProposalNotice] { [] }

    public func isWholeRequest(_ arguments: JSONValue, personSaid: String) -> Bool { false }

    public func reads(for question: String) -> [JSONValue] { [] }

    public func answers(_ question: String, results: [JSONValue]) -> Bool { false }

    public func overlaps(in result: JSONValue, askedIn question: String) -> [Overlap] { [] }

    public func agenda(_ question: String, in reads: [ToolRead]) -> AskedAgenda? { nil }

    public func unsaid(_ arguments: JSONValue, personSaid: String) -> [String] { [] }

    public func unsaidNotice(_ words: String) -> String { words }

    public func corrects(_ old: JSONValue, with new: JSONValue, personSaid: String) -> Bool { false }

    public func resolve(_ arguments: JSONValue, personSaid: String) async throws -> JSONValue { arguments }

    public func preview(_ arguments: JSONValue) async -> String {
        "\(spec.name) \(arguments.jsonString())"
    }
}

public struct ToolRegistry: Sendable {
    private let handlers: [String: any ToolHandler]
    public let specs: [ToolSpec]

    public init(_ handlers: [any ToolHandler]) {
        var byName: [String: any ToolHandler] = [:]
        for h in handlers { byName[h.spec.name] = h }
        self.handlers = byName
        self.specs = handlers.map(\.spec)
    }

    public func handler(named name: String) -> (any ToolHandler)? { handlers[name] }

    public func spec(named name: String) -> ToolSpec? { handlers[name]?.spec }
}
