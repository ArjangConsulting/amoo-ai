// swiftlint:disable multiline_arguments
import Foundation

public extension ToolCatalog {
    /// Validates an invocation without connecting to or changing a device.
    static func validateArguments(tool: String, arguments: [String: String]) -> ToolResult? {
        do {
            _ = try ToolRequest(name: tool, arguments: arguments)
            return nil
        } catch let error as ToolExecutionError {
            return error.result
        } catch {
            return .error(String(describing: error))
        }
    }
}

extension ToolRequest {
    private static let contracts = Dictionary(
        uniqueKeysWithValues: ToolCatalog().toolDefinitions()
            .map { ($0.name, $0) }
    )

    /// Names of things that are not tools, and what to do instead; a caller that tried one is told.
    private static let notTools = [
        "check_id": "check_id is not a tool, and `amoo device` and `amoo flow` take no check_id argument:"
            + " an assertion's own result (passed, failure_kind) is its verdict."
    ]

    private static func unknownToolMessage(_ name: String) -> String {
        let hint = notTools[name].map { " " + $0 } ?? ""
        return "Unknown tool: \(name)." + hint + " `amoo capabilities` lists the tools."
    }

    static func validateSchema(name: String, arguments: [String: String]) throws {
        guard let definition = contracts[name] else {
            throw ToolExecutionError(code: "unknown_tool", message: unknownToolMessage(name))
        }
        if let key = arguments.keys.sorted().first(where: { definition.properties[$0] == nil }) {
            let error = invalidArgument(key, example: "get_capabilities tool=\(name) lists accepted arguments")
            let snake = SnakeCase.converting(key)
            let hint = snake != key && definition.properties[snake] != nil ? " Did you mean \(snake)?" : ""
            throw ToolExecutionError(
                code: error.code,
                message: "Unknown argument for \(name): \(key).\(hint) Accepted: "
                    + definition.properties.keys.sorted().joined(separator: ", ") + ". " + error.message,
                extra: error.extra
            )
        }
        for key in definition.required where arguments[key] == nil {
            if ["text", "value"].contains(key), arguments["credential"] != nil {
                continue
            }
            let error = invalidArgument(key, example: "\(key)=\(exampleValue(definition.properties[key]))")
            throw ToolExecutionError(
                code: error.code,
                message: "Missing required argument: \(key). " + error
                    .message + acceptedValues(definition.properties[key]),
                extra: error.extra
            )
        }
        for (key, raw) in arguments {
            if let property = definition.properties[key] {
                try validateProperty(property, key: key, raw: raw)
            }
        }
        for (key, range) in ["limit": 1 ... 2000, "max_nodes": 1 ... 2000, "offset": 0 ... 1_000_000] {
            if let raw = arguments[key], Int(raw).map(range.contains) != true {
                throw invalidArgument(key, example: "\(key)=\(range.lowerBound)")
            }
        }
    }

    private static func validateProperty(_ property: ToolInputProperty, key: String, raw: String) throws {
        if raw.contains("\0") {
            throw invalidArgument(key, example: "Omit NUL characters")
        }
        let valid = switch property.type {
        case "boolean": boolArgument(raw) != nil
        case "integer": Int(raw) != nil
        case "number": Double(raw).map(\.isFinite) == true
        case "array": (try? JSONDecoder().decode([Value].self, from: Data(raw.utf8))) != nil
        case "object": (try? JSONDecoder().decode([String: Value].self, from: Data(raw.utf8))) != nil
        default: true
        }
        if !valid {
            throw invalidArgument(key, example: "\(key)=\(exampleValue(property))")
        }
        let candidate = key == "platform" ? raw.lowercased() : raw
        if property.valuesAreExhaustive, let values = property.values, !values.contains(candidate) {
            if key == "platform" {
                let error = invalidArgument(key, example: "platform=ios")
                throw ToolExecutionError(
                    code: error.code, message: "Unknown platform. " + error.message, extra: error.extra
                )
            }
            let error = invalidArgument(key, example: "\(key)=\(values.first ?? "")")
            throw ToolExecutionError(
                code: error.code,
                message: error.message + acceptedValues(property),
                extra: error.extra
            )
        }
    }

    static func invalidArgument(_ key: String, example: String) -> ToolExecutionError {
        ToolExecutionError(
            code: "invalid_argument", message: "Invalid or missing argument '\(key)'. Example: \(example).",
            extra: ["argument": .string(key), "example": .string(example), "dispatch_status": .string("not_dispatched")]
        )
    }

    private static func acceptedValues(_ property: ToolInputProperty?) -> String {
        property?.values.map { " Accepted: " + $0.joined(separator: ", ") + "." } ?? ""
    }

    private static func exampleValue(_ property: ToolInputProperty?) -> String {
        switch property?.type {
        case "boolean": "true"
        case "number", "integer": "1"
        case "array": "[]"
        case "object": "{}"
        default: "\"Example value\""
        }
    }
}

// swiftlint:enable multiline_arguments

/// amoo's tool arguments, flow keys and results are snake_case (`timeout_ms`), not camelCase.
public enum SnakeCase {
    /// `key` in snake_case: `timeoutMs` becomes `timeout_ms`; a key already in it is unchanged.
    public static func converting(_ key: String) -> String {
        var converted = ""
        for character in key {
            if character.isUppercase {
                if !converted.isEmpty {
                    converted.append("_")
                }
                converted += character.lowercased()
            } else {
                converted.append(character)
            }
        }
        return converted
    }
}
