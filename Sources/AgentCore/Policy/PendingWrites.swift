import Foundation

/// Something in the person's data they should see before confirming a write. Its text has
/// already been through the data guard.
public struct WriteNotice: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// Another event at the same time.
        case overlap
        /// Another event that day with the same title.
        case duplicate
        /// The data couldn't be read, so overlaps weren't checked.
        case unchecked
        /// A word in the title that the person didn't say.
        case title
    }

    public var kind: Kind
    public var text: String
    /// The read tool whose data it reveals.
    public var source: String
}

/// A write the agent proposed and nobody has confirmed yet.
public struct PendingWrite: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var tool: String
    public var arguments: JSONValue
    /// What the person reads before saying yes. Built by the tool, never by the model.
    public var summary: String
    public var client: Client
    public var createdAt: Date
    public var expiresAt: Date
    /// The turn that proposed this write had read data containing planted instructions.
    /// The app shows a warning on the confirmation card.
    public var proposedAfterFlaggedData: Bool
    /// Shown on the confirmation card. They inform; they never block.
    public var notices: [WriteNotice] = []
}

public enum PendingWriteError: Error, Equatable, Sendable {
    case notFound
    case expired
}

/// Holds proposed writes until the person confirms or rejects them in the app.
///
/// Confirmation is only exposed to the app's UI. An MCP client can propose a write but
/// cannot confirm it: otherwise a model could approve its own action.
public actor PendingWriteStore {
    private var pending: [String: PendingWrite] = [:]
    private var counter = 0
    private let ttl: TimeInterval
    private let now: @Sendable () -> Date

    public init(ttl: TimeInterval = 600, now: @escaping @Sendable () -> Date = { Date() }) {
        self.ttl = ttl
        self.now = now
    }

    public func hold(
        tool: String, arguments: JSONValue, summary: String, client: Client, proposedAfterFlaggedData: Bool,
        notices: [WriteNotice] = []
    ) -> PendingWrite {
        counter += 1
        let created = now()
        let write = PendingWrite(
            id: "w\(counter)",
            tool: tool,
            arguments: arguments,
            summary: summary,
            client: client,
            createdAt: created,
            expiresAt: created.addingTimeInterval(ttl),
            proposedAfterFlaggedData: proposedAfterFlaggedData,
            notices: notices
        )
        pending[write.id] = write
        return write
    }

    /// Removes the write and returns it so the caller can execute it.
    public func take(_ id: String) throws -> PendingWrite {
        guard let write = pending.removeValue(forKey: id) else { throw PendingWriteError.notFound }
        guard write.expiresAt > now() else { throw PendingWriteError.expired }
        return write
    }

    public func reject(_ id: String) throws {
        guard pending.removeValue(forKey: id) != nil else { throw PendingWriteError.notFound }
    }

    /// Writes the person can still confirm.
    public func waiting() -> [PendingWrite] {
        let t = now()
        return all().filter { $0.expiresAt > t }
    }

    public func all() -> [PendingWrite] {
        pending.values.sorted { $0.createdAt < $1.createdAt || ($0.createdAt == $1.createdAt && $0.id < $1.id) }
    }
}
