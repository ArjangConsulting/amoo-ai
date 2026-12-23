import SessionCompiler
import StudioProtocol

/// A plan holds no `wait` steps, since a generated test waits for what each step needs. A pause before
/// an `assert_absent`, or before an extension's check of an exact request count, is different: it gives
/// something unwanted time to happen, and the generated check does not wait for that. `generate plan`
/// records a warning for it.
enum DroppedWaits {
    /// One warning per `assert_absent` or exact-count step of `flow`, its calls expanded, that a `wait`
    /// precedes with no step that drives the app between them. `actionSteps` gives each plan action's flow step index.
    static func warnings(for flow: TestFlow, actionSteps: [Int]) -> [StudioPlanWarning] {
        var waits: [String] = []
        var warnings: [StudioPlanWarning] = []
        for (index, step) in flow.steps.enumerated() {
            let arguments = step.arguments.mapValues { FlowVariableText.filling($0, from: flow.vars) }
            if step.tool == FlowPseudoTool.wait {
                waits.append("\(index + 1) (\(duration(arguments, repeats: step.repeatCount)))")
                continue
            }
            guard let (tool, _) = flowStepForPlan(step) else { continue }
            if StudioExtensionCode.isExtensionTool(tool) {
                if let count = exactCount(tool: tool, arguments: arguments), !waits.isEmpty,
                   let action = actionSteps.firstIndex(of: index) {
                    warnings.append(warning(waits: waits, step: index + 1, action: action, tool: tool, count: count))
                }
                continue
            }
            guard flowIntent(forTool: tool, arguments: arguments) != .testStep else {
                waits = []
                continue
            }
            guard tool == "assert_absent", !waits.isEmpty, let action = actionSteps.firstIndex(of: index) else {
                continue
            }
            warnings.append(warning(waits: waits, step: index + 1, action: action, arguments: arguments))
        }
        return warnings
    }

    /// The count an extension's `assert_*` step states as `times`, `0` included, or `nil` for any other
    /// step. An extension's arguments are its own; a whole number under that name is an exact count,
    /// which one more request breaks. The `times` of a step that asserts nothing sets something up.
    private static func exactCount(tool: String, arguments: [String: String]) -> Int? {
        guard FlowExtensionTool(toolName: tool)?.step.hasPrefix("assert_") == true else { return nil }
        return arguments["times"].flatMap(Int.init)
    }

    private static func duration(_ arguments: [String: String], repeats: Int?) -> String {
        let parts = arguments.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return (parts + [repeats.map { "repeat=\($0)" }].compactMap(\.self)).joined(separator: ", ")
    }

    private static func warning(
        waits: [String],
        step: Int,
        action: Int,
        arguments: [String: String]
    ) -> StudioPlanWarning {
        let selector = SessionPlanCompiler.selectorSummary(arguments)
        return StudioPlanWarning(
            kind: .notApplicable,
            actionIndex: action,
            toolName: "assert_absent",
            reason: "\(named(waits)) before assert_absent at flow step \(step)\(selector.map { " (\($0))" } ?? "")"
                + " \(waits.count == 1 ? "is" : "are") not in the generated test, whose check passes as soon as the"
                + " element is absent, so it misses one that would appear during the pause. Before the absence check,"
                + " assert something visible that shows the screen is done, or keep this check in the flow.",
            category: .waitBeforeAbsenceDropped,
            selector: selector
        )
    }

    private static func warning(
        waits: [String],
        step: Int,
        action: Int,
        tool: String,
        count: Int
    ) -> StudioPlanWarning {
        StudioPlanWarning(
            kind: .notApplicable,
            actionIndex: action,
            toolName: tool,
            reason: "\(named(waits)) before \(tool) at flow step \(step) (times=\(count))"
                + " \(waits.count == 1 ? "is" : "are") not in the generated test, whose check can pass as soon as the"
                + " count is \(count), so it can miss a request that would arrive during the pause. Before the check,"
                + " assert something visible that shows the app is done, or keep this check in the flow.",
            category: .waitBeforeAbsenceDropped
        )
    }

    private static func named(_ waits: [String]) -> String {
        (waits.count == 1 ? "the wait at flow step " : "the waits at flow steps ") + waits.joined(separator: ", ")
    }
}
