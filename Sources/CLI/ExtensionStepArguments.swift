import AmooTools
import Foundation
import StudioProtocol
import TestCodeGenerator

/// An extension step's `step` object for an `emit` request.
///
/// Its arguments are the plan's, except where the flow wrote a `${name}` that the test context maps in
/// `varExpressions`: that string keeps the reference as written, with every other variable filled in,
/// and `expressions` gives the code that stands for it in the request's framework, keyed by a JSON
/// Pointer (RFC 6901) into `arguments`, with `expression_forms` saying whether that code is one
/// expression (`whole`) or a string literal around some (`interpolated`).
struct ExtensionStepArguments {
    let operation: StudioToolOperation
    let vars: [String: String]
    let expressions: [String: String]
    let framework: String

    func request(tool: String) throws -> Value {
        let filled = Self.arguments(operation.arguments)
        var codes: [String: Value] = [:]
        var forms: [String: Value] = [:]
        var arguments = filled
        if !expressions.isEmpty {
            let written = Self.arguments(operation.arguments.merging(operation.references ?? [:]) { $1 })
            arguments = try walk(written, filled: filled, pointer: "", codes: &codes, forms: &forms)
        }
        var step: [String: Value] = ["tool": .string(tool), "arguments": arguments]
        if !codes.isEmpty {
            step["expressions"] = .object(codes)
            step["expression_forms"] = .object(forms)
        }
        return .object(step)
    }

    /// An operation's arguments as `emit` sends them: the flow's JSON when the plan kept it, else text.
    private static func arguments(_ arguments: [String: String]) -> Value {
        arguments[StudioExtensionCode.argumentsJSONArgument]
            .flatMap { try? JSONDecoder().decode(Value.self, from: Data($0.utf8)) }
            ?? .object(arguments.mapValues(Value.string))
    }

    /// `written` where a string refers to a mapped variable, `filled` everywhere else.
    private func walk(
        _ written: Value,
        filled: Value?,
        pointer: String,
        codes: inout [String: Value],
        forms: inout [String: Value]
    ) throws -> Value {
        switch written {
        case let .string(text):
            let kept = FlowVariableText.filling(text, from: vars, keeping: Set(expressions.keys))
            guard let rendered = VarExpressions.code(for: kept, expressions: expressions, framework: framework) else {
                return filled ?? written
            }
            codes[pointer] = .string(rendered.code)
            forms[pointer] = .string(rendered.form)
            return .string(kept)
        case let .object(members):
            var result: [String: Value] = [:]
            for (key, value) in members {
                if FlowVariableText.identifierReferences(in: key).contains(where: { expressions[$0] != nil }) {
                    throw ExtensionCodeError.referenceInKey(tool: operation.tool, key: key)
                }
                result[key] = try walk(
                    value,
                    filled: filled?.objectValue?[key],
                    pointer: "\(pointer)/\(Self.escaped(key))",
                    codes: &codes,
                    forms: &forms
                )
            }
            return .object(result)
        case let .array(items):
            let filledItems = filled?.arrayValue
            return try .array(items.indices.map { index in
                try walk(
                    items[index],
                    filled: filledItems.flatMap { $0.indices.contains(index) ? $0[index] : nil },
                    pointer: "\(pointer)/\(index)",
                    codes: &codes,
                    forms: &forms
                )
            })
        default:
            return filled ?? written
        }
    }

    /// `key` as one JSON Pointer reference token: `~` as `~0`, `/` as `~1`.
    private static func escaped(_ key: String) -> String {
        key.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
    }
}
