import AmooCore
import AmooTools
import Foundation
import StudioProtocol

/// One step of a flow as it runs, with where it came from.
struct ExpandedFlowStep {
    /// The step's index in the flow.
    var index: Int
    /// The step with the flow's `${name}` references resolved.
    var step: TestFlow.Step
    /// The step as the flow wrote it.
    var written: TestFlow.Step
}

/// The flow's steps as they run: `${name}` references resolved and each repeat its own step.
///
/// A terminate of the app before its first launch is left out. It forces a cold start when the flow
/// runs, and a generated test always launches the app fresh, so it has nothing to compile to.
func expandedSteps(of flow: TestFlow) -> [ExpandedFlowStep] {
    let firstLaunch = flow.steps.firstIndex { $0.tool == "device_launch_app" || $0.tool == "start_session" }
    let firstLaunchedApp = firstLaunch.flatMap { flow.steps[$0].arguments["app_id"] }
        .map { FlowVariableText.filling($0, from: flow.vars) }
    return flow.steps.enumerated().flatMap { index, step -> [ExpandedFlowStep] in
        var resolved = step
        var written = step
        resolved.arguments = step.arguments.mapValues { FlowVariableText.filling($0, from: flow.vars) }
        if let firstLaunch, index < firstLaunch, step.tool == "device_terminate_app",
           resolved.arguments["app_id"] == firstLaunchedApp {
            return []
        }
        if let arguments = step.extensionArguments {
            // The extension that writes this step's code reads its arguments as JSON, as `amoo flow` sent them.
            let filled = Value.object(arguments)
                .mappingStrings { FlowVariableText.filling($0, from: flow.vars) }
            resolved.arguments = [StudioExtensionCode.argumentsJSONArgument: filled.jsonText]
            written.arguments = [StudioExtensionCode.argumentsJSONArgument: Value.object(arguments).jsonText]
        }
        return Array(
            repeating: ExpandedFlowStep(index: index, step: resolved, written: written),
            count: max(1, step.repeatCount ?? 1)
        )
    }
}
