import AmooCore
import AmooTools

extension FlowPseudoTool {
    /// The arguments of each flow-only step, in the form `amoo capabilities --tool` reports for a
    /// device tool. `wait_for` without `idle` runs `assert_visible`, so it takes that tool's arguments.
    static let definitions: [String: ToolDefinition] = {
        let assertVisible = ToolCatalog().toolDefinitions().first { $0.name == "assert_visible" }
        var waitForProperties = assertVisible?.properties ?? [:]
        waitForProperties["idle"] = ToolInputProperty(
            type: "boolean", description: "Wait until the screen stops changing instead of for an element"
        )
        waitForProperties["stable_ms"] = ToolInputProperty(
            type: "integer", description: "With idle: how long the screen must stay unchanged. Defaults to 500"
        )
        waitForProperties["timeout_ms"] = ToolInputProperty(
            type: "integer", description: "How long to wait. Defaults to 10000"
        )
        return [
            wait: ToolDefinition(
                name: wait,
                description: "Flow-only step: sleep for duration_ms (0-600000) or seconds.",
                properties: [
                    "duration_ms": ToolInputProperty(type: "integer", description: "Milliseconds to wait"),
                    "seconds": ToolInputProperty(type: "number", description: "Seconds to wait")
                ]
            ),
            waitFor: ToolDefinition(
                name: waitFor,
                description: "Flow-only step: wait for an element (id, label or contains_text, as assert_visible)"
                    + " or, with idle=true, for the screen to stop changing.",
                properties: waitForProperties
            ),
            screenshot: ToolDefinition(
                name: screenshot,
                description: "Flow-only step: save the screen as <output-dir>/NN-<name>.png, numbered by step."
                    + " Without name, the step's own name.",
                properties: ["name": ToolInputProperty(type: "string", description: "File name stem")]
            )
        ]
    }()

    /// The arguments `wait_for` takes with `idle=true`; element selectors mean nothing there.
    static let idleWaitArguments: Set = ["idle", "stable_ms", "timeout_ms"]

    /// What is wrong with a flow-only step's `arguments`, as a run would refuse it; empty when nothing.
    /// Unknown arguments come first, one message each, then at most one other problem.
    static func problems(tool: String, arguments: [String: String]) -> [FlowArgumentProblem] {
        guard let definition = definitions[tool] else { return [] }
        let idle = tool == waitFor && boolFlowArgument(arguments["idle"]) == true
        let accepted = idle ? idleWaitArguments : Set(definition.properties.keys)
        let shown = idle ? "wait_for with idle=true" : tool
        var problems = arguments.keys.sorted().filter { !accepted.contains($0) }.map { key in
            FlowArgumentProblem(
                code: "unknown_argument",
                key: key,
                message: unknownArgumentMessage(tool: shown, key: key, accepted: accepted)
            )
        }
        let known = arguments.filter { accepted.contains($0.key) }
        switch tool {
        case wait:
            let milliseconds = known["duration_ms"].flatMap(Int.init)
                ?? known["seconds"].flatMap(Double.init).flatMap { Int(exactly: ($0 * 1000).rounded(.towardZero)) }
            if milliseconds.map({ (0 ... 600_000).contains($0) }) != true {
                problems.append(FlowArgumentProblem(
                    code: "invalid_argument", key: nil, message: "wait needs duration_ms (0-600000) or seconds."
                ))
            }
        case waitFor where !idle:
            guard known["id"] != nil || known["label"] != nil || known["contains_text"] != nil else {
                problems.append(FlowArgumentProblem(
                    code: "invalid_argument",
                    key: nil,
                    message: "wait_for needs id, label or contains_text, or idle=true."
                ))
                break
            }
            if let refusal = ToolCatalog.validateArguments(
                tool: "assert_visible", arguments: flowWaitAssertionArguments(known)
            ) {
                problems.append(FlowArgumentProblem(code: "invalid_argument", key: nil, message: refusal.content))
            }
        default:
            break
        }
        return problems
    }
}

/// One thing wrong with a step's arguments.
struct FlowArgumentProblem: Equatable {
    var code: String
    var key: String?
    var message: String
}

/// The message a run gives for an argument `tool` does not take, naming the snake_case one when meant.
func unknownArgumentMessage(tool: String, key: String, accepted: Set<String>) -> String {
    let snake = SnakeCase.converting(key)
    let hint = snake != key && accepted.contains(snake) ? " Did you mean \(snake)?" : ""
    return "Unknown argument for \(tool): \(key).\(hint) Accepted: \(accepted.sorted().joined(separator: ", "))."
}
