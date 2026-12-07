import AmooTools
import Foundation

/// The `expanded` member of `amoo flow check --json`: the flow as a run sees it, with every `call`
/// step replaced by the called flow's steps, for tools that read flows without expanding calls.
enum FlowExpandedJSON {
    /// `flow` after expansion, with the `--var` values in `overrides` over its own `vars`.
    /// Environment values are never included.
    static func value(_ flow: TestFlow, overrides: [String: String]) -> Value {
        let steps = flow.steps.enumerated().map { index, step in
            stepValue(step, number: index + 1)
        }
        let groups = flow.callGroups.enumerated().map { index, group in
            groupValue(group, index: index)
        }
        return .object([
            "platform": .string(flow.platform),
            "extensions": .array(flow.extensionPrefixes.map(Value.string)),
            "vars": .object(flow.vars.merging(overrides) { _, given in given }.mapValues(Value.string)),
            "steps": .array(steps),
            "groups": .array(groups)
        ])
    }

    private static func stepValue(_ step: FlowStep, number: Int) -> Value {
        var fields: [String: Value] = [:]
        if let data = try? JSONEncoder().encode(step),
           case let .object(encoded)? = try? JSONDecoder().decode(Value.self, from: data) {
            fields = encoded
        }
        fields["step"] = .int(number)
        fields["group"] = step.group.map(Value.string)
        if !step.groupInstances.isEmpty {
            fields["groups"] = .array(step.groupInstances.map(Value.int))
        }
        return .object(fields)
    }

    private static func groupValue(_ group: FlowCallGroup, index: Int) -> Value {
        var fields: [String: Value] = [
            "index": .int(index),
            "name": .string(group.name),
            "path": .string(group.path),
            "flow": .string(group.flow),
            "with": .object(group.arguments.mapValues(Value.string)),
            "defaults": .object(group.defaults.mapValues(Value.string))
        ]
        fields["parent"] = group.parent.map(Value.int)
        return .object(fields)
    }
}
