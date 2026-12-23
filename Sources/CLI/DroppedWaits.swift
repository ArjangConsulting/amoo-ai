import SessionCompiler
import StudioProtocol

/// A plan holds no `wait` steps, since a generated test waits for what each step needs. A pause before
/// an `assert_absent` is different: it gives something unwanted time to appear, and the generated
/// check passes as soon as the element is absent. `generate plan` records a warning for it.
enum DroppedWaits {
    /// One warning per `assert_absent` step of `flow`, its calls expanded, that a `wait` precedes with
    /// no step that drives the app between them. `actionSteps` gives each plan action's flow step index.
    static func warnings(for flow: TestFlow, actionSteps: [Int]) -> [StudioPlanWarning] {
        var waits: [String] = []
        var warnings: [StudioPlanWarning] = []
        for (index, step) in flow.steps.enumerated() {
            let arguments = step.arguments.mapValues { FlowVariableText.filling($0, from: flow.vars) }
            if step.tool == FlowPseudoTool.wait {
                waits.append("\(index + 1) (\(duration(arguments, repeats: step.repeatCount)))")
                continue
            }
            guard let (tool, _) = flowStepForPlan(step), !StudioExtensionCode.isExtensionTool(tool) else { continue }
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
        let named = (waits.count == 1 ? "the wait at flow step " : "the waits at flow steps ")
            + waits.joined(separator: ", ")
        return StudioPlanWarning(
            kind: .notApplicable,
            actionIndex: action,
            toolName: "assert_absent",
            reason: "\(named) before assert_absent at flow step \(step)\(selector.map { " (\($0))" } ?? "")"
                + " \(waits.count == 1 ? "is" : "are") not in the generated test, whose check passes as soon as the"
                + " element is absent, so it misses one that would appear during the pause. Before the absence check,"
                + " assert something visible that shows the screen is done, or keep this check in the flow.",
            category: .waitBeforeAbsenceDropped,
            selector: selector
        )
    }
}
