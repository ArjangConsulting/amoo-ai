import StudioProtocol
import TestSession

public extension SessionPlanCompiler {
    /// `test` with each operation carrying the arguments whose flow text held a `${name}` reference,
    /// as written, so `generate test` can render them from that form.
    ///
    /// `writtenArguments` maps an action's index in `actions` to its arguments before the flow's
    /// `vars` were filled in. They are translated as the action's own arguments were, and an argument
    /// is kept only where the plan still holds the translated, filled-in value: a later pass that
    /// rewrote it owns that value.
    static func attachingReferences(
        to test: StudioAuthoredTest,
        actions: [SessionAction],
        writtenArguments: [Int: [String: String]]
    ) -> StudioAuthoredTest {
        guard !writtenArguments.isEmpty, let operations = test.compiledPlan?.toolOperations else { return test }
        let referenced = operations.map { operation -> StudioToolOperation in
            guard operation.id.hasPrefix("step-"), let index = Int(operation.id.dropFirst("step-".count)),
                  actions.indices.contains(index), let written = writtenArguments[index] else { return operation }
            let references = references(of: operation, action: actions[index], written: written)
            return references.isEmpty ? operation : operation.referencing(references)
        }
        return test.replacingToolOperations(referenced)
    }

    private static func references(
        of operation: StudioToolOperation,
        action: SessionAction,
        written: [String: String]
    ) -> [String: String] {
        let filled: [String: String]
        let writtenForm: [String: String]
        if StudioExtensionCode.isExtensionTool(action.toolName) {
            (filled, writtenForm) = (action.arguments, written)
        } else {
            guard let translated = translate(toolName: action.toolName, arguments: action.arguments),
                  let translatedWritten = translate(toolName: action.toolName, arguments: written),
                  translated.studioTool == translatedWritten.studioTool else { return [:] }
            (filled, writtenForm) = (translated.studioArguments, translatedWritten.studioArguments)
        }
        var references: [String: String] = [:]
        for (key, value) in writtenForm where value.contains("${") {
            guard let current = operation.arguments[key], current == filled[key], current != value else { continue }
            references[key] = value
        }
        return references
    }
}
