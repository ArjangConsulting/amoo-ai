import Foundation

/// Why a test context's `preLaunchHook` value cannot be used.
public struct PreLaunchHookProblem: Error, Equatable, Sendable, CustomStringConvertible {
    public let reason: String
    public var description: String {
        reason
    }
}

public extension StudioTestContext {
    /// A parsed `preLaunchHook`: a base-class method with no parameters, declared `throws` and maybe
    /// `async`, that the harness calls right before it launches the app.
    struct PreLaunchHook: Equatable, Sendable {
        public let name: String
        public let isAsync: Bool

        /// `name() throws` or `name() async throws`, single-spaced.
        public var signature: String {
            "\(name)() \(isAsync ? "async throws" : "throws")"
        }

        private static let expected = #"expected "<name>() throws" or "<name>() async throws","#
            + #" e.g. "prepareLaunch() throws""#
        private static let reservedNames: Set = [
            "setUp", "setUpWithError", "tearDown", "tearDownWithError", "makeApplication"
        ]
        private static let declarationWords = [
            "@", "override", "func", "open", "public", "internal", "private", "final", "nonisolated"
        ]

        /// The parsed value, or the reason it cannot be used.
        public static func parse(_ value: String) -> Result<Self, PreLaunchHookProblem> {
            let text = value.trimmingCharacters(in: .whitespaces)
            func problem(_ reason: String) -> Result<Self, PreLaunchHookProblem> {
                .failure(PreLaunchHookProblem(reason: "\(reason); \(expected)"))
            }
            if declarationWords.contains(where: { word in
                text.hasPrefix(word) && (word == "@" || text.dropFirst(word.count).first?.isWhitespace == true)
            }) {
                return problem("write the signature only; amoo writes `@MainActor override func` itself")
            }
            guard let match = text.firstMatch(of: #/^([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*\)\s*(async\s+)?throws$/#) else {
                if let open = text.firstIndex(of: "("), let close = text.firstIndex(of: ")"), open < close,
                   !text[text.index(after: open) ..< close].trimmingCharacters(in: .whitespaces).isEmpty {
                    return problem("the hook takes no parameters")
                }
                if text.firstMatch(of: #/^[A-Za-z_][A-Za-z0-9_]*\s*\(\s*\)(\s*async)?$/#) != nil {
                    return problem("the hook must be declared `throws`: a flow extension's code may throw")
                }
                return problem("not a method signature")
            }
            let name = String(match.output.1)
            if reservedNames.contains(name) {
                return problem("'\(name)' is a method amoo overrides itself")
            }
            if name.hasPrefix("test") {
                return problem("XCTest runs a method named test… as a test")
            }
            return .success(Self(name: name, isAsync: match.output.2 != nil))
        }
    }

    /// Why `preLaunchHook` cannot be used, for `amoo generate context`; empty when unset or valid.
    var preLaunchHookProblems: [String] {
        guard let preLaunchHook, case let .failure(problem) = PreLaunchHook.parse(preLaunchHook) else { return [] }
        return [problem.reason]
    }
}
