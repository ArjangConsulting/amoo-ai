import AmooCore
import AuditEngine

extension ToolRequest {
    // The checks each tool makes on its own arguments, made by the same parsers the tool then runs with,
    // so a call is refused before anything is read or sent, and `amoo flow check` refuses exactly what a
    // run would. A tool that parses an argument a new way gets its parser called here too.
    //
    // Left to the run: what depends on files, the project's config or the device (an app artifact or
    // recording that exists, an opted-in accessibility check, the app in front).
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func validateToolArguments(name: String, arguments: [String: String], platform: Platform?) throws {
        if let credential = arguments["credential"] {
            _ = try DriverToolExecutor.credentialRequest(credential, toolName: name, arguments: arguments)
        }
        switch name {
        case "tap_element":
            _ = try TapExpectation.parse(arguments)
        case "tap", "double_tap", "long_press", "swipe":
            _ = try CoordinateUnit(argument: arguments["unit"])
        case "find_elements":
            _ = try ElementPick.parse(arguments)
        case "fill_field", "assert_enabled", "assert_absent", "assert_value", "assert_selected", "assert_checked",
             "assert_state_description":
            if let selector = try DriverToolExecutor.preferredSelector(arguments: arguments, includeDescription: true) {
                try ElementPick.requirePreciseSelector(selector, pick: ElementPick.parse(arguments))
            }
        case "take_screenshot":
            if try DriverToolExecutor.preferredSelector(arguments: arguments) != nil {
                _ = try ElementPick.parse(arguments)
            }
        case "scroll":
            _ = try DriverToolExecutor.gestureDirection(arguments["direction"])
            _ = try DriverToolExecutor.gestureDistance(tool: name, arguments: arguments)
        case "scroll_to_element":
            _ = try DriverToolExecutor.scrollRequest(arguments)
        case "swipe_in_direction":
            if try DriverToolExecutor.swipeOrigin(arguments) != nil {
                _ = try CoordinateUnit(argument: arguments["unit"])
            } else {
                _ = try DirectionalSwipe(arguments)
            }
        case "drag":
            _ = try DriverToolExecutor.dragRequest(arguments)
        case "pinch":
            _ = try DriverToolExecutor.pinchRequest(arguments)
        case "press_key":
            _ = try DriverToolExecutor.keyPress(arguments)
        case "set_permission":
            _ = try DriverToolExecutor.permissionGrant(arguments["granted"])
        case "device_install_app":
            _ = try DriverToolExecutor.compileArguments(arguments)
        case "device_pull_app_file":
            _ = try DriverToolExecutor.appFileRequest(arguments: arguments)
        case "record_video":
            _ = try VideoRecordingOptions(arguments: arguments)
        case "start_recording":
            _ = try NativeVideo.outputURL(arguments["output"])
            _ = try RecordingLimits.maxSeconds(arguments["max_seconds"], platform: platform)
        case "audit_app", "audit_accessibility", "audit_security":
            _ = try DriverToolExecutor.auditRules(arguments, default: RulePacks.all)
        case "audit_accessibility_native", "test_voiceover", "test_talkback", "assert_talkback_speech":
            _ = try AccessibilityInspectionRequest(tool: name, arguments: arguments)
        case "assert_accessibility_journey":
            _ = try DriverToolExecutor.authoredJourney(arguments)
        case "check_accessibility":
            _ = try AccessibilityInspectionRequest.requiredAppID(arguments)
            _ = try DriverToolExecutor.settleArgument(arguments["settle_ms"])
            _ = try AccessibilityCheckExclusions.elementEntries(arguments["exclude_elements"])
        case "webview_eval":
            _ = try DriverToolExecutor.webViewExpression(arguments)
        default:
            break
        }
    }
}
