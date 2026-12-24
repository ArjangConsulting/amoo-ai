import AmooCore
import AmooLogging
import AmooTools
import Foundation
import TestSession

private let logger = AmooLogger.forType(FlowCheckFinding.self)

func renderFlowCheckHelp() -> String {
    """
    Usage: amoo flow check <path.amoo.json> [--var name=value]... [--json]

    Lists every problem in a flow that `amoo flow` would refuse it for or fail a step on, without a
    device or runtime: unknown flow and step keys, unknown tools, arguments a tool does not take or
    values it rejects, and ${name} references that neither "vars", --var nor the environment define.
    ${device}, ${output_dir} and ${evidence_dir} count as defined. Each extension the flow uses is asked which steps
    it offers (its `describe`), as a run does before step 1; an extension may set variables at
    flow_start, so in a flow that uses one an undefined ${name} is a warning.

    Exit 0 when there is no problem (warnings allowed), 1 when there is.
    --json prints {"ok", "flow", "findings": [{"severity", "code", "step", "tool", "key", "message"}],
    "expanded"}. "expanded" is the flow with every call step replaced by the called flow's steps:
    {"platform", "extensions", "vars", "steps", "groups"}; "extensions" are the prefixes a run starts,
    from this flow and every called flow. Each step has its "step" number, as findings count them,
    its keys as written in its file (with the call's parameters filled in), and when it came from a
    call, "group" (the call path, as report.json names it) and "groups" (indexes into "groups",
    outermost first). Each group has "index", "name", "path", "flow", "with", "defaults" and
    "parent". "vars" is the flow's own vars and the --var names. A --var value, and a value whose
    name reads as a secret (password, token, secret, …), shows as "<redacted>". Environment values are
    left out.
    "expanded" is missing when the file is not a flow or a call cannot be expanded.
    `amoo flow` runs the same check before step 1 and runs nothing while it finds a problem.
    With AMOO_RUNTIME_ID set, activate_application without app_id may mean the app that runtime launched.
    A flow file named "check" runs as `amoo flow ./check`.
    """
}

/// `amoo flow check`: every problem in a flow file, found without a device.
func runFlowCheckCommand(_ arguments: [String]) async -> CLIResult {
    // A bare `help` asks for help, unless it names a flow file.
    let helpWord = arguments.first == "help" && !FileManager.default.fileExists(atPath: "help")
    if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") || helpWord {
        return CLIResult(output: renderFlowCheckHelp(), exitCode: arguments.isEmpty ? 64 : 0)
    }
    var flags = EnvFlagReader(arguments)
    let path: String
    let json: Bool
    var variables: [String: String] = [:]
    do {
        while let assignment = try flags.value("--var") {
            guard let equals = assignment.firstIndex(of: "="), equals != assignment.startIndex else {
                throw EnvCommandParseError.usage("--var expects name=value, got '\(assignment)'.")
            }
            variables[String(assignment[..<equals])] = String(assignment[assignment.index(after: equals)...])
        }
        json = flags.take("--json")
        let paths = flags.remainingPositionals()
        try flags.finish()
        guard paths.count == 1 else { return CLIResult(output: renderFlowCheckHelp(), exitCode: 64) }
        path = paths[0]
    } catch let EnvCommandParseError.usage(message) {
        return CLIResult(output: message + "\n\n" + renderFlowCheckHelp(), exitCode: 64)
    } catch {
        return CLIResult(output: "\(error)", exitCode: 64)
    }
    let fileURL = URL(fileURLWithPath: path).standardizedFileURL
    logger.info("Checking a flow", context: "variables=\(variables.count)")
    var findings: [FlowCheckFinding]
    var expanded: TestFlow?
    do {
        let data = try Data(contentsOf: fileURL)
        (findings, expanded) = await checkFlowExpanding(data, context: FlowCheckContext(
            variables: variables,
            outputDirectory: "<output-dir>",
            environment: ProcessInfo.processInfo.environment,
            describe: extensionDescriber(flowPath: fileURL.path, data: data),
            fileURL: fileURL,
            launchedAppID: runtimeLaunchedAppID(flag: nil, deviceID: nil)
        ))
    } catch {
        logger.error("Could not read a flow to check", error: error, context: "action=read")
        findings = [FlowCheckFinding(
            code: "invalid_flow",
            message: "Cannot read \(fileURL.path): \(error.localizedDescription)"
        )]
    }
    findings = maskingSecrets(in: findings, flow: expanded, variables: variables)
    let errors = findings.filter { $0.severity == .error }.count
    logger.info("Checked a flow", context: "errors=\(errors) warnings=\(findings.count - errors)")
    var report: [String: Value] = [
        "ok": .bool(errors == 0), "flow": .string(fileURL.path), "findings": .array(findings.map(\.value))
    ]
    report["expanded"] = expanded.map { FlowExpandedJSON.value($0, overrides: variables) }
    let output = json ? renderJSON(Value.object(report)) : renderFlowCheck(findings, path: fileURL.path)
    return CLIResult(output: output, exitCode: errors == 0 ? 0 : 1)
}

/// `findings` with every value the output must not show masked: `--var` values, and once the flow is
/// read, the environment values it uses and its secret-named vars.
private func maskingSecrets(
    in findings: [FlowCheckFinding],
    flow: TestFlow?,
    variables: [String: String]
) -> [FlowCheckFinding] {
    var secrets = ArtifactRedactor()
    let values = flow.map {
        flowSecretValues($0, overrides: variables, environment: ProcessInfo.processInfo.environment)
    } ?? Array(variables.values)
    for value in values {
        secrets.register(value)
    }
    return findings.map { finding in
        var masked = finding
        masked.message = secrets.redact(finding.message)
        return masked
    }
}

/// Asks an extension to describe itself, as a run does before step 1.
private func extensionDescriber(
    flowPath: String,
    data: Data
) -> @Sendable (String, ArtifactRedactor) async throws -> FlowExtensionDescription {
    let platform = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["platform"] as? String
    let run = FlowExtensionRun(id: UUID().uuidString, flowPath: flowPath, platform: platform ?? "", deviceID: nil)
    return { prefix, secrets in
        let session = FlowExtensionSession(invoker: ProcessFlowExtensionInvoker(secrets: secrets), run: run)
        await session.maskReplies(with: secrets)
        return try await session.describe(prefix: prefix)
    }
}

/// The run's own check before step 1: the problems that would make it refuse the flow or fail a step,
/// as one refusal, or `nil` to run. A file that is not a flow at all is left to the run, which says so.
func flowRunRefusal(
    _ data: Data,
    at fileURL: URL? = nil,
    overrides: FlowOverrides,
    store: DeviceRuntimeStore = DeviceRuntimeStore()
) async -> FlowOutcome? {
    let findings = await checkFlow(data, context: FlowCheckContext(
        variables: overrides.variables,
        deviceID: overrides.deviceID,
        outputDirectory: overrides.outputDirectory,
        environment: ProcessInfo.processInfo.environment,
        describe: nil,
        fileURL: fileURL,
        launchedAppID: runtimeLaunchedAppID(flag: overrides.runtimeID, deviceID: overrides.deviceID, store: store)
    )).filter { $0.code != "invalid_flow" }
    guard findings.contains(where: { $0.severity == .error }) else { return nil }
    logger.info("Refused a flow before step 1", context: "findings=\(findings.count)")
    let lines = findings.map(\.line)
    return FlowOutcome(
        output: (["Flow refused before any step ran:"] + lines
            + ["`amoo flow check <file>` lists these without a device."]).joined(separator: "\n"),
        exitCode: 1,
        failed: 1
    )
}
