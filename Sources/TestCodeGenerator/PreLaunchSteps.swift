import StudioProtocol

/// The operations a plan runs before the app's first launch (`StudioCompiledPlan.preLaunchOperations`),
/// taken out of the test body so an emitter can place their lines ahead of its launch.
///
/// Only a flow extension's step can run there: its lines are plain code with no app to act on. A
/// built-in step before the launch, or a harness that launches the app before any generated code
/// runs, is refused rather than moved after the launch.
enum PreLaunchSteps {
    struct Split {
        /// The pre-launch operations' lines, in flow order.
        var lines: [String]
        /// The test with only the operations that run after the launch.
        var test: StudioAuthoredTest

        /// `lines` as statements at the test method's indent, each ending in a newline.
        var statements: String {
            PreLaunchSteps.statements(lines, indent: "        ")
        }
    }

    /// `split(_:target:)` for an emitter, which first requires the test to have compiled operations.
    static func emitterSplit(_ test: StudioAuthoredTest, target: String) throws -> Split {
        guard test.compiledPlan?.toolOperations?.isEmpty == false else {
            throw TestCodeGeneratorError.missingCompiledPlan
        }
        return try split(test, target: target)
    }

    static func split(_ test: StudioAuthoredTest, target: String) throws -> Split {
        guard var plan = test.compiledPlan, let count = plan.preLaunchOperations, count > 0,
              let operations = plan.toolOperations
        else { return Split(lines: [], test: test) }
        let before = operations.prefix(count)
        var lines: [String] = []
        for operation in before {
            guard let code = StudioExtensionCode.lines(of: operation) else {
                let reason = StudioExtensionCode.isExtensionTool(operation.tool)
                    ? "it runs before the app's first launch, and its extension supplied no code for it;"
                    + " generate the test with `amoo generate test`, which asks the extension"
                    : "it runs before the app's first launch, where only a flow extension's step can run;"
                    + " move it after the flow's device_launch_app or start_session"
                throw TestCodeGeneratorError.unsupportedOnTarget(tool: operation.tool, target: target, reason: reason)
            }
            lines += code
        }
        if test.testContext?.harnessLaunchesApp == true {
            throw TestCodeGeneratorError.unsupportedOnTarget(
                tool: stepName(of: before[before.startIndex]),
                target: "a test context whose harness launches the app (harnessLaunchesApp)",
                reason: "the flow runs this step before the app's first launch, but the harness launches the"
                    + " app before any generated code runs; prepare it in the harness, or move the step"
                    + " after the flow's launch"
            )
        }
        plan = plan.replacingToolOperations(Array(operations.dropFirst(count)))
        plan.preLaunchOperations = nil
        return Split(lines: lines, test: test.replacingPlan(plan))
    }

    /// The flow step an extension operation was written for, else its tool.
    static func stepName(of operation: StudioToolOperation) -> String {
        operation.arguments[StudioExtensionCode.stepArgument] ?? operation.tool
    }

    /// `lines` as statements at `indent`, each ending in a newline; a blank line stays blank.
    static func statements(_ lines: [String], indent: String) -> String {
        lines.map { $0.isEmpty ? "\n" : "\(indent)\($0)\n" }.joined()
    }
}
