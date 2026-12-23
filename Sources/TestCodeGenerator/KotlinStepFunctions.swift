import Foundation
import StudioProtocol

/// Splits a generated Espresso or Compose test whose method is longer than `codeStyle.maxBodyLines`:
/// runs of whole steps move, in order, into private functions of the same class, which the test
/// calls inside its launch block. Each step's statements are marked as the emitter writes them, so
/// the split happens on step boundaries; the marks never reach the finished file. Under a context
/// `launchWrapper`, functions are declared on its `launchWrapperScope` (the type of `this` in the
/// wrapper's block); with that key unset the type is unknown, so the test stays whole and
/// `wholeUnderWrapperWarning` says why.
public enum KotlinStepFunctions {
    private static let marker = "// amoo-step "
    /// The indentation of a member function's body.
    private static let functionIndent = "        "

    /// `statements` (one per operation) each preceded by its step mark, when the test may be split.
    static func marking(_ statements: [String], _ test: StudioAuthoredTest) -> [String] {
        guard test.testContext?.codeStyle?.maxBodyLines != nil, scopePrefix(test) != nil else {
            return statements
        }
        return statements.enumerated().map { "\(functionIndent)\(marker)\($0)\n\($1)" }
    }

    /// What a step function's name is prefixed with: `Type.` for a wrapper's scope, nothing without a
    /// wrapper or for a wrapper whose block has none, and `nil` when the wrapper's scope is unknown.
    private static func scopePrefix(_ test: StudioAuthoredTest) -> String? {
        guard test.testContext?.launchWrapper != nil else { return "" }
        switch test.testContext?.launchWrapperScope?.trimmingCharacters(in: .whitespaces) {
        case nil, "": return nil
        case "none": return ""
        case let type?: return "\(type)."
        }
    }

    /// Why an Android test with a body limit and a launch wrapper is never split, or `nil` when it can be.
    public static func wholeUnderWrapperWarning(for test: StudioAuthoredTest) -> String? {
        guard test.platform == .android, test.testContext?.codeStyle?.maxBodyLines != nil,
              scopePrefix(test) == nil else { return nil }
        return "warning: codeStyle.maxBodyLines does not split a test launched through launchWrapper until"
            + " launchWrapperScope names the type of `this` in its block (\"none\" when the block has none);"
            + " a longer test stays whole"
    }

    private struct Chunk {
        var operation: Int
        var lines: [String]
    }

    /// `source` with its test method split into step functions when it is longer than the limit, and
    /// with no step marks either way.
    static func splitting(
        _ source: String,
        test: StudioAuthoredTest,
        wrapAt limit: Int,
        preLaunchNames: [String: String] = [:]
    ) throws -> String {
        var lines = source.components(separatedBy: "\n")
        let marks = lines.indices.filter { isMark(lines[$0]) }
        guard let maxBodyLines = test.testContext?.codeStyle?.maxBodyLines,
              let firstMark = marks.first, let lastMark = marks.last,
              let methodStart = lines[..<firstMark].lastIndex(where: { $0.hasPrefix("    fun ") }),
              let methodEnd = lines[lastMark...].firstIndex(of: "    }")
        else { return withoutMarks(lines) }
        let indent = String(lines[firstMark].prefix { $0 == " " })
        let bodyEnd = lines[lastMark ..< methodEnd].firstIndex { line in
            !line.isEmpty && line.prefix { $0 == " " }.count < indent.count
        } ?? methodEnd
        let chunks = marks.enumerated().map { offset, mark in
            let end = offset + 1 < marks.count ? marks[offset + 1] : bodyEnd
            return Chunk(
                operation: Int(lines[mark].trimmingCharacters(in: .whitespaces).dropFirst(marker.count)) ?? 0,
                lines: Array(lines[(mark + 1) ..< end])
            )
        }
        // Measured as the file will hold it, wrapped to the line limit, with the `@Test` line.
        let body = withoutMarks(Array(lines[(methodStart + 1) ..< methodEnd]))
        let methodLines = functionLength(laidOut(body, wrapAt: limit)) + 1
        guard methodLines > maxBodyLines else { return withoutMarks(lines) }
        // The method is over the limit, so even steps that fit one function move into it: what else
        // the method holds, such as a launch wrapper and its extras, is what made it too long.
        let runs = grouping(chunks, indent: indent, limit: maxBodyLines, wrapAt: limit)
        // A local the method declares before its launch does not reach a step function.
        let operations = test.compiledPlan?.toolOperations ?? []
        for chunk in chunks {
            let code = withoutMarks(chunk.lines)
            if let name = PreLaunchSteps.used(Set(preLaunchNames.keys), in: code) {
                let user = operations.indices.contains(chunk.operation)
                    ? PreLaunchSteps.stepName(of: operations[chunk.operation]) : name
                throw PreLaunchSteps.crossingRefusal(
                    .init(name: name, declaredBy: preLaunchNames[name] ?? name, usedBy: user),
                    target: "Kotlin step functions (codeStyle.maxBodyLines)",
                    scope: "the test method, before the launch"
                )
            }
        }
        var allocator = try LocalNameAllocator(for: test.testContext)
        let names = runs.enumerated().map { index, run in
            allocator.next(StepFunctionNaming.name(
                for: run.compactMap { operations.indices.contains($0.operation) ? operations[$0.operation] : nil },
                index: index,
                test: test
            ))
        }
        let functions = zip(names, runs).map { name, run in
            let body = dedented(run.flatMap(\.lines), from: indent).joined(separator: "\n")
            return "\n    private fun \(scopePrefix(test) ?? "")\(name)() {\n\(body)\n    }"
        }
        let calls = names.map { "\(indent)\($0)()" }
        lines.replaceSubrange(methodEnd ... methodEnd, with: ["    }"] + functions)
        lines.replaceSubrange(firstMark ..< bodyEnd, with: calls)
        return withoutMarks(lines)
    }

