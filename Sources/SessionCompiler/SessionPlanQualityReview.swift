import StudioProtocol
import TestSession

/// Advisory checks for recordings that compile but can pass without proving the intended state.
public enum SessionPlanQualityReview {
    /// The visible-copy warnings for the compiled `operations`, then the checks of `actions`.
    public static func warnings(
        for actions: [SessionAction],
        operations: [StudioToolOperation],
        labelExpressions: [String: String],
        optionalActions: Set<Int> = []
    ) -> [StudioPlanWarning] {
        visibleCopyWarnings(for: operations, labelExpressions: labelExpressions)
            + warnings(for: actions, optionalActions: optionalActions)
    }

    /// The checks of `actions`. An optional one, whose failure the test ignores, proves nothing and
    /// changes nothing a check has to follow, so it is left out, except that an optional restart may
    /// have taken everything shown before it off the screen.
    public static func warnings(
        for actions: [SessionAction],
        optionalActions: Set<Int> = []
    ) -> [StudioPlanWarning] {
        var result: [StudioPlanWarning] = []
        var observed = Set<String>()
        // Everything an earlier step proved was on screen, for a tap that expects its element to go.
        var shown = ShownElements()
        var lastMutation: Int?
        for (index, action) in actions.enumerated() {
            guard shown.isReviewed(action, optional: optionalActions.contains(index)) else { continue }
            let tool = action.toolName
            let target = selector(action.arguments)
            shown.record(action)
            if let expectation = SessionPlanCompiler.tapPostcondition(action) {
                if expectation.toolName == "assert_visible" {
                    shown.insert(expectation.arguments)
                } else if !shown.remove(expectation.arguments) {
                    result.append(unshownAbsence(index, expectation))
                }
            }
            if tool.hasPrefix("assert_") {
                if tool == "assert_absent", let target, !observed.contains(target) {
                    result.append(warning(
                        index,
                        tool,
                        "Absence has no prior positive assertion for this target; "
                            + "verify the starting state or assert the resulting state."
                    ))
                }
                if tool == "assert_visible", let target {
                    observed.insert(target)
                }
                lastMutation = nil
            }
            if ["tap_element", "set_text", "type_text", "press_back", "swipe_in_direction"].contains(tool) {
                // A tap with `expect_*` carries its own postcondition, which compiles to an assertion.
                lastMutation = SessionPlanCompiler.tapPostcondition(action) == nil ? index : nil
            }
        }
        if let index = lastMutation {
            result.append(warning(
                index,
                actions[index].toolName,
                "Final mutation has no following semantic assertion; "
                    + "verify its result, including cleanup such as signing out."
            ))
        }
        return result
    }

    /// The warning for a tap's `expect_absent` on an element no earlier step showed.
    ///
    /// Live, an element missing before the tap is `already_satisfied`: the run passes without looking
    /// after the tap. The generated test does look, so it can fail where the flow passed. The check is
    /// kept as authored, since it is what the flow claims.
    private static func unshownAbsence(_ index: Int, _ expectation: SessionAction) -> StudioPlanWarning {
        let selector = SessionPlanCompiler.selectorSummary(expectation.arguments.filter { $0.key != "first" })
        return StudioPlanWarning(
            kind: .approximate,
            actionIndex: index,
            toolName: "tap_element",
            reason: "expect_absent names an element\(selector.map { " (\($0))" } ?? "") that no earlier step showed."
                + " If it is not on screen before the tap, the flow passes as already_satisfied without looking"
                + " after it, while the generated test waits for the element to be absent after the tap and fails"
                + " if the tap brings it up. Assert it visible before the tap, or expect what the tap shows instead.",
            category: .expectAbsentNeverShown,
            selector: selector
        )
    }

    /// One warning per compiled operation that acts on an element it finds by text with no id: the
    /// same steps `generate test` counts, read through the same rule, since teams gate on these.
    public static func visibleCopyWarnings(
        for operations: [StudioToolOperation],
        labelExpressions: [String: String] = [:]
    ) -> [StudioPlanWarning] {
        operations.compactMap { operation in
            guard operation.textSelector(labelExpressions: labelExpressions) != nil,
                  operation.id.hasPrefix("step-"), let index = Int(operation.id.dropFirst("step-".count))
            else { return nil }
            return warning(
                index,
                operation.tool,
                "Visible-copy selector depends on locale; prefer a stable accessibility identifier."
            )
        }
    }

    private static func selector(_ arguments: [String: String]) -> String? {
        for key in ["element_id", "id", "element_label", "label", "text", "contains_text"] {
            if let value = arguments[key], !value.isEmpty {
                let category = ["element_id", "id"].contains(key) ? "id" : "label"
                return "\(category):\(value)"
            }
        }
        return nil
    }

    private static func warning(_ index: Int, _ tool: String, _ reason: String) -> StudioPlanWarning {
        StudioPlanWarning(kind: .approximate, actionIndex: index, toolName: tool, reason: reason)
    }
}
