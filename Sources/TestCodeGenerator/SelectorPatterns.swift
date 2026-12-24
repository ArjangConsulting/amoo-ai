import StudioProtocol

/// Pattern entries in a context's `selectorExpressions`: a key with `{{name}}` placeholders, such as
/// `"row.{{key}}": "Ids.row({{key}})"`, maps every recorded id it matches as a whole. An exact entry
/// always wins; among matching patterns the one with the most literal characters wins, and a tie is an
/// error rather than a guess. A capture renders as a string literal in the target language.
///
/// The emitters resolve a test's ids once, up front, into exact entries, so every lookup downstream
/// keeps reading a plain `[id: expression]` map and a resolved id behaves as a mapped one in every way.
enum SelectorPatterns {
    /// The identity arguments whose values are recorded ids.
    static let identityKeys = ["id", "element_id", "parent_id", "to_id", "to_parent_id"]

    /// `test` with its context's pattern entries replaced by an exact entry for each recorded id they
    /// match. A context with no pattern entry returns `test` unchanged.
    static func resolving(
        _ test: StudioAuthoredTest,
        literal: (String) -> String
    ) throws -> StudioAuthoredTest {
        guard let context = test.testContext else { return test }
        let patterns = try context.selectorExpressions.compactMap { try Pattern(key: $0.key, expression: $0.value) }
        guard !patterns.isEmpty else { return test }
        var resolved = context.selectorExpressions.filter { !Pattern.isPattern($0.key) }
        let ids = (test.compiledPlan?.toolOperations ?? []).flatMap(OptionalSteps.operations(of:))
            .flatMap { operation in
                identityKeys.compactMap { operation.arguments[$0] }.filter { !$0.isEmpty }
            }
        for id in Set(ids).sorted() where resolved[id] == nil {
            if let expression = try expression(for: id, patterns: patterns, literal: literal) {
                resolved[id] = expression
            }
        }
        return test.replacingTestContext(context.replacingSelectorExpressions(resolved))
    }

    /// The expression of the most specific pattern matching `id`, or `nil` when none does.
    static func expression(
        for id: String,
        patterns: [Pattern],
        literal: (String) -> String
    ) throws -> String? {
        let matches = patterns.compactMap { pattern in pattern.captures(in: id).map { (pattern, $0) } }
        guard let best = matches.map(\.0.literalLength).max() else { return nil }
        let winners = matches.filter { $0.0.literalLength == best }
        guard winners.count == 1, let (pattern, captures) = winners.first else {
            throw TestCodeGeneratorError.ambiguousSelectorPattern(id: id, keys: winners.map(\.0.key).sorted())
        }
        return captures.reduce(pattern.expression) { expression, capture in
            expression.replacingOccurrences(of: "{{\(capture.key)}}", with: literal(capture.value))
        }
    }

    /// One pattern entry: its key split into literal text and placeholder names.
    struct Pattern {
        let key: String
        let expression: String
        let parts: [SelectorPatternPart]

        /// The number of literal characters in the key: more is more specific.
        var literalLength: Int {
            parts.reduce(0) { total, part in
                if case let .text(text) = part { return total + text.count }
                return total
            }
        }

        static func isPattern(_ key: String) -> Bool {
            !placeholders(in: key).isEmpty
        }

        /// `nil` for an exact entry. Throws when a pattern entry is malformed: adjacent placeholders,
        /// a repeated name, or a placeholder in the key but not the expression, or the other way round.
        init?(key: String, expression: String) throws {
            let names = Self.placeholders(in: key)
            guard !names.isEmpty else { return nil }
            func invalid(_ reason: String) -> TestCodeGeneratorError {
                .invalidSelectorPattern(key: key, reason: reason)
            }
            guard Set(names).count == names.count else { throw invalid("a placeholder name appears twice") }
            let expressionNames = Set(Self.placeholders(in: expression))
            if let dropped = names.first(where: { !expressionNames.contains($0) }) {
                throw invalid("{{\(dropped)}} is not used in the expression, so the selector would match more")
            }
            if let unknown = expressionNames.subtracting(names).sorted().first {
                throw invalid("the expression uses {{\(unknown)}}, which the key does not capture")
            }
            var parts = [SelectorPatternPart]()
            var rest = Substring(key)
            while let open = rest.range(of: "{{"), let close = rest[open.upperBound...].range(of: "}}") {
                if open.lowerBound > rest.startIndex {
                    parts.append(.text(String(rest[..<open.lowerBound])))
                }
                if case .placeholder = parts.last {
                    throw invalid("two placeholders need literal text between them")
                }
                parts.append(.placeholder(String(rest[open.upperBound ..< close.lowerBound])))
                rest = rest[close.upperBound...]
            }
            if !rest.isEmpty {
                parts.append(.text(String(rest)))
            }
            self.key = key
            self.expression = expression
            self.parts = parts
        }

        /// The captured text per placeholder when the key matches all of `id`, each capture one or
        /// more characters, shortest first.
        func captures(in id: String) -> [String: String]? {
            Self.match(parts[...], Substring(id))
        }

        private static func match(_ parts: ArraySlice<SelectorPatternPart>, _ text: Substring) -> [String: String]? {
            guard let part = parts.first else { return text.isEmpty ? [:] : nil }
            let rest = parts.dropFirst()
            switch part {
            case let .text(literal):
                guard text.hasPrefix(literal) else { return nil }
                return match(rest, text.dropFirst(literal.count))
            case let .placeholder(name):
                guard !text.isEmpty else { return nil }
                var end = text.index(after: text.startIndex)
                while true {
                    if var captures = match(rest, text[end...]) {
                        captures[name] = String(text[..<end])
                        return captures
                    }
                    guard end < text.endIndex else { return nil }
                    end = text.index(after: end)
                }
            }
        }

        /// The `{{name}}` placeholder names in `text`, in order.
        static func placeholders(in text: String) -> [String] {
            var names = [String]()
            var rest = Substring(text)
            while let open = rest.range(of: "{{"), let close = rest[open.upperBound...].range(of: "}}") {
                names.append(String(rest[open.upperBound ..< close.lowerBound]))
                rest = rest[close.upperBound...]
            }
            return names
        }
    }
}

/// A piece of a `selectorExpressions` pattern key: literal text, or a `{{name}}` placeholder.
enum SelectorPatternPart: Equatable {
    case text(String)
    case placeholder(String)
}

/// Checks a context's `selectorExpressions` pattern entries the way generation will, for reporting
/// before any test is generated.
public enum SelectorPatternCheck {
    /// A description of each malformed pattern entry, sorted by key.
    public static func problems(in expressions: [String: String]) -> [String] {
        expressions.sorted { $0.key < $1.key }.compactMap { entry in
            do {
                _ = try SelectorPatterns.Pattern(key: entry.key, expression: entry.value)
                return nil
            } catch {
                return "\(error)"
            }
        }
    }
}
