import Foundation
import StudioProtocol

extension XCUITestEmitter {
    /// `source` with its main-actor isolation written on each member rather than on the class.
    ///
    /// XCTest declares `XCTestCase`'s initializers nonisolated. In a test target whose default actor
    /// isolation is `MainActor`, a class-level `@MainActor` makes the inherited initializers main-actor
    /// isolated too, and Swift refuses an override whose isolation differs from the original. So the
    /// class carries no annotation (`nonisolated` with no base class, which that setting would otherwise
    /// make main-actor), and `app`, `defaultTimeout`, the helpers, the test method and the async hooks
    /// say `@MainActor` themselves, as does a `makeApplication()` override: the base class's hook must be
    /// main-actor isolated, since under a `nonisolated` base an unannotated override of a `@MainActor` hook
    /// would be nonisolated and could not call `super.makeApplication()`. Isolation at run time is unchanged.
    ///
    /// Flow-extension `members` were written for a main-actor class, so each of their declarations
    /// becomes `@MainActor` too, unless it states its own isolation.
    ///
    /// A class that owns `app` under `synchronousLifecycle` keeps the class-level annotation: its
    /// synchronous hooks touch `app`, and with no class annotation they would be nonisolated and fail.
    static func applyingIsolation(
        to source: String,
        context: StudioTestContext?,
        members: String,
        preLaunchHook: StudioTestContext.PreLaunchHook? = nil
    ) -> String {
        if context?.synchronousLifecycle == true, context?.harnessOwnsApp != true {
            return source
        }
        let ownsBase = (context?.baseClass ?? "XCTestCase") == "XCTestCase"
        // Members end in a newline, which the next declaration's annotation needs before it.
        let placeholder = "\u{0}amoo-extension-members\u{0}\n"
        var annotated = members.isEmpty ? source : source.replacingOccurrences(of: members, with: placeholder)
        annotated = annotated.replacingOccurrences(
            of: "@MainActor\nfinal class ", with: ownsBase ? "nonisolated final class " : "final class "
        )
        for member in [
            "private lazy var app = ",
            "private let defaultTimeout",
            "private func ",
            "func test",
            "override func makeApplication()",
            preLaunchHook.map { "override func \($0.name)()" },
            "override func setUp() async throws",
            "override func tearDown() async throws"
        ].compactMap(\.self) {
            annotated = annotated.replacingOccurrences(of: "\n    \(member)", with: "\n    @MainActor \(member)")
        }
        return members.isEmpty
            ? annotated : annotated.replacingOccurrences(of: placeholder, with: isolatingMembers(members))
    }

    /// `members`, rendered at the class's indent, with `@MainActor` on each declaration at that indent
    /// that states no isolation of its own. Nested types are left alone: a type nested in a main-actor
    /// class was never main-actor itself.
    static func isolatingMembers(_ members: String) -> String {
        let lines = members.components(separatedBy: "\n")
        return lines.indices.map { index in
            let line = lines[index]
            guard line.hasPrefix("    "), !line.hasPrefix("     "),
                  line.range(of: declaration, options: .regularExpression) != nil,
                  !statesIsolation(line),
                  !(index > 0 && lines[index - 1].hasPrefix("    @") && statesIsolation(lines[index - 1]))
            else { return line }
            return "    @MainActor " + line.dropFirst(4)
        }.joined(separator: "\n")
    }

    private static let declaration = #"^    ((private|fileprivate|internal|public|static|final|lazy|class)\s+)*"#
        + #"(func|var|let|subscript)\b"#

    private static func statesIsolation(_ line: String) -> Bool {
        line.contains("nonisolated") || line.contains("@concurrent")
            || line.range(of: #"@\w*Actor\b"#, options: .regularExpression) != nil
    }
}
