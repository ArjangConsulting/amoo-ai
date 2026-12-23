import Foundation
import StudioProtocol

/// Final passes over a generated Kotlin test file.
enum KotlinSourceFinishing {
    /// `source` with flow extensions' imports after the last import, and their members plus an
    /// `@Before` / `@After` pair for setup and teardown at the top of the class body. The test
    /// function launches the app itself, so `@Before` runs before the launch, and `@After` runs even
    /// when an assertion failed. JUnit test functions cannot suspend, so `async` code is refused.
    static func applyingExtensionCode(_ code: StudioExtensionCode?, to source: String) throws -> String {
        guard let code else { return source }
        if code.requiresAsync {
            throw TestCodeGeneratorError.unsupportedOnTarget(
                tool: StudioExtensionCode.operationTool,
                target: "a Kotlin JUnit test",
                reason: "a flow extension's code needs async, and a JUnit test function cannot suspend;"
                    + " have the extension emit blocking calls"
            )
        }
        var lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var imports = code.imports.map { "import \($0)" }
        if !code.setUp.isEmpty {
            imports.append("import org.junit.Before")
        }
        if !code.tearDown.isEmpty {
            imports.append("import org.junit.After")
        }
        imports = imports.filter { !lines.contains($0) }
        if let last = lines.lastIndex(where: { $0.hasPrefix("import ") }) {
            lines.insert(contentsOf: imports, at: last + 1)
        }
        var body: [String] = code.members.flatMap { member in
            member.split(separator: "\n", omittingEmptySubsequences: false).map { "    \($0)" } + [""]
        }
        if !code.setUp.isEmpty {
            body += ["    @Before", "    fun setUpFlowExtensions() {"] + code.setUp.map { "        \($0)" } + [
                "    }",
                ""
            ]
        }
        if !code.tearDown.isEmpty {
            body += ["    @After", "    fun tearDownFlowExtensions() {"] + code.tearDown.map { "        \($0)" }
                + ["    }", ""]
        }
        if !body.isEmpty, let header = lines.firstIndex(where: isClassHeader) {
            lines.insert(contentsOf: body, at: header + 1)
        }
        return lines.joined(separator: "\n")
    }

    private static func isClassHeader(_ line: String) -> Bool {
        line.hasSuffix("{") && (line.hasPrefix("class ") || line.contains(" class ")) && !line.hasPrefix(" ")
    }

    /// The line limit generated Kotlin is wrapped to: the context's `codeStyle.maxLineLength`, else
    /// ktlint's `max_line_length` that Android projects commonly set.
    static func lineLimit(_ context: StudioTestContext?) -> Int {
        context?.codeStyle?.maxLineLength ?? 120
    }

