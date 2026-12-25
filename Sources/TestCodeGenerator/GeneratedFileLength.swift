import StudioProtocol

/// The context's `codeStyle.maxFileLines`, checked over a finished file.
enum GeneratedFileLength {
    /// `result`, or an error when its file has more lines than the context allows. Every line counts,
    /// blank and comment lines included, as SwiftLint's `file_length` counts them by default.
    static func checked(
        _ result: StudioTestExportResult,
        for test: StudioAuthoredTest
    ) throws -> StudioTestExportResult {
        guard let limit = test.testContext?.codeStyle?.maxFileLines else { return result }
        guard limit >= 1 else {
            throw TestCodeGeneratorError.invalidContextValue(
                key: "codeStyle.maxFileLines", reason: "\(limit) allows no file at all; use 1 or more."
            )
        }
        let pieces = result.source.split(separator: "\n", omittingEmptySubsequences: false)
        // The final newline ends the last line rather than starting another.
        let lines = pieces.last?.isEmpty == true ? pieces.count - 1 : pieces.count
        guard lines <= limit else {
            throw TestCodeGeneratorError.fileTooLong(
                fileName: result.fileName,
                lines: lines,
                limit: limit,
                breakdown: breakdown(pieces.prefix(lines).map(String.init), for: test)
            )
        }
        return result
    }

    /// The members a refusal names; the rest are summed.
    private static let namedMembers = 6

    /// Where `lines` go: the longest functions, and the waits added only to answer system prompts.
    private static func breakdown(_ lines: [String], for test: StudioAuthoredTest) -> String {
        var members: [(name: String, lines: Int)] = []
        var open: (name: String, start: Int)?
        for (index, line) in lines.enumerated() {
            if let match = line.firstMatch(of: #/^    (?:[^ ].*)?\bfunc?\s+(\w+)/#) {
                open = (String(match.output.1), index)
            } else if line == "    }", let member = open {
                members.append((member.name, index - member.start + 1))
                open = nil
            }
        }
        let largest = members.sorted { $0.lines > $1.lines }
        var parts = largest.prefix(namedMembers).map { "\($0.name) \($0.lines)" }
        let rest = largest.dropFirst(namedMembers)
        if !rest.isEmpty {
            parts.append("\(rest.count) more functions \(rest.reduce(0) { $0 + $1.lines })")
        }
        parts.append("outside functions \(lines.count - members.reduce(0) { $0 + $1.lines })")
        var text = "Lines: \(parts.joined(separator: ", "))."
        let added = promptWaitLines(lines, for: test)
        if added > 0 {
            text += " \(added) of them are waits that answer a system prompt ahead of another wait; a harness"
                + " whose own waits answer prompts takes {{answersSystemPrompts}} in waitBindings instead."
        }
        return text
    }

    /// The lines of the waits written ahead of `waitBindings` calls in a test that answers prompts.
    private static func promptWaitLines(_ lines: [String], for test: StudioAuthoredTest) -> Int {
        guard test.compiledPlan?.dismissSystemDialogs == true, let context = test.testContext,
              !context.waitBindings.isEmpty else { return 0 }
        let bound = context.systemDialogBindings?.waitAnsweringSystemPrompt
        let call = "_ = " + (bound?.prefix { $0 != "(" && $0 != " " }.description ?? "waitAnsweringSystemPrompt")
        var total = 0
        var depth = 0
        for line in lines where depth > 0 || line.drop(while: { $0 == " " }).hasPrefix(call) {
            total += 1
            depth += line.count { "({[".contains($0) } - line.count { ")}]".contains($0) }
        }
        return total
    }
}
