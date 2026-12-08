import StudioProtocol

/// Flow variables rendered as the expressions a test context maps them to (`varExpressions`).
///
/// `applying(to:)` gives each argument that refers to a mapped variable its written form, with every
/// other variable filled in from the plan's `vars`. Each emitter's `literal` then writes a value that
/// is exactly one mapped reference as the bare expression, and text around references as an
/// interpolated string literal in its language.
public enum VarExpressions {
    /// The test's `varExpressions` while it is being emitted; `literal` reads it.
    @TaskLocal static var scope: [String: String] = [:]

    /// One piece of an argument: literal text, or a mapped variable's expression.
    enum Part: Equatable {
        case text(String)
        case expression(String)
    }

    /// Arguments that hold text, where a String expression may stand. `element_`, `parent_` and `to_`
    /// forms count as their base key.
    static let textArguments: Set = ["text", "value", "expected", "contains", "id", "label", "contains_text"]

    /// Runs `body` with `test`'s `varExpressions`, and its extensions' launch environment, in scope for
    /// `literal`.
    static func withScope<T>(of test: StudioAuthoredTest, _ body: () throws -> T) rethrows -> T {
        let scope = (test.testContext?.varExpressions ?? [:])
            .merging(LaunchPlacement.extensionScope(for: test)) { mapped, _ in mapped }
        return try $scope.withValue(scope, operation: body)
    }

    /// The code for `value` in `framework` (`xcuitest`, `espresso` or `compose`) with `expressions`
    /// in scope, and whether it is one expression (`whole`) or a string around them (`interpolated`).
    /// `nil` when `value` refers to no name `expressions` maps.
    public static func code(
        for value: String,
        expressions: [String: String],
        framework: String
    ) -> (code: String, form: String)? {
        guard let parts = parts(of: value, expressions: expressions) else { return nil }
        let form = parts.count == 1 && parts.first.map { if case .expression = $0 { true } else { false } } == true
            ? "whole" : "interpolated"
        let code = $scope.withValue(expressions) {
            framework == "xcuitest" ? XCUITestEmitter.literal(value) : EspressoEmitter.literal(value)
        }
        return (code, form)
    }

    /// `value` split at each `${name}` that `expressions` maps, or `nil` when it holds none.
    static func parts(of value: String, expressions: [String: String]) -> [Part]? {
        guard !expressions.isEmpty, value.contains("${") else { return nil }
        var parts: [Part] = []
        var text = ""
        var rest = Substring(value)
        var found = false
        while let open = rest.range(of: "${"), let close = rest[open.upperBound...].firstIndex(of: "}") {
            let name = String(rest[open.upperBound ..< close])
            text += rest[..<open.lowerBound]
            if let expression = expressions[name] {
                if !text.isEmpty {
                    parts.append(.text(text))
                }
                text = ""
                parts.append(.expression(expression))
                found = true
            } else {
                text += rest[open.lowerBound ... close]
            }
            rest = rest[rest.index(after: close)...]
        }
        text += rest
        if !text.isEmpty {
            parts.append(.text(text))
        }
        return found ? parts : nil
    }

    /// `parts` as code: a lone expression bare, anything else as one string literal whose text is
    /// escaped by `escape` and whose expressions are written by `interpolate`.
    static func render(_ parts: [Part], escape: (String) -> String, interpolate: (String) -> String) -> String {
        if parts.count == 1, case let .expression(expression) = parts[0] {
            return expression
        }
        let body = parts.map { part in
            switch part {
            case let .text(text): escape(text)
            case let .expression(expression): interpolate(expression)
            }
        }.joined()
        return "\"\(body)\""
    }

