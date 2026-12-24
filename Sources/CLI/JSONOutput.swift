import AmooTools
import Foundation

/// One JSON object per CLI call (`--json`): sorted keys, ISO-8601 dates, no pretty-printing, so a
/// caller's context holds a single compact line.
func renderJSON(_ value: some Encodable) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(value), let text = String(bytes: data, encoding: .utf8) else {
        return #"{"ok":false,"error":"failed to encode JSON output"}"#
    }
    return text
}

extension ToolVerdict {
    /// The process exit code for a run or call with this verdict: 0 pass, 1 fail, 4 unknown. Usage
    /// errors (64) and a device controlled by another session (3) are decided before any verdict.
    var exitCode: Int32 {
        switch self {
        case .pass: 0
        case .fail: 1
        case .unknown: Self.unknownExitCode
        }
    }

    /// The exit code that means "amoo could not tell; nothing was asserted".
    static let unknownExitCode: Int32 = 4

    /// The verdict an exit code from ``exitCode`` stands for; any other non-zero code is a failure.
    init(exitCode: Int32) {
        switch exitCode {
        case 0: self = .pass
        case Self.unknownExitCode: self = .unknown
        default: self = .fail
        }
    }
}

private struct DeviceCommandJSON: Encodable {
    let tool: String
    let ok: Bool
    let verdict: ToolVerdict
    let content: String
    let structured: Value?
}

/// One `amoo device` call's output and exit code: 0 when it passed, 1 when it failed, 4 when the tool
/// could not tell (`verdict: unknown`).
func deviceCommandResult(
    options: DeviceCommandOptions,
    content: String,
    verdict: ToolVerdict,
    structured: Value?
) -> CLIResult {
    let output = options.json
        ? renderJSON(DeviceCommandJSON(
            tool: options.tool, ok: verdict == .pass, verdict: verdict, content: content, structured: structured
        ))
        : content
    return CLIResult(output: output, exitCode: verdict.exitCode)
}
