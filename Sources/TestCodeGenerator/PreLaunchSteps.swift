import Foundation
import StudioProtocol

/// The operations a plan runs before the app's first launch (`StudioCompiledPlan.preLaunchOperations`),
/// taken out of the test body so an emitter can place their lines ahead of its launch.
///
/// Only a flow extension's step can run there: its lines are plain code with no app to act on. A
/// built-in step before the launch, or a harness that launches the app before any generated code
/// runs, is refused rather than moved after the launch.
enum PreLaunchSteps {
    /// A local a pre-launch step declares and a step after the launch uses.
    struct CrossingUse {
        var name: String
        var declaredBy: String
        var usedBy: String
    }

    struct Split {
        /// The pre-launch operations' lines, in flow order.
        var lines: [String]
        /// The test with only the operations that run after the launch.
        var test: StudioAuthoredTest
        /// Each name a pre-launch step declares as a local (`let mark = …`, `val mark = …`), with that
        /// step's name.
        var declared: [String: String] = [:]

        /// A name a pre-launch step declares that a step after the launch uses, with both steps, or
        /// `nil` when none is. Where pre-launch code lands in a scope of its own, that use cannot see it.
        var crossingUse: CrossingUse? {
            for operation in test.compiledPlan?.toolOperations ?? [] {
                guard let code = StudioExtensionCode.lines(of: operation)?.joined(separator: "\n") else { continue }
                if let name = PreLaunchSteps.used(Set(declared.keys), in: code) {
                    return CrossingUse(
                        name: name, declaredBy: declared[name] ?? name, usedBy: PreLaunchSteps.stepName(of: operation)
                    )
                }
            }
            return nil
        }

        /// `lines` as statements at the test method's indent, each ending in a newline.
        var statements: String {
            PreLaunchSteps.statements(lines, indent: "        ")
        }
    }

    /// `split(_:target:)` for an emitter, which first requires the test to have compiled operations.
    static func emitterSplit(_ test: StudioAuthoredTest, target: String, hookDeclared: Bool = false) throws -> Split {
        guard test.compiledPlan?.toolOperations?.isEmpty == false else {
            throw TestCodeGeneratorError.missingCompiledPlan
        }
        return try split(test, target: target, hookDeclared: hookDeclared)
    }

    /// - Parameter hookDeclared: The context names a method its harness calls right before it launches
    ///   the app (XCUITest's `preLaunchHook`), so a harness that launches the app leaves a place for them.
    static func split(_ test: StudioAuthoredTest, target: String, hookDeclared: Bool = false) throws -> Split {
        guard var plan = test.compiledPlan, let count = plan.preLaunchOperations, count > 0,
              let operations = plan.toolOperations
        else { return Split(lines: [], test: test) }
        let before = operations.prefix(count)
        var lines: [String] = []
        var declared: [String: String] = [:]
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
            for name in declaredNames(in: code) where declared[name] == nil {
                declared[name] = stepName(of: operation)
            }
        }
        if test.testContext?.harnessLaunchesApp == true, !hookDeclared {
            let hookAdvice = target == "XCUITest"
                ? " declare the harness's pre-launch method in the context's preLaunchHook," : ""
            throw TestCodeGeneratorError.unsupportedOnTarget(
                tool: stepName(of: before[before.startIndex]),
                target: "a test context whose harness launches the app (harnessLaunchesApp)",
                reason: "the flow runs this step before the app's first launch, but the harness launches the"
                    + " app before any generated code runs; prepare it in the harness,\(hookAdvice) or move"
                    + " the step after the flow's launch"
            )
        }
        plan = plan.replacingToolOperations(Array(operations.dropFirst(count)))
        plan.preLaunchOperations = nil
        return Split(lines: lines, test: test.replacingPlan(plan), declared: declared)
    }

    /// The names `lines` declare at their outermost indent with `let`, `var` or `val`. A local inside a
    /// block of the code is that block's own.
    static func declaredNames(in lines: [String]) -> [String] {
        let code = lines.filter { !$0.allSatisfy(\.isWhitespace) }
        let outermost = code.map { $0.prefix { $0 == " " }.count }.min() ?? 0
        return code.filter { $0.prefix { $0 == " " }.count == outermost }.compactMap { line in
            line.firstMatch(of: #/^\s*(?:let|var|val) ([A-Za-z_][A-Za-z0-9_]*)/#).map { String($0.output.1) }
        }
    }

    /// One of `names` that `code` uses as an identifier, if any.
    static func used(_ names: Set<String>, in code: String) -> String? {
        names.sorted().first { name in
            code.range(of: "(?<![A-Za-z0-9_.])\(name)(?![A-Za-z0-9_])", options: .regularExpression) != nil
        }
    }

    /// The refusal for a name a pre-launch step declares in a scope a later step cannot see.
    static func crossingRefusal(
        _ use: CrossingUse,
        target: String,
        scope: String
    ) -> TestCodeGeneratorError {
        .unsupportedOnTarget(
            tool: use.declaredBy,
            target: target,
            reason: "the flow runs this step before the app's first launch, so its code goes in \(scope), and"
                + " '\(use.usedBy)' after the launch uses the local `\(use.name)` it declares, which does not"
                + " reach there; have the extension keep the value in a member, or move the step after the"
                + " flow's launch"
        )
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
