import AmooLogging
import AmooTools
import Foundation

/// One expanded `call`: which flow it ran and with what, for a plan to keep beside the flat steps.
struct FlowCallGroup: Equatable {
    /// The called file's name without `.amoo.json`.
    var name: String
    /// The names of the enclosing calls and this one: `checkout/sign-in`.
    var path: String
    /// The called file, relative to the top-level flow's directory.
    var flow: String
    /// The call's `with`, as written (after an enclosing call's parameters were substituted).
    var arguments: [String: String]
    /// The called flow's `vars` the call did not pass.
    var defaults: [String: String]
    /// The enclosing call's index in ``TestFlow/callGroups``, `nil` at the top level.
    var parent: Int?
}

/// Why a `call` step cannot be expanded.
struct FlowCallError: Error, CustomStringConvertible, Equatable {
    var description: String
}

/// Expands `call` steps: a flow that runs another flow file's steps in place, with parameters.
///
/// Expansion is hygienic substitution, done once when the flow loads. Inside the called flow,
/// `${name}` resolves from the call's `with`, then the called flow's own `vars` (its parameter
/// defaults); a `with` value is inserted as written, so its `${caller_var}` resolves in the caller's
/// scope when the step runs. Names neither defines (built-ins, extension-set vars, the environment)
/// stay `${name}` and resolve at run time, but a name only the caller defines is an error: a called
/// flow takes its inputs through `with`, so a bound helper never silently drops one. After expansion
/// the flow is flat, and the runner, `flow check` and `generate plan` all see one representation.
enum FlowCall {
    /// Calls nest at most this deep.
    static let maximumDepth = 8

    private static let logger = AmooLogger.forType(Self.self)

    /// A `call` step's `arguments` as written: `flow` (a relative path) and an optional `with` object
    /// of scalars. Returns the step's `arguments` and its `with` as text.
    static func decodeArguments(_ values: [String: Value]) throws -> ([String: String], [String: String]) {
        let accepted: Set = ["flow", "with"]
        if let unknown = values.keys.sorted().first(where: { !accepted.contains($0) }) {
            throw FlowCallError(
                description: unknownArgumentMessage(tool: FlowPseudoTool.call, key: unknown, accepted: accepted)
            )
        }
        guard let path = values["flow"]?.stringValue, !path.isEmpty else {
            throw FlowCallError(
                description: "call needs flow: the path of the flow file to run, relative to this one."
            )
        }
        var with: [String: String] = [:]
        switch values["with"] {
        case nil:
            break
        case let .object(object)?:
            for (key, value) in object {
                guard let text = scalarText(value) else {
                    throw FlowCallError(description: "call with.\(key) must be a string, number or boolean.")
                }
                with[key] = text
            }
        default:
            throw FlowCallError(description: "call with must be an object of parameter names to values.")
        }
        return (["flow": path], with)
    }

    private static func scalarText(_ value: Value) -> String? {
        switch value {
        case let .string(text): text
        case let .int(number): String(number)
        case let .double(number): String(number)
        case let .bool(flag): flag ? "true" : "false"
        default: nil
        }
    }

    /// `flow` with every `call` step replaced by the called flow's steps, recursively. `fileURL` is
    /// the file `flow` was read from; called paths resolve against its directory. `callerVariables`
    /// are the names the run defines on top of the flow's `vars` (`--var`), which a called flow must
    /// also not read. The called flows' `extensions` join the caller's.
    static func expand(_ flow: TestFlow, at fileURL: URL, callerVariables: Set<String> = []) throws -> TestFlow {
        guard flow.steps.contains(where: { $0.tool == FlowPseudoTool.call }) else { return flow }
        logger.debug("Expanding flow calls", context: "steps=\(flow.steps.count)")
        let root = fileURL.standardizedFileURL
        var state = Expansion(
            root: root.deletingLastPathComponent(),
            platform: flow.platform,
            callerNames: Set(flow.vars.keys).union(callerVariables),
            extensions: flow.extensions
        )
        var expanded = flow
        expanded.steps = try expandSteps(flow.steps, in: root, chain: [root], parent: nil, state: &state)
        expanded.extensions = state.extensions
        expanded.callGroups = state.groups
        logger.debug(
            "Expanded flow calls", context: "steps=\(expanded.steps.count) groups=\(state.groups.count)"
        )
        return expanded
    }

