// swiftlint:disable multiline_arguments
import Foundation
import StudioProtocol

/// A test method longer than `codeStyle.maxBodyLines` moves runs of whole steps, in order, into
/// private functions of the class's extension, which the test method calls one after another. Each function
/// looks up again the elements it uses, so no element is shared between functions.
struct StepFunctions {
    /// The test method's body: one call per function.
    var calls: String
    /// The functions, each a member at the class's indent, joined by a blank line.
    var declarations: String
    /// Every statement the functions hold, for the passes that read what the test calls.
    var statements: String
    var names: [String]
}

extension XCUITestEmitter {
    private enum BodyItem {
        case operation(Int)
        case failure(String)
    }

    /// The step functions `operations` split into under `limit` body lines, or `nil` when one body fits.
    static func stepFunctions(
        _ operations: [StudioToolOperation],
        test: StudioAuthoredTest,
        limit: Int,
        effects: String,
        target: Target
    ) throws -> StepFunctions? {
        let runs = try splitRuns(items(operations, plan: test.compiledPlan), operations, limit: limit, test, target)
        guard runs.count > 1 else { return nil }
        var allocator = try LocalNameAllocator(for: test.testContext)
        let names = runs.enumerated().map { index, run in
            allocator.next(StepFunctionNaming.name(
                for: run.operations.map { operations[$0] },
                index: index,
                test: test
            ))
        }
        let call = effects.contains("async") ? "try await" : "try"
        let declarations = zip(names, runs).map { name, run in
            "    private func \(name)() \(effects) {\n\(run.body)\n    }"
        }
        return StepFunctions(
            calls: names.map { "\(indent)\(call) \($0)()" }.joined(separator: "\n"),
            declarations: declarations.joined(separator: "\n\n"),
            statements: runs.map(\.body).joined(separator: "\n"),
            names: names
        )
    }

    private static func items(_ operations: [StudioToolOperation], plan: StudioCompiledPlan?) -> [BodyItem] {
        let marker = "\u{0}operation:"
        let placeholders = operations.indices.map { "\(marker)\($0)" }
        return UncompiledSteps.inserting(into: placeholders, operations: operations, plan: plan) {
            "\(indent)XCTFail(\(literal($0)))"
        }
        .map { item -> BodyItem in
            if item.hasPrefix(marker), let index = Int(item.dropFirst(marker.count)) {
                return .operation(index)
            }
            return .failure(item)
        }
    }

    private struct Run {
        var statements: [String] = []
        var operations: [Int] = []
        var localNames: LocalNameAllocator
        var lookups: [String: String] = [:]

        var body: String {
            XCUITestEmitter.inliningWaitOnlyLookups(
                XCUITestEmitter.collapsingRepeatedWaits(statements.joined(separator: "\n")),
                numbered: localNames.numbered
            )
        }
    }

    /// Runs of whole steps, each as long as fits under `limit`, one step alone when it does not fit.
    /// A run does not end while a name an extension step of it declared (`let mark = …`) is still used
    /// by a later step, however far on, since a local does not reach another function.
    private static func splitRuns(
        _ items: [BodyItem],
        _ operations: [StudioToolOperation],
        limit: Int,
        _ test: StudioAuthoredTest,
        _ target: Target
    ) throws -> [Run] {
        var runs: [Run] = []
        let empty = try Run(localNames: LocalNameAllocator(for: test.testContext))
        var current = empty
        // Extension steps' lines are their code as written, so a later use of a name shows in them.
        let extensionLines = operations.map { StudioExtensionCode.lines(of: $0)?.joined(separator: "\n") ?? "" }
        func laterExtensionCode(after position: Int) -> [String] {
            items[(position + 1)...].compactMap { item -> String? in
                guard case let .operation(index) = item else { return nil }
                return extensionLines[index]
            }
        }
        for (position, item) in items.enumerated() {
            // A step declaring a local for later steps starts a function when the open one and that
            // span would not fit together, so the span takes no steps from before it.
            if !current.statements.isEmpty, case let .operation(index) = item,
               !laterExtensionCode(after: position - 1).contains(where: { usesNameDeclared(in: current.body, by: $0) }),
               let end = spanEnd(of: position, index, items, extensionLines) {
                var span = current
                try append(items[position ... end], to: &span, operations, test, target)
                if lineCount(span.body, wrappedAt: test) > limit {
                    runs.append(current)
                    current = empty
                }
            }
            switch item {
            case let .failure(line):
                current.statements.append(line)
            case let .operation(index):
                var next = current
                let statement = try statement(
                    for: operations[index], context: test.testContext,
                    localNames: &next.localNames, lookups: &next.lookups, target: target
                )
                next.statements.append(statement)
                next.operations.append(index)
                if !current.statements.isEmpty, lineCount(next.body, wrappedAt: test) > limit {
                    var fresh = empty
                    let alone = try Self.statement(
                        for: operations[index], context: test.testContext,
                        localNames: &fresh.localNames, lookups: &fresh.lookups, target: target
                    )
                    let later = [alone] + laterExtensionCode(after: position)
                    if later.contains(where: { usesNameDeclared(in: current.body, by: $0) }) {
                        current = next
                        continue
                    }
                    runs.append(current)
                    fresh.statements = [alone]
                    fresh.operations = [index]
                    current = fresh
                } else {
                    current = next
                }
            }
        }
        if !current.statements.isEmpty {
            runs.append(current)
        }
        return runs
    }

