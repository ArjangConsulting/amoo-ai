import StudioProtocol

/// The step key `warm_relaunch_ok`: the flow's author accepts that a relaunch step keeps the app's
/// process in a generated Android test, where `amoo flow` starts a new one, so `amoo generate test`
/// does not warn about that relaunch.
enum FlowWarmRelaunch {
    static let key = RelaunchConfiguration.warmRelaunchOKKey

    /// The steps of `flow`, its calls expanded, that set the key and are not a `device_launch_app`
    /// after the flow's first launch. The first launch starts the generated test's own process.
    static func misplaced(in flow: TestFlow) -> [FlowCheckFinding] {
        let firstLaunch = flow.steps.firstIndex { flowLaunchTools.contains($0.tool) }
        return flow.steps.enumerated().compactMap { index, step in
            guard step.warmRelaunchOK else { return nil }
            let message: String
            if step.tool != "device_launch_app" {
                message = "\(key) accepts a relaunch, so it belongs on a device_launch_app step, not \(step.tool)."
            } else if index == firstLaunch {
                message = "\(key) accepts a relaunch, and this is the flow's first launch. Drop it here and"
                    + " set it on the later device_launch_app it is meant for."
            } else {
                return nil
            }
            return FlowCheckFinding(
                code: "misplaced_step_key", step: index + 1, tool: step.tool, key: key, message: message
            )
        }
    }

    /// The arguments `step`'s action carries into a plan: `arguments`, with the acknowledgement when
    /// the step makes one.
    static func planArguments(_ arguments: [String: String], of step: FlowStep) -> [String: String] {
        guard step.warmRelaunchOK else { return arguments }
        return arguments.merging([RelaunchConfiguration.warmRelaunchOKKey: "true"]) { $1 }
    }
}