    /// `test` with each argument that refers to a `varExpressions` variable taken from its written
    /// form, other variables filled in from the plan's `vars`, and the plan's warning about an
    /// undefined variable lifted from each operation whose references are now all mapped.
    public static func applying(to test: StudioAuthoredTest) throws -> StudioAuthoredTest {
        let expressions = test.testContext?.varExpressions ?? [:]
        guard !expressions.isEmpty, let plan = test.compiledPlan, let operations = plan.toolOperations else {
            return test
        }
        let vars = plan.vars ?? [:]
        var settled: Set<String> = []
        let rewritten = try operations.map { operation -> StudioToolOperation in
            guard !StudioExtensionCode.isExtensionTool(operation.tool) else {
                let names = (operation.references ?? operation.arguments).values.flatMap(referencedNames)
                if !names.isEmpty, names.allSatisfy({ expressions[$0] != nil }) {
                    settled.insert(operation.id)
                }
                return operation
            }
            var arguments = operation.arguments
            for (key, current) in operation.arguments {
                let written = operation.references?[key] ?? current
                let names = referencedNames(in: written)
                guard let mapped = names.first(where: { expressions[$0] != nil }) else { continue }
                guard isText(key) else {
                    throw TestCodeGeneratorError.varExpressionInNonTextArgument(
                        tool: operation.tool, argument: key, name: mapped
                    )
                }
                arguments[key] = filling(written, from: vars, keeping: expressions)
            }
            let remaining = arguments.values.flatMap(referencedNames)
            if remaining.allSatisfy({ expressions[$0] != nil }) {
                settled.insert(operation.id)
            }
            return StudioToolOperation(
                id: operation.id,
                tool: operation.tool,
                arguments: arguments,
                helper: operation.helper,
                references: operation.references
            )
        }
        let warnings = plan.warnings.map { warnings in
            warnings.filter { warning in
                !(warning.kind == .redacted && warning.reason.hasPrefix("uses ${")
                    && settled.contains("step-\(warning.actionIndex)"))
            }
        }
        let updated = plan.replacingToolOperations(rewritten)
        return test.replacingPlan(warnings.map(updated.replacingWarnings) ?? updated)
    }

    private static func isText(_ key: String) -> Bool {
        for prefix in ["element_", "parent_", "to_"] where key.hasPrefix(prefix) {
            return textArguments.contains(String(key.dropFirst(prefix.count)))
        }
        return textArguments.contains(key)
    }

    /// The identifier names of the `${name}` references in `value`.
    public static func referencedNames(in value: String) -> [String] {
        var names: [String] = []
        var rest = Substring(value)
        while let open = rest.range(of: "${"), let close = rest[open.upperBound...].firstIndex(of: "}") {
            let name = rest[open.upperBound ..< close]
            if let first = name.first, first.isLetter || first == "_",
               name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) {
                names.append(String(name))
            }
            rest = rest[rest.index(after: close)...]
        }
        return names
    }

    /// `value` with each `${name}` that `vars` defines and `keeping` does not map filled in, as
    /// `generate plan` fills it; a mapped name stays a reference for `literal` to render.
    public static func filling(
        _ value: String,
        from vars: [String: String],
        keeping: [String: String],
        resolving: [String] = []
    ) -> String {
        var output = ""
        var rest = Substring(value)
        while let open = rest.range(of: "${"), let close = rest[open.upperBound...].firstIndex(of: "}") {
            output += rest[..<open.lowerBound]
            let name = String(rest[open.upperBound ..< close])
            if keeping[name] == nil, let variable = vars[name], !resolving.contains(name) {
                output += filling(variable, from: vars, keeping: keeping, resolving: resolving + [name])
            } else {
                output += rest[open.lowerBound ... close]
            }
            rest = rest[rest.index(after: close)...]
        }
        return output + rest
    }
}

extension XCUITestEmitter {
    /// A Swift string literal of `value`, or the code for its mapped `varExpressions` references.
    static func literal(_ value: String) -> String {
        if let parts = VarExpressions.parts(of: value, expressions: VarExpressions.scope) {
            return VarExpressions.render(parts, escape: escapedBody, interpolate: { "\\(\($0))" })
        }
        return "\"\(escapedBody(value))\""
    }

    /// `value` escaped for the inside of a Swift string literal.
    static func escapedBody(_ value: String) -> String {
        var escaped =
            value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "\\r")
                .replacingOccurrences(of: "\t", with: "\\t")
        escaped = String(
            escaped.unicodeScalars.map { scalar -> String in
                guard scalar.value < 0x20 else { return String(scalar) }
                return "\\u{\(String(scalar.value, radix: 16))}"
            }.joined()
        )
        return escaped
    }
}

extension EspressoEmitter {
    /// A Kotlin string literal of `value`. `$` is escaped too, since Kotlin reads `"$name"` as a template.
    static func literal(_ value: String) -> String {
        if let parts = VarExpressions.parts(of: value, expressions: VarExpressions.scope) {
            return VarExpressions.render(parts, escape: escapedBody, interpolate: { "${\($0)}" })
        }
        return "\"\(escapedBody(value))\""
    }

    /// `value` escaped for the inside of a Kotlin string literal, `$` included.
    static func escapedBody(_ value: String) -> String {
        var escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        escaped = String(escaped.unicodeScalars.map { scalar -> String in
            guard scalar.value < 0x20 else { return String(scalar) }
            let hex = String(scalar.value, radix: 16)
            return "\\u\(String(repeating: "0", count: 4 - hex.count))\(hex)"
        }.joined())
        return escaped
    }
}