    /// What expansion accumulates across nested calls.
    private struct Expansion {
        let root: URL
        let platform: String
        let callerNames: Set<String>
        var extensions: [String]
        var groups: [FlowCallGroup] = []
    }

    private static func expandSteps(
        _ steps: [FlowStep],
        in fileURL: URL,
        chain: [URL],
        parent: Int?,
        state: inout Expansion
    ) throws -> [FlowStep] {
        var result: [FlowStep] = []
        for (index, step) in steps.enumerated() {
            guard step.tool == FlowPseudoTool.call else {
                result.append(step)
                continue
            }
            let at = "step \(index + 1) (call) in \(fileURL.lastPathComponent)"
            guard !step.optional else {
                throw FlowCallError(description: "\(at): a call cannot be optional; mark the steps inside it instead.")
            }
            let (calledURL, called) = try load(step, from: fileURL, at: at, platform: state.platform, chain: chain)
            guard let name = testName(forFlowAt: calledURL), !name.contains(".") else {
                throw FlowCallError(
                    description: "\(at): the called file's name, without .amoo.json, must not contain a dot."
                )
            }
            let with = step.callWith ?? [:]
            let parameters = try parameterValues(of: called, with: with, at: at)
            for prefix in called.extensionPrefixes where !state.extensions.contains(prefix) {
                state.extensions.append(prefix)
            }
            // Each repetition is its own group, so a plan can place each one.
            for _ in 0 ..< max(1, step.repeatCount ?? 1) {
                let id = state.groups.count
                state.groups.append(FlowCallGroup(
                    name: name,
                    path: parent.map { "\(state.groups[$0].path)/\(name)" } ?? name,
                    flow: relativePath(of: calledURL, from: state.root),
                    arguments: with,
                    defaults: called.vars.filter { with[$0.key] == nil },
                    parent: parent
                ))
                let inner = try called.steps.map { calledStep in
                    try substituting(calledStep, parameters: parameters, callerNames: state.callerNames, at: at)
                }
                let path = state.groups[id].path
                result += try expandSteps(inner, in: calledURL, chain: chain + [calledURL], parent: id, state: &state)
                    .map { innerStep in
                        var innerStep = innerStep
                        innerStep.onError = innerStep.onError ?? step.onError
                        innerStep.group = innerStep.group ?? path
                        innerStep.groupInstances.insert(id, at: 0)
                        return innerStep
                    }
            }
        }
        return result
    }

    /// `url` relative to `root` when it lies below it, else its full path.
    private static func relativePath(of url: URL, from root: URL) -> String {
        let base = root.standardizedFileURL.path.hasSuffix("/") ? root.standardizedFileURL.path
            : root.standardizedFileURL.path + "/"
        return url.path.hasPrefix(base) ? String(url.path.dropFirst(base.count)) : url.path
    }

    /// The called flow file, refused when absolute, missing, invalid, for another platform, already
    /// on the call chain, or too deep.
    private static func load(
        _ step: FlowStep,
        from fileURL: URL,
        at: String,
        platform: String,
        chain: [URL]
    ) throws -> (URL, TestFlow) {
        let path = step.arguments["flow"] ?? ""
        guard !path.hasPrefix("/"), !path.hasPrefix("~") else {
            throw FlowCallError(description: "\(at): flow must be a path relative to this file, got \(path).")
        }
        let calledURL = fileURL.deletingLastPathComponent().appending(path: path).standardizedFileURL
        if chain.contains(calledURL) {
            let names = (chain + [calledURL]).map(\.lastPathComponent).joined(separator: " -> ")
            throw FlowCallError(description: "\(at): flows call each other in a cycle: \(names).")
        }
        guard chain.count <= maximumDepth else {
            throw FlowCallError(description: "\(at): calls nest deeper than \(maximumDepth).")
        }
        let called: TestFlow
        do {
            called = try JSONDecoder().decode(TestFlow.self, from: Data(contentsOf: calledURL))
        } catch let error as DecodingError {
            throw FlowCallError(
                description: "\(at): \(calledURL.path) is not a valid flow: \(flowDecodingMessage(error))"
            )
        } catch {
            throw FlowCallError(description: "\(at): cannot read \(calledURL.path): \(error.localizedDescription)")
        }
        guard called.platform.lowercased() == platform.lowercased() else {
            throw FlowCallError(
                description: "\(at): \(calledURL.lastPathComponent) is a \(called.platform) flow, not \(platform)."
            )
        }
        return (calledURL, called)
    }

