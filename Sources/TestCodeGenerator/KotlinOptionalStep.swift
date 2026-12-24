import StudioProtocol

/// A step the flow marks optional, as Kotlin for both Android emitters: the statement a required step gets,
/// inside the generated `optionalStep` helper. Its wait throws when the element is not there in the time the
/// flow states, which leaves the block before the action, and the helper logs what it caught.
enum KotlinOptionalStep {
    private static let indent = "        "

    /// `statement`, at a member function's indentation, in `operation`'s block; unchanged when there is no
    /// code to run.
    static func wrapping(_ statement: String, for operation: StudioToolOperation) -> String {
        guard !OptionalSteps.isOnlyComments(statement) else { return statement }
        let lines = statement.components(separatedBy: "\n")
            .filter { !$0.allSatisfy(\.isWhitespace) }
            .map { $0.hasPrefix(indent) ? String($0.dropFirst(indent.count)) : $0 }
        return OptionalSteps.block(lines, name: EspressoEmitter.literal(OptionalSteps.name(of: operation)))
            .map { indent + $0 }
            .joined(separator: "\n")
    }

    /// The pasted helper, at member indentation, when `code` calls it.
    static func helper(_ code: String) -> String {
        code.contains("optionalStep(") ? source + "\n" : ""
    }

    /// What a step fails with is an `Exception` (Espresso's missing views), an `AssertionError`, or Compose's
    /// timeout, which is neither but a plain `Throwable`. Any other `Error`, such as running out of memory, is
    /// not the step's own and is thrown on.
    private static let source = """
        // Runs a step the flow marks optional: its wait throws when the element is not there in time, which
        // skips the rest of it, and whatever failure it ends with is logged. Either way the test goes on.
        private fun optionalStep(name: String, step: () -> Unit) {
            try {
                step()
            } catch (failure: Throwable) {
                if (failure is Error && failure !is AssertionError) throw failure
                android.util.Log.w("OptionalStep", "Optional step did not complete: $name", failure)
            }
        }

    """
}
