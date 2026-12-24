import StudioProtocol

/// What a plan keeps of the steps a flow marks `"optional": true`.
enum OptionalFlowSteps {
    /// The indexes of the plan's actions whose step is optional. `actionSteps` gives each action's flow
    /// step index.
    static func actions(of flow: TestFlow, actionSteps: [Int]) -> Set<Int> {
        Set(actionSteps.indices.filter { flow.steps[actionSteps[$0]].optional })
    }

    /// A warning for each optional step that launches the app the test runs against, which the generated
    /// test requires: its first `device_launch_app`, and any `start_session`. Neither is an action.
    static func launchWarnings(for flow: TestFlow, actionSteps: [Int]) -> [StudioPlanWarning] {
        let first = flow.steps.firstIndex { ["device_launch_app", "start_session"].contains($0.tool) }
        return flow.steps.enumerated().compactMap { index, step in
            guard step.optional, index == first || step.tool == "start_session" else { return nil }
            return StudioPlanWarning(
                kind: .approximate,
                actionIndex: actionSteps.count { $0 < index },
                toolName: step.tool,
                reason: "optional in the flow, but it launches the app the test runs against, so the generated"
                    + " test requires it"
            )
        }
    }
}
