import Foundation
import StudioProtocol

/// Steps a flow marks `"optional": true`, shared by every emitter.
///
/// Live, an optional step is tried and its failure is reported, never fatal, whatever the cause: the
/// element is absent, is there but cannot take the action, or an assertion does not hold. A generated test
/// puts the step in a block that ends at the first thing missing and lets no failure out. The block is one
/// scope, so nothing a required step relies on (a local, a wait another pass could drop as repeated) may
/// come from inside it.
enum OptionalSteps {
    enum Language {
        case swift
        case kotlin
    }

    /// The argument an optional tap carries its own `expect_*` check in, as a JSON operation.
    private static let expectationArgument = "optional_expectation"

    /// `tap` carrying its expectation, so both land in one block: a skipped tap leaves nothing to expect.
    static func carrying(_ expectation: StudioToolOperation, by tap: StudioToolOperation) -> StudioToolOperation {
        guard let data = try? JSONEncoder().encode(expectation), let text = String(bytes: data, encoding: .utf8) else {
            return tap
        }
        var arguments = tap.arguments
        arguments[expectationArgument] = text
        return tap.replacingArguments(arguments)
    }

    /// The operations `operation`'s block holds: itself, then the expectation it carries.
    static func operations(of operation: StudioToolOperation) -> [StudioToolOperation] {
        var arguments = operation.arguments
        guard let text = arguments.removeValue(forKey: expectationArgument),
              let expectation = try? JSONDecoder().decode(StudioToolOperation.self, from: Data(text.utf8))
        else { return [operation] }
        return [operation.replacingArguments(arguments), expectation]
    }

    /// What the test's results call the step: its tool and the element it names.
    static func name(of operation: StudioToolOperation) -> String {
        if let step = operation.arguments[StudioExtensionCode.stepArgument] {
            return step
        }
        let keys = ["id", "element_id", "label", "element_label", "contains_text", "element_contains_text"]
        let target = keys.lazy.compactMap { operation.arguments[$0] }.first { !$0.isEmpty }
        return target.map { "\(operation.tool) \($0)" } ?? operation.tool
    }

    /// `test` with each optional flow-extension step's lines inside a block, as any other optional step's,
    /// so the passes that read extension code see plain lines. A step declaring a local that a later step's
    /// code uses stays as it is, since the block would hide the local: see ``OptionalStepWarning``.
    static func wrappingExtensionSteps(_ test: StudioAuthoredTest, language: Language) -> StudioAuthoredTest {
        guard let plan = test.compiledPlan, let operations = plan.toolOperations,
              operations.contains(where: { $0.isOptional && StudioExtensionCode.lines(of: $0) != nil })
        else { return test }
        let shared = Set(sharedLocals(in: operations).map(\.index))
        let isAsync = language == .swift && test.extensionCode?.requiresAsync == true
        let wrapped = operations.enumerated().map { index, operation -> StudioToolOperation in
            guard operation.isOptional, let lines = StudioExtensionCode.lines(of: operation) else { return operation }
            let required = operation.markingOptional(false)
            guard !shared.contains(index), !lines.isEmpty else { return required }
            var arguments = operation.arguments
            arguments[StudioExtensionCode.codeArgument] = block(
                lines, name: literal(name(of: operation), language), isAsync: isAsync
            ).joined(separator: "\n")
            return required.replacingArguments(arguments)
        }
        return test.replacingPlan(plan.replacingToolOperations(wrapped))
    }

    /// Each optional extension step whose code declares a local a later step's code uses, by operation index.
    static func sharedLocals(in operations: [StudioToolOperation]) -> [(index: Int, name: String)] {
        operations.indices.compactMap { index in
            guard operations[index].isOptional, let lines = StudioExtensionCode.lines(of: operations[index]) else {
                return nil
            }
            let declared = Set(PreLaunchSteps.declaredNames(in: lines))
            let later = operations[(index + 1)...].compactMap(StudioExtensionCode.lines(of:)).joined()
            return PreLaunchSteps.used(declared, in: later.joined(separator: "\n")).map { (index, $0) }
        }
    }

    /// `lines` in a call of the generated `optionalStep` helper, or with `isAsync` and an `await` among them,
    /// of the async one. `name` is a literal in the target's language.
    static func block(_ lines: [String], name: String, isAsync: Bool = false) -> [String] {
        let awaits = isAsync && lines.contains { $0.range(of: #"\bawait\b"#, options: .regularExpression) != nil }
        return ["\(awaits ? "await optionalAsyncStep" : "optionalStep")(\(name)) {"]
            + lines.map { $0.isEmpty ? $0 : "    \($0)" } + ["}"]
    }

    private static func literal(_ text: String, _ language: Language) -> String {
        switch language {
        case .swift: XCUITestEmitter.literal(text)
        case .kotlin: EspressoEmitter.literal(text)
        }
    }

    /// Whether `body` does nothing (a comment stands for the step), so a block around it would be empty.
    static func isOnlyComments(_ body: String) -> Bool {
        body.split(separator: "\n").allSatisfy { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            return text.isEmpty || text.hasPrefix("//")
        }
    }
}

/// An optional flow-extension step that the generated test requires after all. Its code declares a local
/// that a later step's code uses, and the block an optional step runs in would hide it. `amoo generate
/// test` names such steps.
public enum OptionalStepWarning {
    /// One warning per such step of `test`, one per line, or `nil` when there is none.
    public static func warning(for test: StudioAuthoredTest) -> String? {
        let operations = test.compiledPlan?.toolOperations ?? []
        let shared = OptionalSteps.sharedLocals(in: operations)
        guard !shared.isEmpty else { return nil }
        return shared.map { index, name in
            "warning: step \(index + 1) \(OptionalSteps.name(of: operations[index])) is optional in the flow, but the"
                + " generated test requires it: a later step's code uses `\(name)`, which this step's code"
                + " declares as a local. Have the extension keep it in a member."
        }.joined(separator: "\n")
    }
}
