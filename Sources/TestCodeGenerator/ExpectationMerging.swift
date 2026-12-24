import StudioProtocol

/// Merges a tap's `expect_*` check into the step after it when that step uses the same element.
///
/// The session compiler writes the expectation as a first-match `assert_visible` after its tap. The next
/// step looks the element up again, by a query that needs exactly one match, and waits for it again. That
/// second lookup alone checks as much, once it waits as the expectation did: until the element is visible,
/// within the expectation's timeout. So the expectation is dropped and the next step carries its wait.
///
/// Only the derived check is merged, never an authored assertion, and only into a step that acts on the
/// element or checks a property of it. Code the app owns (a bound helper or assertion) is left alone,
/// since what it waits for is unknown.
enum ExpectationMerging {
    struct Result {
        var operations: [StudioToolOperation]
        /// For each of `operations`, its index in the plan it came from.
        var sources: [Int]
    }

    /// Set on a merged step whose own wait asks only that the element exists, so it waits for a visible one.
    private static let visibleArgument = "expected_visible"

    /// Steps whose own wait already needs a visible element.
    private static let visibleSteps: Set<StudioTool> = [
        .tapElement, .setText, .swipeInDirection, .pinch, .assertVisible
    ]
    /// Checks that wait for the element, then read it once.
    private static let presenceSteps: Set<StudioTool> = [.assertText, .assertValue]
    /// Checks that wait for the element, then for its state within the same timeout.
    private static let stateSteps: Set<StudioTool> = [
        .assertSelected, .assertChecked, .assertStateDescription, .assertEnabled
    ]

    private static let selectorKeys = ["id", "label", "contains_text"]
    private static let expectationKeys = Set(selectorKeys + ["first", "timeout_ms", "name_hint"])

    /// `test` with its plan's operations merged.
    /// - Parameter mergesStateChecks: `false` for an emitter that waits for the element and its state in
    ///   one call, which repeats nothing and would lose the expectation's share of the time.
    static func merging(_ test: StudioAuthoredTest, mergesStateChecks: Bool = true) -> StudioAuthoredTest {
        guard let plan = test.compiledPlan, let operations = plan.toolOperations else { return test }
        let merged = merge(test, mergesStateChecks: mergesStateChecks)
        guard merged.operations.count < operations.count else { return test }
        return test.replacingPlan(plan.replacingToolOperations(merged.operations))
    }

    static func merge(_ test: StudioAuthoredTest, mergesStateChecks: Bool = true) -> Result {
        let operations = test.compiledPlan?.toolOperations ?? []
        let excluded = (test.compiledPlan?.excludedWarnings ?? []).map(\.actionIndex)
        let bindings = test.testContext?.assertionBindings ?? [:]
        var result = Result(operations: [], sources: [])
        var pending: StudioToolOperation?
        for (index, operation) in operations.enumerated() {
            var current = operation
            // An optional tap's own check belongs to the tap's block, where a skipped tap skips it too.
            if operation.isOptional, index > 0, operations[index - 1].isOptional,
               isExpectation(operation, of: operations[index - 1], orAbsence: true), let tap = result.operations.last {
                result.operations[result.operations.count - 1] = OptionalSteps.carrying(operation, by: tap)
                continue
            }
            if let expectation = pending {
                current = merged(expectation, into: operation)
                pending = nil
            } else if index > 0, index + 1 < operations.count,
                      isExpectation(operation, of: operations[index - 1]),
                      bindings[operation.tool] == nil, bindings[operations[index + 1].tool] == nil,
                      canMerge(operation, into: operations[index + 1], mergesStateChecks: mergesStateChecks),
                      !separated(operation, operations[index + 1], by: excluded) {
                pending = operation
                continue
            }
            result.operations.append(current)
            result.sources.append(index)
        }
        return result
    }

    /// Whether `operation` was merged with an expectation its own wait would not have met.
    static func needsVisible(_ operation: StudioToolOperation) -> Bool {
        operation.arguments[visibleArgument] != nil
    }

    /// The compiler gives the check its tap's `step-<n>` id; an authored assertion has one of its own.
    /// `orAbsence` counts the check of an `expect_absent` too, and one bound to a context helper.
    private static func isExpectation(
        _ operation: StudioToolOperation,
        of tap: StudioToolOperation,
        orAbsence: Bool = false
    ) -> Bool {
        (operation.tool == StudioTool.assertVisible.rawValue
            || orAbsence && operation.tool == StudioTool.assertNotVisible.rawValue)
            && tap.tool == StudioTool.tapElement.rawValue
            && operation.id == tap.id && (orAbsence || operation.helper == nil)
            && operation.arguments["first"] == "true"
            && operation.arguments.keys.allSatisfy(expectationKeys.contains)
    }

    private static func canMerge(
        _ expectation: StudioToolOperation,
        into next: StudioToolOperation,
        mergesStateChecks: Bool
    ) -> Bool {
        // An optional step's wait fails nothing, so it cannot stand in for a required check.
        guard !expectation.isOptional, !next.isOptional,
              let tool = StudioTool(rawValue: next.tool), next.helper == nil,
              next.arguments["index"] == nil, (next.arguments["parent_id"] ?? "").isEmpty,
              selector(of: expectation, tool: .assertVisible) == selector(of: next, tool: tool)
        else { return false }
        if stateSteps.contains(tool) {
            return mergesStateChecks && expectation.arguments["timeout_ms"] == next.arguments["timeout_ms"]
        }
        return visibleSteps.contains(tool) || presenceSteps.contains(tool)
    }

    private static func selector(of operation: StudioToolOperation, tool: StudioTool) -> [String?] {
        selectorKeys.map { key in
            let scoped = tool == .swipeInDirection && key != "contains_text"
            return operation.arguments[scoped ? "element_\(key)" : key]
        }
    }

    /// Whether an action that did not compile ran between the two, where a failing statement goes.
    private static func separated(
        _ expectation: StudioToolOperation,
        _ next: StudioToolOperation,
        by excluded: [Int]
    ) -> Bool {
        guard !excluded.isEmpty else { return false }
        guard let from = UncompiledSteps.actionIndex(of: expectation), let to = UncompiledSteps.actionIndex(of: next)
        else { return true }
        return excluded.contains { from < $0 && $0 < to }
    }

    private static func merged(
        _ expectation: StudioToolOperation,
        into next: StudioToolOperation
    ) -> StudioToolOperation {
        var arguments = next.arguments
        arguments["timeout_ms"] = expectation.arguments["timeout_ms"]
        if let tool = StudioTool(rawValue: next.tool), !visibleSteps.contains(tool) {
            arguments[visibleArgument] = "true"
        }
        return next.replacingArguments(arguments)
    }
}