    /// `body` as the finished file lays it out: wrapped to the line limit, then in ktlint's layout.
    private static func laidOut(_ body: String, wrapAt width: Int) -> String {
        KotlinLayout.applying(to: StatementWrapping.wrapping(body, limit: width, language: .kotlin))
    }

    /// A function's length as detekt's `LongMethod` counts it: from the signature line to the closing
    /// brace, both included, leaving out blank and comment lines. `body` is what lies between them.
    static func functionLength(_ body: String) -> Int {
        let counted = body.split(separator: "\n").filter { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            return !text.isEmpty && !text.hasPrefix("//") && !text.hasPrefix("/*") && !text.hasPrefix("*")
        }
        return counted.count + 2
    }

    /// Runs of whole steps, each as long as fits under `limit` once wrapped and counted as detekt does, one step alone
    /// when it
    /// does not fit. A run does not end while a `val` one of its steps declared is still used by a later
    /// step, however far on, since a local does not reach another function.
    private static func grouping(_ chunks: [Chunk], indent: String, limit: Int, wrapAt width: Int) -> [[Chunk]] {
        var runs: [[Chunk]] = []
        var current: [Chunk] = []
        func length(_ run: [Chunk]) -> Int {
            functionLength(laidOut(dedented(run.flatMap(\.lines), from: indent).joined(separator: "\n"), wrapAt: width))
        }
        for (position, chunk) in chunks.enumerated() {
            // Whether a step from here on still needs a local the open function declares.
            let open = current.flatMap(\.lines)
            let pending = chunks[position...].contains { later in
                uses(declaredIn: open, by: later.lines, at: indent)
            }
            // A step declaring a local for later steps starts a function when the open one and that
            // span would not fit together, so the span takes no steps from before it.
            if !current.isEmpty, !pending, let end = spanEnd(of: position, in: chunks, at: indent),
               length(current + chunks[position ... end]) > limit {
                runs.append(current)
                current = []
            }
            let next = current + [chunk]
            if !current.isEmpty, length(next) > limit, !pending {
                runs.append(current)
                current = [chunk]
            } else {
                current = next
            }
        }
        if !current.isEmpty {
            runs.append(current)
        }
        return runs
    }

    /// The position of the last chunk that uses a local the chunk at `position` declares, or nil.
    private static func spanEnd(of position: Int, in chunks: [Chunk], at indent: String) -> Int? {
        chunks.indices.dropFirst(position + 1).last { later in
            uses(declaredIn: chunks[position].lines, by: chunks[later].lines, at: indent)
        }
    }

    /// Whether `statement` uses a name `body` declares at the statements' own `indent` (an extension
    /// step's `val mark = …`) that it does not declare itself. A `val` inside a block of a step is that
    /// block's own and never reaches another step.
    private static func uses(declaredIn body: [String], by statement: [String], at indent: String) -> Bool {
        let declared = Set(declaredNames(in: body, at: indent)).subtracting(declaredNames(in: statement, at: indent))
        let text = statement.joined(separator: "\n")
        return declared.contains { name in
            text.range(of: "(?<![A-Za-z0-9_.])\(name)(?![A-Za-z0-9_])", options: .regularExpression) != nil
        }
    }

    private static func declaredNames(in lines: [String], at indent: String) -> [String] {
        lines.filter { $0.hasPrefix(indent) && $0.dropFirst(indent.count).first?.isWhitespace == false }
            .compactMap { $0.firstMatch(of: #/^\s*(?:val|var) ([A-Za-z_][A-Za-z0-9_]*)/#).map { String($0.output.1) } }
    }

    private static func dedented(_ lines: [String], from indent: String) -> [String] {
        let shift = max(0, indent.count - functionIndent.count)
        return lines.map { line in
            line.prefix(shift).allSatisfy { $0 == " " } ? String(line.dropFirst(min(shift, line.count))) : line
        }
    }

    private static func isMark(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix(marker)
    }

    private static func withoutMarks(_ lines: [String]) -> String {
        lines.filter { !isMark($0) }.joined(separator: "\n")
    }
}
