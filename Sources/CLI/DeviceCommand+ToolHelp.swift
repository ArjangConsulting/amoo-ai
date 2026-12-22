import AmooTools

/// A request for one device tool's arguments: `amoo device <tool> --help`.
struct DeviceToolHelpRequest: Equatable {
    var tool: String
    /// `--json`: the schema `amoo capabilities --tool` prints, instead of text.
    var json: Bool
}

/// The help `args` asks for, one tool's or the command's; `nil` when it asks for none.
func deviceHelp(_ args: [String]) -> CLIResult? {
    if let request = deviceToolHelpRequest(args) {
        return runDeviceToolHelp(request)
    }
    return isHelpRequest(args) ? CLIResult(output: renderDeviceHelp(), exitCode: 0) : nil
}

/// Prints the tool's arguments without a device or companion.
func runDeviceToolHelp(_ request: DeviceToolHelpRequest) -> CLIResult {
    if request.json {
        return runCapabilitiesCommand(["--tool", request.tool])
    }
    guard let definition = ToolCatalog().toolDefinitions().first(where: { $0.name == request.tool }) else {
        let flowOnly = FlowPseudoTool.definitions[request.tool] != nil
        return CLIResult(
            output: flowOnly
                ? "\(request.tool) is a flow step, not a device tool. See `amoo capabilities --tool \(request.tool)`."
                : "Unknown tool '\(request.tool)'. `amoo device --help` lists the tools.",
            exitCode: 64
        )
    }
    return CLIResult(output: renderDeviceToolHelp(definition), exitCode: 0)
}

/// Usage, description and arguments of one tool, the required ones first.
func renderDeviceToolHelp(_ definition: ToolDefinition) -> String {
    let required = Set(definition.required)
    let names = definition.properties.keys.sorted {
        required.contains($0) == required.contains($1) ? $0 < $1 : required.contains($0)
    }
    let usage = names.filter(required.contains).map { " \($0)=<\(definition.properties[$0]?.type ?? "string")>" }
        .joined()
    var lines = [
        "Usage: amoo device [--runtime-id <id>] [--json] \(definition.name)\(usage)"
            + (names.count > required.count ? " [key=value ...]" : ""),
        "",
        definition.description
    ]
    if ToolCatalog.longLivedOnlyTools.contains(definition.name) {
        lines += ["", ToolCatalog.longLivedOnlyMessage]
    }
    lines += ["", names.isEmpty ? "It takes no arguments." : "Arguments:"]
    for name in names {
        guard let property = definition.properties[name] else { continue }
        lines.append("  \(name)  <\(property.type)>\(required.contains(name) ? "  required" : "")")
        lines.append("      \(property.description)")
        if let values = property.values, !values.isEmpty {
            let label = property.valuesAreExhaustive ? "One of" : "For example"
            lines.append("      \(label): \(values.joined(separator: ", "))")
        }
    }
    lines += ["", "Results and the JSON schema: amoo capabilities --tool \(definition.name)"]
    return lines.joined(separator: "\n")
}
