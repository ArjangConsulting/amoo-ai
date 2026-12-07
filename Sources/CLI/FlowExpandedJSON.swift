import AmooTools
import Foundation
import TestSession

/// The `expanded` member of `amoo flow check --json`: the flow as a run sees it, with every `call`
/// step replaced by the called flow's steps, for tools that read flows without expanding calls.
enum FlowExpandedJSON {
    /// `flow` after expansion. A name given with `--var` (`overrides`) is listed but its value is never
    /// printed, and neither is a value from the files whose name reads as a secret (`password`,
    /// `token`, …): both show as `<redacted>`. Environment values are never included.
    static func value(_ flow: TestFlow, overrides: [String: String]) -> Value {
        // A secret filled into a step, as a called flow's default or a call's parameter, is masked there too.
        let secrets = secretRedactor(flow, overrides: overrides)
        let steps = flow.steps.enumerated().map { index, step in
            stepValue(step, number: index + 1).redacted(using: secrets)
        }
        let groups = flow.callGroups.enumerated().map { index, group in
            groupValue(group, index: index)
        }
        return .object([
            "platform": .string(flow.platform),
            "extensions": .array(flow.extensionPrefixes.map(Value.string)),
            "vars": .object(masked(flow.vars).merging(overrides.mapValues { _ in .string(redacted) }) { _, given in
                given
            }),
            "steps": .array(steps),
            "groups": .array(groups)
        ])
    }

    private static let redacted = "<redacted>"

    /// Every value the output must not show: each `--var` value, and each value of the flow's vars, a
    /// call's parameters or a called flow's defaults whose name reads as a secret.
    private static func secretRedactor(_ flow: TestFlow, overrides: [String: String]) -> ArtifactRedactor {
        var redactor = ArtifactRedactor()
        for value in overrides.values {
            redactor.register(value)
        }
        let named = [flow.vars] + flow.callGroups.flatMap { [$0.arguments, $0.defaults] }
        for (name, value) in named.flatMap(\.self) where ArtifactRedactor.isSensitiveKey(name) {
            redactor.register(value)
        }
        return redactor
    }

    /// `values` with every value whose name reads as a secret replaced by `<redacted>`.
    private static func masked(_ values: [String: String]) -> [String: Value] {
        Dictionary(uniqueKeysWithValues: values.map { name, value in
            (name, .string(ArtifactRedactor.isSensitiveKey(name) ? redacted : value))
        })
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
            "with": .object(masked(group.arguments)),
            "defaults": .object(masked(group.defaults))
        ]
        fields["parent"] = group.parent.map(Value.int)
        return .object(fields)
    }
}
