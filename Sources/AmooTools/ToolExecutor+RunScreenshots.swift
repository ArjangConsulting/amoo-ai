import AmooCore
import AmooLogging
import Foundation
import StudioProtocol

private let logger = AmooLogger.forType(RunCapture.self)

/// The run an `amoo device` call belongs to, and which of its calls save the screen to the run's
/// folder, `$TMPDIR/amoo-screenshots/<run_id>/`.
public struct RunCapture: Sendable, Equatable {
    /// The runtime's run (`amoo env up` makes one); `nil` for a call outside a runtime.
    public var runID: String?
    public var screenshots: ScreenshotCapture

    public init(runID: String? = nil, screenshots: ScreenshotCapture = .off) {
        self.runID = runID
        self.screenshots = screenshots
    }
}

extension DriverToolExecutor {
    /// amoo's own session / codegen lifecycle tools. A call to one is not an application test step,
    /// so it must never enter a session's recorded action history — otherwise `compile_session_to_plan`
    /// (which runs while the session is still active) records *itself*, and the compiler then has to
    /// carry it as a dropped step and the generator emits a trailing `XCTFail` for it.
    static let controlPlaneTools: Set<String> = [
        "start_session", "start_test_session", "end_session", "end_test_session",
        "list_sessions", "get_session_report", "compile_session_to_plan",
        "companion_warm", "companion_status", "session_startup_status", "reset_companion",
        "get_capabilities", "get_run_telemetry"
    ]

    /// Actions that can change what is on screen: with `screenshots=actions`, the screen before each.
    public static let screenChangingTools: Set = [
        "tap", "tap_element", "double_tap", "long_press", "drag", "swipe", "swipe_in_direction", "scroll",
        "scroll_to_element", "pinch", "set_text", "fill_field", "clear_text", "type_text", "press_key",
        "press_back", "press_home", "activate_application", "dismiss_keyboard", "navigate_to", "open_url",
        "device_launch_app",
        "device_terminate_app", "set_orientation", "set_appearance", "set_display_preset", "set_posture"
    ]

    /// Calls whose failure is about the screen, so the screen after one is saved: the actions, and the
    /// assertions about what is on it.
    static let screenFailureTools: Set<String> = screenChangingTools.union([
        "assert_visible", "assert_enabled", "assert_absent", "assert_value", "assert_selected",
        "assert_selected_count", "assert_checked", "assert_state_description", "assert_screen_changed"
    ])

    /// With `screenshots=actions`, saves the screen before an action that can change it. The agent's
    /// own thinking time has usually let it settle, so one frame shows what the action started from.
    func captureRunScreenBefore(tool: String, arguments: [String: String]) async {
        guard runScreenshotCapture == .actions, Self.screenChangingTools.contains(tool),
              arguments["session_id"] == nil
        else { return }
        _ = await captureRunScreen(tool: tool, moment: "before")
    }

    /// `result` with `failure_screenshot`, the screen a failed call left, when its run saves failures.
    /// Not after a call that failed before reaching the device, nor after one the device or companion
    /// could not answer, where a capture would only wait out its own deadline.
    func capturingRunScreenAfterFailure(
        _ result: ToolResult,
        tool: String,
        arguments: [String: String],
        marks: StageMarks
    ) async -> ToolResult {
        guard result.isError, runScreenshotCapture != .off, Self.screenFailureTools.contains(tool),
              arguments["session_id"] == nil, marks.dispatch != nil
        else { return result }
        var fields = result.structuredContent?.objectValue ?? [:]
        let unreachable = fields["failure_scope"] != nil || result.content.lowercased().contains("connection refused")
        guard !unreachable, let path = await captureRunScreen(tool: tool, moment: "failure") else { return result }
        fields["failure_screenshot"] = .string(path)
        var noted = result
        noted.structuredContent = .object(fields)
        noted.content += "\nScreenshot: \(path)"
        return noted
    }

    /// Saves one frame of the screen to the run's folder at the project's scale and returns its path,
    /// or `nil` when it could not be taken in time. Never fails the call it belongs to.
    private func captureRunScreen(tool: String, moment: String) async -> String? {
        let started = ContinuousClock.now
        logger.debug("Capturing a run screenshot", context: "tool=\(tool) moment=\(moment)")
        do {
            let shot = try await OperationDeadline.read(until: .now + .milliseconds(Self.runScreenshotMilliseconds)) {
                try await self.defaultDriver.takeScreenshot(ScreenshotRequestOptions(pointResolution: true))
            }
            var data = Data(shot.bytes)
            if shot.appliedScale == nil, let density = shot.density ?? shot.geometry?.scale, density > 1,
               let scaled = ScreenshotScaler.scaled(data, by: 1 / density, format: shot.format) {
                data = scaled
            }
            let projectScale = screenshotPolicy().scale
            if projectScale < 1, let reduced = ScreenshotScaler.scaled(data, by: projectScale, format: shot.format) {
                data = reduced
            }
            guard let path = Self.runScreenshotPath(
                folder: runScreenshotFolder, stem: "\(tool)-\(moment)", format: shot.format
            ) else { return nil }
            try data.write(to: URL(fileURLWithPath: path))
            if let call = RunCallIdentity.current {
                await runTelemetry.screenshot(call, path: path)
            }
            logger.info(
                "Saved a run screenshot",
                context: "tool=\(tool) moment=\(moment) ms=\(Self.milliseconds(started.duration(to: .now)))"
            )
            return path
        } catch {
            logger.error("Run screenshot failed", error: error, context: "tool=\(tool) moment=\(moment)")
            return nil
        }
    }

    /// How long one run screenshot may take before the call goes on without it.
    static let runScreenshotMilliseconds = 3000

    /// A new file in `$TMPDIR/amoo-screenshots/<folder>/`, a folder only this user can read, named
    /// so its files sort in the order they were taken.
    static func runScreenshotPath(folder: String, stem: String, format: ImageFormat) -> String? {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "amoo-screenshots/\(folder)", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            logger.error("Could not create the run screenshot folder", error: error, context: "folder=\(folder)")
            return nil
        }
        let stamp = Date().ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true))
            .replacingOccurrences(of: ":", with: "")
        let suffix = UUID().uuidString.prefix(6)
        let ext = format == .jpeg ? "jpg" : "png"
        return directory.appending(path: "\(stamp)-\(stem)-\(suffix).\(ext)").path
    }
}
