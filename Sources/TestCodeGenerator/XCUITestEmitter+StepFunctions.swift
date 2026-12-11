// swiftlint:disable multiline_arguments
import Foundation
import StudioProtocol

/// A test method longer than `codeStyle.maxBodyLines` moves runs of whole steps, in order, into
/// private functions of the same class, which the test method calls one after another. Each function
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
        var allocator = LocalNameAllocator()
        let names = runs.enumerated().map { index, run in
            allocator.next(functionName(for: run.operations.map { operations[$0] }, index: index, test: test))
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
        var localNames = LocalNameAllocator()
        var lookups: [String: String] = [:]

        var body: String {
            XCUITestEmitter.inliningWaitOnlyLookups(
                XCUITestEmitter.collapsingRepeatedWaits(statements.joined(separator: "\n"))
            )
        }
    }

    /// Runs of whole steps, each as long as fits under `limit`, one step alone when it does not fit.
    /// A step that uses a name an extension step of the current run declared stays in that run.
    private static func splitRuns(
        _ items: [BodyItem],
        _ operations: [StudioToolOperation],
        limit: Int,
        _ test: StudioAuthoredTest,
        _ target: Target
    ) throws -> [Run] {
        var runs: [Run] = []
        var current = Run()
        for item in items {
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
                    var fresh = Run()
                    let alone = try Self.statement(
                        for: operations[index], context: test.testContext,
                        localNames: &fresh.localNames, lookups: &fresh.lookups, target: target
                    )
                    if usesNameDeclared(in: current.body, by: alone) {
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

    /// The lines `body` takes once wrapped to the context's `maxLineLength`, as the file will be.
    private static func lineCount(_ body: String, wrappedAt test: StudioAuthoredTest) -> Int {
        let wrapped = test.testContext?.codeStyle?.maxLineLength
            .map { StatementWrapping.wrapping(body, limit: $0, language: .swift) } ?? body
        return wrapped.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    /// Whether `statement` uses a name `body` declares (an extension step's `let mark = …`) that it
    /// does not declare itself, so it cannot move to a function of its own.
    private static func usesNameDeclared(in body: String, by statement: String) -> Bool {
        let declared = declaredNames(in: body).subtracting(declaredNames(in: statement))
        return declared.contains { name in
            statement.range(of: "(?<![A-Za-z0-9_.])\(name)(?![A-Za-z0-9_])", options: .regularExpression) != nil
        }
    }

    private static func declaredNames(in source: String) -> Set<String> {
        guard let regex = try? NSRegularExpression(pattern: #"\b(?:let|var) ([A-Za-z_][A-Za-z0-9_]*)"#) else {
            return []
        }
        return Set(regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
            Range(match.range(at: 1), in: source).map { String(source[$0]) }
        })
    }

    /// The called flow every operation of a run came from (the innermost one), else `steps<n>`.
    private static func functionName(for operations: [StudioToolOperation], index: Int, test: StudioAuthoredTest)
        -> String {
        let actions = operations.compactMap(UncompiledSteps.actionIndex(of:))
        guard actions.count == operations.count, let first = actions.min(), let last = actions.max() else {
            return "steps\(index + 1)"
        }
        let enclosing = (test.compiledPlan?.groups ?? [])
            .filter { $0.firstAction <= first && last <= $0.lastAction }
            .min { $0.lastAction - $0.firstAction < $1.lastAction - $1.firstAction }
        return enclosing.map { TestIdentifierNaming.camelCase($0.name, fallback: "steps\(index + 1)") }
            ?? "steps\(index + 1)"
    }
}

// swiftlint:enable multiline_arguments
