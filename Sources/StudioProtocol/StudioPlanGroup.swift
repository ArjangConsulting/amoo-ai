/// A called flow (a flow `call` step) as a plan keeps it: which flow ran, with what, and which of the
/// plan's actions it produced. The operations stay flat; a group only marks a range of them, so a
/// reader that does not know groups emits the expanded steps.
public struct StudioPlanGroup: Codable, Equatable, Sendable {
    /// `group-1`, `group-2`, … in the order the calls run.
    public var id: String
    /// The called file's name without `.amoo.json`, e.g. `sign-in`.
    public var name: String
    /// The called file, relative to the top-level flow's directory.
    public var flow: String
    /// The call's `with`, as written: values may hold the calling flow's `${name}`.
    public var arguments: [String: String]
    /// The called flow's `vars` the call did not pass. `nil` when there are none.
    public var defaults: [String: String]?
    /// The first and last action index the group produced, inclusive: the numbers in `step-<n>`
    /// operation ids. A group that produced no action has `lastAction == firstAction - 1`, placed
    /// before the next action.
    public var firstAction: Int
    public var lastAction: Int
    /// The enclosing group's `id` for a nested call; `nil` at the top level.
    public var parent: String?

    public init(
        id: String,
        name: String,
        flow: String,
        arguments: [String: String],
        defaults: [String: String]? = nil,
        firstAction: Int,
        lastAction: Int,
        parent: String? = nil
    ) {
        self.id = id
        self.name = name
        self.flow = flow
        self.arguments = arguments
        self.defaults = defaults
        self.firstAction = firstAction
        self.lastAction = lastAction
        self.parent = parent
    }
}