    /// The position of the last step that uses a local the extension step at `position` declares, or nil.
    private static func spanEnd(
        of position: Int,
        _ index: Int,
        _ items: [BodyItem],
        _ extensionLines: [String]
    ) -> Int? {
        guard !declaredNames(in: extensionLines[index]).isEmpty else { return nil }
        return items.indices.dropFirst(position + 1).last { later in
            guard case let .operation(other) = items[later] else { return false }
            return usesNameDeclared(in: extensionLines[index], by: extensionLines[other])
        }
    }

    /// `run` with `items`' statements added, as the split adds them.
    private static func append(
        _ items: ArraySlice<BodyItem>,
        to run: inout Run,
        _ operations: [StudioToolOperation],
        _ test: StudioAuthoredTest,
        _ target: Target
    ) throws {
        for item in items {
            switch item {
            case let .failure(line):
                run.statements.append(line)
            case let .operation(index):
                let statement = try statement(
                    for: operations[index], context: test.testContext,
                    localNames: &run.localNames, lookups: &run.lookups, target: target
                )
                run.statements.append(statement)
                run.operations.append(index)
            }
        }
    }

    /// The lines `body` takes once wrapped to the context's `maxLineLength`, as the file will be.
    static func lineCount(_ body: String, wrappedAt test: StudioAuthoredTest) -> Int {
        wrapped(body, for: test).split(separator: "\n", omittingEmptySubsequences: false).count
    }

    /// `source` wrapped as the context's `codeStyle` asks, or as it is without a `maxLineLength`.
    static func wrapped(_ source: String, for test: StudioAuthoredTest) -> String {
        guard let style = test.testContext?.codeStyle, let limit = style.maxLineLength else { return source }
        return StatementWrapping.wrapping(
            source, limit: limit, language: .swift, trailingCommas: style.trailingCommas
        )
    }

    /// Whether `statement` uses a name `body` declares (an extension step's `let mark = …`) that it
    /// does not declare itself, so the run cannot end before it.
    private static func usesNameDeclared(in body: String, by statement: String) -> Bool {
        declaredNames(in: body).subtracting(declaredNames(in: statement))
            .contains { usesOuter($0, in: statement) }
    }

    /// Whether `statement` mentions `name` where no `let` or `var` of its own, inside a block such as an
    /// optional step's, hides the outer one. A block's declaration serves the lines after it down to the
    /// first one indented less.
    private static func usesOuter(_ name: String, in statement: String) -> Bool {
        var hiddenFrom: Int?
        for line in statement.split(separator: "\n") where !line.allSatisfy(\.isWhitespace) {
            let depth = line.prefix { $0 == " " }.count
            if let indent = hiddenFrom, depth < indent {
                hiddenFrom = nil
            }
            guard hiddenFrom == nil else { continue }
            var code = withoutPlainLiterals(String(line))
            if declaredName(in: line) == name {
                hiddenFrom = depth
                // What the declaration is set to can still be the outer one.
                code = code.replacing(#/^\s*(?:let|var) [A-Za-z0-9_]+/#, with: "")
            }
            if code.range(of: "(?<![A-Za-z0-9_.])\(name)(?![A-Za-z0-9_])", options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    /// `line` with its string literals emptied, since an identifier in one is no use of a local. A line that
    /// interpolates, or holds a raw or multi-line literal, stays as it is.
    private static func withoutPlainLiterals(_ line: String) -> String {
        guard !line.contains("\"\"\""), !line.contains("#\""), !line.contains(#/\\#*\(/#) else { return line }
        return line.replacing(#/"(?:[^"\\]|\\.)*"/#, with: "\"\"")
    }

    /// The names `source` declares at its outermost indent. A `let` inside a closure of a step is that
    /// closure's own and never reaches another step.
    private static func declaredNames(in source: String) -> Set<String> {
        let lines = source.split(separator: "\n").filter { !$0.allSatisfy(\.isWhitespace) }
        let outermost = lines.map { $0.prefix { $0 == " " }.count }.min() ?? 0
        return Set(lines.filter { $0.prefix { $0 == " " }.count == outermost }.compactMap(declaredName))
    }

    private static func declaredName(in line: Substring) -> String? {
        line.firstMatch(of: #/^\s*(?:let|var) ([A-Za-z_][A-Za-z0-9_]*)/#).map { String($0.output.1) }
    }
}

// swiftlint:enable multiline_arguments
