import AmooCore
import StudioProtocol

/// A run's `${name}` references, looked up in its variables and then its environment. Variables may
/// refer to other variables; environment values are taken as written, since a secret may contain `${`.
struct FlowVariableResolver {
    let variables: [String: String]
    let environment: [String: String]

    /// The names `value` needs that nothing defines, following references through `variables`, each once.
    func undefined(in value: String) -> [String] {
        var missing: [String] = []
        var visited: Set<String> = []
        func visit(_ text: String) {
            for name in FlowVariableText.references(in: text) where visited.insert(name).inserted {
                if let nested = variables[name] {
                    visit(nested)
                } else if environment[name] == nil {
                    missing.append(name)
                }
            }
        }
        visit(value)
        return missing
    }

    /// `value` with every reference filled in. A name found nowhere is an error, so a typo does not
    /// silently type the literal text `${name}`.
    func resolve(_ value: String) throws -> String {
        try FlowVariableText.expanding(value, from: variables) { name, path in
            if path.contains(name) {
                let chain = (path + [name]).map { "${\($0)}" }.joined(separator: " -> ")
                throw AmooError.commandFailed(command: "flow", output: "Variable refers to itself: \(chain)")
            }
            guard let literal = environment[name] else {
                throw AmooError.commandFailed(command: "flow", output: "Missing variable or environment value: \(name)")
            }
            return literal
        }
    }
}

extension TestFlow {
    /// The variables a run and a check of this flow read, later entries winning: the flow's `vars`,
    /// `${device}`, `${output_dir}`, `${evidence_dir}` (the output directory unless `vars` sets it) and
    /// `inputs` (`--var`).
    func resolvedVariables(
        _ inputs: [String: String],
        device: String?,
        outputDirectory: String?
    ) -> [String: String] {
        var values = vars
        values["device"] = device ?? "booted"
        values["output_dir"] = outputDirectory
        values["evidence_dir"] = values["evidence_dir"] ?? outputDirectory
        return values.merging(inputs) { _, override in override }
    }
}
