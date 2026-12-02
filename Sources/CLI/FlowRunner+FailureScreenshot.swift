import AmooLogging
import AmooTools
import Foundation

private let logger = AmooLogger.forType(FailureScreenshot.self)

/// The screen as a failed flow step left it.
struct FailureScreenshot: Equatable {
    /// The saved file, or nil when the capture failed.
    var path: String?
    /// What the run's output says about it.
    var line: String
}

/// Saves the screen as a failed step left it, so every failure shows what was on screen. It goes next to
/// `report.json` as `NN-<step>-failure.png`, or, for a run without `--output-dir`, to a temporary folder
/// whose path the run prints.
func captureFailureScreen(
    stem: String,
    number: Int,
    executor: any ToolExecutor,
    context: FlowRunContext
) async -> FailureScreenshot {
    let name = String(format: "%02d-%@-failure.png", number, flowFileStem(stem))
    let directory: URL
    let file: URL
    if let output = context.outputDirectory {
        directory = output
        file = output.appending(path: name)
    } else {
        directory = FileManager.default.temporaryDirectory.appending(path: "amoo-flow-failures")
        file = directory.appending(path: "\(Int(Date().timeIntervalSince1970 * 1000))-\(name)")
    }
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
        logger.error("Could not create a folder for a failure screenshot", error: error, context: "step=\(number)")
        return FailureScreenshot(path: nil, line: "screenshot not saved: \(error)")
    }
    logger.info("Capturing the screen after a failed step", context: "step=\(number)")
    let result = await executor.execute(
        toolName: "take_screenshot",
        arguments: ["output": file.path, "return_image": "false"]
    )
    guard !result.isError else {
        logger.error(
            "Could not capture the screen after a failed step",
            error: FailureScreenshotError(message: result.content),
            context: "step=\(number)"
        )
        return FailureScreenshot(path: nil, line: "screenshot not saved: \(result.content)")
    }
    logger.info("Captured the screen after a failed step", context: "step=\(number)")
    return FailureScreenshot(path: file.path, line: "screenshot: \(file.path)")
}

/// A failure screenshot the device would not take.
private struct FailureScreenshotError: Error, CustomStringConvertible {
    let message: String

    var description: String {
        message
    }
}

/// Letters, digits and dashes only, so a step name always makes a safe file name.
func flowFileStem(_ raw: String) -> String {
    let cleaned = raw.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
    let collapsed = String(cleaned).split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
    return collapsed.isEmpty ? "screen" : String(collapsed.prefix(60))
}
