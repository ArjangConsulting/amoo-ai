import AmooLogging
import AmooTools
import Foundation
import StudioProtocol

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
    if let output = context.outputDirectory ?? context.runDirectory {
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
    let tree = await captureFailureHierarchy(beside: file, number: number, executor: executor, context: context)
    let treeLine = tree.map { "\n  view tree: \($0)" } ?? ""
    return FailureScreenshot(path: file.path, line: "screenshot: \(file.path)\(treeLine)")
}

/// Saves the element tree of the screen a failed step left, as `NN-<step>-failure.tree.txt`, with the
/// flow's secret values masked. A tree that cannot be read or written is logged and left out.
private func captureFailureHierarchy(
    beside screenshot: URL,
    number: Int,
    executor: any ToolExecutor,
    context: FlowRunContext
) async -> String? {
    let result = await executor.execute(toolName: "get_view_hierarchy", arguments: [:])
    guard !result.isError else {
        logger.error(
            "Could not read the view tree after a failed step",
            error: FailureScreenshotError(message: result.content),
            context: "step=\(number)"
        )
        return nil
    }
    let file = screenshot.deletingPathExtension().appendingPathExtension("tree.txt")
    do {
        try Data(context.secrets.redact(result.content).utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    } catch {
        logger.error("Could not save the view tree of a failed step", error: error, context: "step=\(number)")
        return nil
    }
    return file.path
}

/// With `--screenshots actions`, saves the screen before a step that can change it as
/// `NN-<step>-before.png`, next to `report.json` or in the runtime's run folder, and returns its path.
/// One frame, unsettled: the screen the step starts from. A capture that fails is logged and skipped.
func captureBeforeScreen(
    _ step: TestFlow.Step,
    stem: String,
    number: Int,
    _ executor: any ToolExecutor,
    _ context: FlowRunContext
) async -> String? {
    guard context.screenshotCapture == .actions, DriverToolExecutor.screenChangingTools.contains(step.tool) else {
        return nil
    }
    let directory = context.outputDirectory ?? context.runDirectory
        ?? FileManager.default.temporaryDirectory.appending(path: "amoo-flow-screens")
    let file = directory.appending(path: String(format: "%02d-%@-before.png", number, flowFileStem(stem)))
    do {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
    } catch {
        logger.error("Could not create a folder for a step screenshot", error: error, context: "step=\(number)")
        return nil
    }
    let result = await executor.execute(
        toolName: "take_screenshot",
        arguments: ["output": file.path, "return_image": "false", "settle_timeout_ms": "0"]
    )
    guard !result.isError else {
        logger.error(
            "Could not capture the screen before a step",
            error: FailureScreenshotError(message: result.content),
            context: "step=\(number)"
        )
        return nil
    }
    return file.path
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
