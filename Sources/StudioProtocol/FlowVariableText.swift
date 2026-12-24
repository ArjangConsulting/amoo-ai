/// The `${name}` references in a flow's text: the one scanner that runs, checks, calls and test
/// generation share.
public enum FlowVariableText {
    public enum Segment: Equatable, Sendable {
        case text(String)
        /// The name between `${` and the next `}`, as written.
        case reference(String)
    }

    /// `value` split at each reference. A `${` that nothing closes is text.
    public static func segments(in value: String) -> [Segment] {
        var segments: [Segment] = []
        var rest = Substring(value)
        while let open = rest.range(of: "${"), let close = rest[open.upperBound...].firstIndex(of: "}") {
            if open.lowerBound > rest.startIndex {
                segments.append(.text(String(rest[..<open.lowerBound])))
            }
            segments.append(.reference(String(rest[open.upperBound ..< close])))
            rest = rest[rest.index(after: close)...]
        }
        if !rest.isEmpty {
            segments.append(.text(String(rest)))
        }
        return segments
    }

    /// `value` with each reference replaced by what `replacement` returns for its name.
    public static func replacing(
        _ value: String,
        using replacement: (String) throws -> String
    ) rethrows -> String {
        try segments(in: value).map { segment in
            switch segment {
            case let .text(text): text
            case let .reference(name): try replacement(name)
            }
        }.joined()
    }

    /// The names `value` references, in order.
    public static func references(in value: String) -> [String] {
        segments(in: value).compactMap { segment in
            guard case let .reference(name) = segment else { return nil }
            return name
        }
    }

    /// The referenced names that are identifiers, which a generated test can name.
    public static func identifierReferences(in value: String) -> [String] {
        references(in: value).filter { name in
            guard let first = name.first, first.isLetter || first == "_" else { return false }
            return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        }
    }

    /// `value` with each reference that `variables` defines replaced, following references inside a
    /// variable's own value. `unresolved` answers for a name `variables` does not define, or one that
    /// refers back to itself; it receives the chain of names that led there.
    public static func expanding(
        _ value: String,
        from variables: [String: String],
        unresolved: (_ name: String, _ path: [String]) throws -> String
    ) rethrows -> String {
        try expanding(value, from: variables, path: [], unresolved: unresolved)
    }

    /// `value` as test generation fills it: a name `variables` does not define, one that refers back
    /// to itself and one in `keeping` stay written as references.
    public static func filling(
        _ value: String,
        from variables: [String: String],
        keeping: Set<String> = []
    ) -> String {
        expanding(value, from: variables.filter { !keeping.contains($0.key) }) { name, _ in "${\(name)}" }
    }

    private static func expanding(
        _ value: String,
        from variables: [String: String],
        path: [String],
        unresolved: (String, [String]) throws -> String
    ) rethrows -> String {
        try replacing(value) { name in
            guard let nested = variables[name], !path.contains(name) else { return try unresolved(name, path) }
            return try expanding(nested, from: variables, path: path + [name], unresolved: unresolved)
        }
    }
}
