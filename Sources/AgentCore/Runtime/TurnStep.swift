/// What the agent is doing right now, for the person to see while they wait. It never carries
/// anything a model wrote: an answer is shown only after the output guard has passed it.
public enum TurnStep: Sendable, Equatable {
    /// A model started on the message.
    case thinking(Tier)
    /// A tool the policy allows is running.
    case tool(String)
    /// A tool returned and the model has the result.
    case answering
    /// The answer is being checked against the data.
    case reviewing
    /// The check failed and the same model is trying again.
    case correcting
}