    /// `source` in the layout ktlint's `ktlint_official` style accepts: no helper it never calls (the
    /// context's own `members` aside), only the imports it uses, sorted; no run of blank lines and
    /// none opening the class body; long statements wrapped; and one final newline.
    /// `preLaunchNames`: each local the test method declares before its launch, with the step that
    /// declares it; a split that would leave a use of one in a step function is refused.
    static func styled(
        _ source: String,
        for test: StudioAuthoredTest,
        preLaunchNames: [String: String] = [:]
    ) throws -> String {
        let context = test.testContext
        // Refuses an unusable name limit even when no step function needs a name.
        _ = try LocalNameAllocator(for: context)
        let members = Set((test.extensionCode?.members ?? []).flatMap { member in
            member.matches(of: #/fun (?:<[^>]*> )?([A-Za-z_][A-Za-z0-9_]*)\(/#).map { String($0.output.1) }
        })
        let split = try KotlinStepFunctions.splitting(
            source, test: test, wrapAt: lineLimit(context), preLaunchNames: preLaunchNames
        )
        var styled = sortedImports(prunedImports(UnusedHelpers.removingKotlin(from: split, keeping: members)))
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .replacingOccurrences(of: #" \{\n\n+(    \S)"#, with: " {\n$1", options: .regularExpression)
        styled = StatementWrapping.wrapping(styled, limit: lineLimit(context), language: .kotlin)
        styled = KotlinLayout.applying(to: styled)
        return styled.trimmingCharacters(in: .newlines) + "\n"
    }

    /// Drops every `import a.b.Name` whose `Name` the file never uses. Emitters list the imports any of
    /// their statements could need; a test whose source set lacks one of those libraries (no
    /// espresso-core in a Compose-only `androidTest`) must not fail to compile over an import it does
    /// not use. Wildcard imports are kept.
    static func prunedImports(_ source: String) -> String {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let body = lines.filter { !$0.hasPrefix("import ") }.joined(separator: "\n")
        let kept = lines.filter { line in
            guard line.hasPrefix("import ") else { return true }
            let path = line.dropFirst("import ".count).split(separator: " ").first.map(String.init) ?? ""
            let name = line.components(separatedBy: " as ").last.flatMap { alias -> String? in
                line.contains(" as ") ? alias.trimmingCharacters(in: .whitespaces) : nil
            } ?? path.split(separator: ".").last.map(String.init) ?? ""
            guard name != "*", !name.isEmpty else { return true }
            return body.range(of: "\\b\(NSRegularExpression.escapedPattern(for: name))\\b", options: .regularExpression)
                != nil
        }
        return kept.joined(separator: "\n")
    }

    /// Sorts the import block the way ktlint's default `import-ordering` does: plain imports in ASCII
    /// order, then `java`, `javax` and `kotlin`, then aliased imports, with no blank lines between them.
    /// Emitters concatenate fixed, body-driven and context imports, which would otherwise interleave.
    static func sortedImports(_ source: String) -> String {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.firstIndex(where: { $0.hasPrefix("import ") }),
              let last = lines.lastIndex(where: { $0.hasPrefix("import ") })
        else { return source }
        let block = lines[first ... last]
        guard block.allSatisfy({ $0.hasPrefix("import ") || $0.trimmingCharacters(in: .whitespaces).isEmpty })
        else { return source }
        let imports = Array(Set(block.filter { $0.hasPrefix("import ") })).sorted { lhs, rhs in
            let left = importRank(lhs)
            let right = importRank(rhs)
            return left == right ? lhs < rhs : left < right
        }
        return (lines[..<first] + imports + lines[(last + 1)...]).joined(separator: "\n")
    }

    private static func importRank(_ line: String) -> Int {
        if line.contains(" as ") {
            return 2
        }
        let path = line.dropFirst("import ".count)
        return ["java.", "javax.", "kotlin."].contains { path.hasPrefix($0) } ? 1 : 0
    }

    /// Removes a wait for a node that the statement just before it already found or asserted: the
    /// recorder pairs every step with a readiness wait, so consecutive steps on one node repeated it.
    static func withoutRepeatedWaits(_ lines: [String]) -> [String] {
        var result: [String] = []
        var lastMatcher: String?
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let matcher = waitMatcher(trimmed) {
                if matcher == lastMatcher {
                    continue
                }
                lastMatcher = matcher
            } else if let matcher = nodeMatcher(trimmed) {
                lastMatcher = matcher
            } else if !trimmed.isEmpty {
                lastMatcher = nil
            }
            result.append(line)
        }
        return result
    }

    /// The matcher of `composeTestRule.waitUntil(…) { composeTestRule.onAllNodes(M)….isNotEmpty() }`, or of
    /// `composeTestRule.waitUntil(…) { anyTaggedNode(M) }` when the wait looks in both trees.
    private static func waitMatcher(_ line: String) -> String? {
        if line.hasPrefix("composeTestRule.waitUntil("), line.hasSuffix(")) }"),
           let start = line.range(of: "{ anyTaggedNode(") {
            return String(line[start.upperBound...].dropLast(") }".count))
        }
        guard line.hasPrefix("composeTestRule.waitUntil("), line.hasSuffix(".fetchSemanticsNodes().isNotEmpty() }"),
              let start = line.range(of: "composeTestRule.onAllNodes("),
              let end = line.range(of: ").fetchSemanticsNodes().isNotEmpty()")
        else { return nil }
        return String(line[start.upperBound ..< end.lowerBound])
    }

    /// The matcher of `composeTestRule.onNode(M).…`, `taggedNode(M).…` or `textInputNode(M).…`, which
    /// leaves the node found.
    private static func nodeMatcher(_ line: String) -> String? {
        guard let call = ComposeNodeHelpers.singleNodeCalls.first(where: line.hasPrefix),
              let end = line.range(of: ").assertIsDisplayed()") ?? line.range(of: ").assertExists()")
        else { return nil }
        return String(line[line.index(line.startIndex, offsetBy: call.count) ..< end.lowerBound])
    }
}
