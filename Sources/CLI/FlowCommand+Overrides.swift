import AmooCore
import AmooTools
import Foundation

/// `amoo flow <arguments>`: reads the command line, then runs the flow it names.
func runFlowCommandLine(_ arguments: [String]) async -> CLIResult {
    var flags = EnvFlagReader(arguments)
    var overrides = FlowOverrides()
    var path: String?
    do {
        try parseFlowOverrides(&flags, into: &overrides)
        let paths = flags.remainingPositionals()
        path = paths.count == 1 ? paths.first : nil
        try flags.finish()
        guard let path else {
            throw EnvCommandParseError.usage("amoo flow runs one flow file, got \(paths.count).")
        }
        return await runFlowCommand(path: path, overrides: overrides)
    } catch let EnvCommandParseError.usage(message) {
        return flowUsageError(message, path: path, overrides: overrides)
    } catch {
        return flowUsageError("\(error)", path: path, overrides: overrides)
    }
}

/// Reads the flags of `amoo flow` before its path into `overrides`. `--output-dir` and `--devices` come
/// first, so an error in a later flag still knows where the run's report goes.
func parseFlowOverrides(_ flags: inout EnvFlagReader, into overrides: inout FlowOverrides) throws {
    overrides.outputDirectory = try flags.value("--output-dir")
    overrides.devices = try flowDeviceTargets(from: flags.value("--devices"))
    overrides.deviceID = try flags.value("--device")
    overrides.port = try flags.int("--port")
    overrides.runtimeID = try flags.value("--runtime-id")
    overrides.continueOnError = flags.take("--continue-on-error")
    overrides.recordVideo = flags.take("--record-video")
    overrides.screenshots = try parseScreenshotCapture(flags.value("--screenshots"))
    if overrides.recordVideo, overrides.outputDirectory == nil {
        throw EnvCommandParseError.usage("--record-video saves <output-dir>/recording.mp4; pass --output-dir.")
    }
    while let assignment = try flags.value("--var") {
        guard let equals = assignment.firstIndex(of: "="), equals != assignment.startIndex else {
            throw EnvCommandParseError.usage("--var expects name=value, got '\(assignment)'.")
        }
        overrides.variables[String(assignment[..<equals])] = String(assignment[assignment.index(after: equals)...])
    }
}

/// Parses `--devices a,b:22112` into targets, rejecting an entry that is not `id` or `id:port`.
func flowDeviceTargets(from raw: String?) throws -> [FlowDeviceTarget] {
    guard let raw else { return [] }
    return try raw.split(separator: ",").map { entry in
        guard let target = FlowDeviceTarget(parsing: String(entry)) else {
            throw EnvCommandParseError.usage("--devices entries are <id> or <id>:<port>, got '\(entry)'.")
        }
        return target
    }
}

extension FlowOverrides {
    /// These overrides for one `--devices` entry: its device and port, `${device}`, and its own folder
    /// under `--output-dir`.
    func targeting(_ target: FlowDeviceTarget) -> Self {
        var single = self
        single.devices = []
        single.deviceID = target.deviceID
        single.port = target.port ?? port
        single.variables["device"] = target.deviceID
        if let base = outputDirectory {
            single.outputDirectory = URL(fileURLWithPath: base).appending(path: target.deviceID).path
        }
        return single
    }
}