    /// The called flow's parameters: its `vars` defaults, overridden by `with`. A `with` key the
    /// called flow neither declares nor uses is refused, with the names it accepts.
    private static func parameterValues(
        of called: TestFlow,
        with: [String: String],
        at: String
    ) throws -> [String: Parameter] {
        let referenced = Set(called.steps.flatMap { step in
            (Array(step.arguments.values) + Array((step.callWith ?? [:]).values))
                .flatMap { flowVariableReferences(in: $0) }
        })
        let accepted = Set(called.vars.keys).union(referenced)
        if let unknown = with.keys.sorted().first(where: { !accepted.contains($0) }) {
            let names = accepted.sorted().joined(separator: ", ")
            throw FlowCallError(
                description: "\(at): the called flow takes no parameter \(unknown)."
                    + " It accepts: \(names.isEmpty ? "none" : names)."
            )
        }
        var parameters = called.vars.mapValues(Parameter.default)
        for (key, value) in with {
            parameters[key] = .passed(value)
        }
        return parameters
    }

    /// A called flow's parameter: passed in `with` (inserted as written, in the caller's scope) or
    /// its own default (resolved again in the called flow's scope).
    enum Parameter {
        case passed(String)
        case `default`(String)
    }

    private static func substituting(
        _ step: FlowStep,
        parameters: [String: Parameter],
        callerNames: Set<String>,
        at: String
    ) throws -> FlowStep {
        var step = step
        func resolve(_ text: String) throws -> String {
            try substitute(text, parameters: parameters, callerNames: callerNames, at: at, resolving: [])
        }
        step.arguments = try step.arguments.mapValues(resolve)
        step.callWith = try step.callWith?.mapValues(resolve)
        step.extensionArguments = try step.extensionArguments?.mapValues { try substitute($0, resolve) }
        return step
    }

    private static func substitute(_ value: Value, _ resolve: (String) throws -> String) throws -> Value {
        switch value {
        case let .string(text): try .string(resolve(text))
        case let .array(items): try .array(items.map { try substitute($0, resolve) })
        case let .object(object): try .object(object.mapValues { try substitute($0, resolve) })
        default: value
        }
    }

    private static func substitute(
        _ text: String,
        parameters: [String: Parameter],
        callerNames: Set<String>,
        at: String,
        resolving: [String]
    ) throws -> String {
        var output = ""
        var rest = Substring(text)
        while let open = rest.range(of: "${"), let close = rest[open.upperBound...].firstIndex(of: "}") {
            output += rest[..<open.lowerBound]
            let name = String(rest[open.upperBound ..< close])
            switch parameters[name] {
            case let .passed(value)?:
                output += value
            case let .default(value)?:
                guard !resolving.contains(name) else {
                    throw FlowCallError(description: "\(at): the called flow's var \(name) refers to itself.")
                }
                output += try substitute(
                    value, parameters: parameters, callerNames: callerNames, at: at, resolving: resolving + [name]
                )
            case nil where callerNames.contains(name):
                throw FlowCallError(
                    description: "\(at): the called flow uses ${\(name)}, which only the calling flow defines;"
                        + " pass it in with."
                )
            case nil:
                output += rest[open.lowerBound ... close]
            }
            rest = rest[rest.index(after: close)...]
        }
        return output + rest
    }
}
