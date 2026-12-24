import Foundation
import StudioProtocol

/// A step the flow marks optional, as XCUITest.
///
/// The step runs in the generated `optionalStep` helper. Each wait in it is a guard that leaves the block
/// when its condition does not hold in the time the flow states, so an absent element skips the rest and the
/// test simply goes on. A failure past the guards, or an assertion that does not hold, is an expected one:
/// shown in the results, not failing the test, which is how `amoo flow` reports it.
///
/// The guards test their condition directly instead of calling a wait helper or a context's `waitBindings`
/// call: those fail the test, which is what a required step's wait is for. They answer no system prompt, as
/// a live optional step does not.
extension XCUITestEmitter {
    /// Whether the statement being written belongs to an optional step.
    @TaskLocal static var rendersOptionalStep = false

    private static let guardEnd = " else { return }"

    /// A guard leaving the optional step's block unless `condition` holds.
    static func optionalGuard(_ condition: String) -> String {
        "guard \(condition)\(guardEnd)"
    }

    /// The guard an optional step waits with.
    static func optionalWait(_ wait: XCUITestWait, _ variable: String, timeout: String) -> String {
        let condition = switch wait {
        case .existence: "\(variable).waitForExistence(timeout: \(timeout))"
        case .absence: "\(variable).wait(for: \\.exists, toEqual: false, timeout: \(timeout))"
        case .visibility: "isOnScreen(\(variable), timeout: \(timeout))"
        case .hittability, .selection, .enabled, .selectedCount:
            "\(variable).wait(for: \\.isHittable, toEqual: true, timeout: \(timeout))"
        }
        return optionalGuard(condition)
    }

    /// `operation`'s block. Its locals stay inside, so it adds none to `localNames` or `lookups` for a later
    /// step to use.
    static func optionalStatement(
        for operation: StudioToolOperation,
        context: StudioTestContext?,
        localNames: LocalNameAllocator,
        lookups: inout [String: String],
        target: Target
    ) throws -> String {
        var names = localNames
        var known = lookups
        let body = try $rendersOptionalStep.withValue(true) {
            try OptionalSteps.operations(of: operation).map {
                try requiredStatement(
                    for: $0, context: context, localNames: &names, lookups: &known, target: target
                )
            }
        }.joined(separator: "\n")
        let restarts = [StudioTool.relaunchApplication, .terminateApplication].map(\.rawValue)
        if restarts.contains(operation.tool) {
            lookups.removeAll()
        }
        guard !OptionalSteps.isOnlyComments(body) else { return body }
        var lines = body.components(separatedBy: "\n")
            .filter { !$0.allSatisfy(\.isWhitespace) }
            .map { $0.hasPrefix(indent) ? String($0.dropFirst(indent.count)) : $0 }
        // Nothing follows the last wait, so there is nothing for it to guard. An element that never came was
        // skipped, but one that did not go away is a check on a present element, whose failure is recorded.
        if let last = lines.last, last.hasPrefix("guard "), last.hasSuffix(guardEnd) {
            let condition = last.dropFirst("guard ".count).dropLast(guardEnd.count)
            let checksAbsence = OptionalSteps.operations(of: operation).last?.tool
                == StudioTool.assertNotVisible.rawValue
            lines[lines.count - 1] = checksAbsence ? "XCTAssertTrue(\(condition))" : "_ = \(condition)"
        }
        return OptionalSteps.block(lines, name: literal(OptionalSteps.name(of: operation)))
            .map { indent + $0 }
            .joined(separator: "\n")
    }

    /// The helpers `code` calls to run optional steps.
    static func optionalStepHelpers(_ code: String) -> String {
        (code.contains("optionalStep(") ? optionalStepHelper : "")
            + (code.contains("optionalAsyncStep(") ? optionalAsyncStepHelper : "")
    }

    /// With `continueAfterFailure` off, XCTest ends the test at an expected failure as well, and reports it
    /// passed without the steps after it. So the helper turns it on while the step runs.
    private static let optionalStepHelper = """
        /// Runs a step the flow marks optional: it returns early when its element is not there in
        /// time, and a failure in it is recorded as expected. Either way the test goes on.
        private func optionalStep(_ name: String, _ step: () throws -> Void) {
            // Otherwise even an expected failure ends the test here.
            let continues: Bool = continueAfterFailure
            continueAfterFailure = true
            defer { continueAfterFailure = continues }
            let options = XCTExpectedFailure.Options()
            options.isStrict = false
            XCTExpectFailure("Optional step: \\(name)", options: options) {
                XCTContext.runActivity(named: "Optional step: \\(name)") { _ in
                    do {
                        try step()
                    } catch {
                        XCTFail("\\(error)")
                    }
                }
            }
        }


    """

    /// `XCTExpectFailure` takes no async block, so this one expects failures only while the step runs.
    private static let optionalAsyncStepHelper = """
        /// Runs a step the flow marks optional and that awaits. A failure in it is recorded as
        /// expected, and the test goes on.
        private func optionalAsyncStep(_ name: String, _ step: () async throws -> Void) async {
            // Otherwise even an expected failure ends the test here.
            let continues: Bool = continueAfterFailure
            continueAfterFailure = true
            defer { continueAfterFailure = continues }
            var isRunning: Bool = true
            defer { isRunning = false }
            let options = XCTExpectedFailure.Options()
            options.isStrict = false
            options.issueMatcher = { _ in isRunning }
            XCTExpectFailure("Optional step: \\(name)", options: options)
            do {
                try await step()
            } catch {
                XCTFail("\\(error)")
            }
        }


    """
}
