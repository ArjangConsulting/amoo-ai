// The dispatcher is intentionally exhaustive so the public tool catalog has one routing point.
// swiftlint:disable file_length
import AmooCore
import AuditEngine
import Foundation
import TestSession

extension DriverToolExecutor {
    // swiftlint:disable cyclomatic_complexity function_body_length
    func dispatch(toolName: String, arguments: [String: String]) async throws -> ToolResult {
        let driver = try await Self.controlPlaneTools.contains(toolName)
            ? defaultDriver : resolveDriver(arguments: arguments)
        switch toolName {
        case "get_capabilities":
            return try await executeCapabilities(arguments: arguments)

        case "get_run_telemetry":
            return try await executeRunTelemetry(arguments: arguments)

        case "get_verification_report":
            return try await executeVerificationReport(arguments: arguments)

        case "device_health":
            return try await executeDeviceHealth(driver: driver, arguments: arguments)

        case "run_steps":
            return try await executeBatch(arguments: arguments)

        // Device lifecycle
        case "device_boot":
            return try await executeDeviceBoot(driver: driver, arguments: arguments)

        case "device_shutdown":
            let target = try? await OperationDeadline.read(until: .now + .seconds(2), operation: {
                try await driver.deviceInfo()
            })
            if let expected = arguments["device_id"], expected != target?.id {
                throw ToolExecutionError(
                    code: "device_mismatch",
                    message: "device_shutdown targets \(target?.id ?? "an unidentified device"), not \(expected)."
                        + " Target the runtime that owns \(expected), or omit device_id. Nothing was shut down."
                )
            }
            try await driver.shutdown()
            guard let target else { return .success("Device shut down") }
            return .success(
                "Shut down \(target.platform.rawValue) device \(target.id)."
                    + " It acts on the device the call targets: --runtime-id, --device, or the default"
                    + " \(target.platform.rawValue) device.",
                structuredContent: .object([
                    "platform": .string(target.platform.rawValue), "device_id": .string(target.id)
                ])
            )

        case "device_wake":
            var state = try await driver.wake()
            if arguments["unlock"]?.lowercased() == "true", state == .locked {
                state = try await driver.dismissKeyguard()
                guard state != .locked else {
                    throw ToolExecutionError(
                        code: "credential_required",
                        message: "The device is locked by a PIN, pattern or passphrase. amoo never enters"
                            + " credentials. Ask the person holding the device to unlock it, then retry."
                    )
                }
            }
            guard state == .on || state == .locked else {
                throw ToolExecutionError(
                    code: "postcondition_failed",
                    message: "Display wake is unverified; screen reports \(state.rawValue)."
                )
            }
            return .success(
                state == .locked
                    ? "Display is awake and locked. Android sleeps a locked display again after about 10 seconds."
                    + " Unlock it before visible checks." :
                    "Display is awake.",
                structuredContent: .object([
                    "screen_state": .string(state.rawValue), "verified": .bool(state == .on || state == .locked)
                ])
            )

        case "device_install_app":
            guard let rawPath = arguments["path"] else {
                return .error("Missing required argument: path")
            }
            // An unknown platform still gets the existence check; only the shape check needs it.
            let platform = try? await driver.deviceInfo().platform
            let path: String
            do {
                path = try AppArtifactPath.validated(rawPath, platform: platform)
            } catch {
                return .error("device_install_app failed: \(error)")
            }
            let contention = await foreignBuildDetector.contentionWarning(
                deviceID: try? driver.deviceInfo().id
            )
            let compile = try compileRequest(arguments: arguments, driver: driver)
            try await driver.installApp(path: path)
            var fields: [String: Value] = [
                "installation": .string("installed"), "path": .string(path),
                "launch": .string("not_requested"), "data_policy": .string("preserved")
            ]
            if let compile {
                fields["compile"] = try await compileInstalledApp(compile)
            }
            if let contention {
                fields["warnings"] = .array([.string(contention)])
            }
            return .success(
                "App installed from \(path)" + (contention.map { "\n⚠️ \($0)" } ?? ""),
                structuredContent: .object(fields)
            )

        case "device_launch_app":
            guard let appID = arguments["app_id"] else {
                return .error("Missing required argument: app_id")
            }
            let launchArgs: [String] = arguments["launch_args"]
                .map { $0.split(separator: ",").map(String.init) } ?? []
            let env = Self.parseEnvironment(arguments["environment"])
            let receipt = try await driver.launchAppWithReceipt(appID: appID, arguments: launchArgs, environment: env)
            // Bind the launched app as the companion's target before verifying. With no target
            // bound, the iOS companion reports `com.apple.springboard` as frontmost even while the
            // launched app is on screen, so `verifyLaunch` reported healthy launches as failures.
            // Best effort: a driver without target binding falls back to frontmost detection.
            try? await driver.setTargetApp(bundleID: appID)
            var result = await verifyLaunch(
                appID: appID,
                driver: driver,
                timeoutMS: arguments["timeout_ms"].flatMap(Int.init) ?? 5000
            )
            var fields = result.structuredContent?.objectValue ?? [:]
            fields["launch"] = try Value(receipt)
            fields["target_app_id"] = .string(appID)
            if !result.isError {
                awaitingFirstReadAfterLaunch = true
            }
            result.structuredContent = .object(fields)
            return result

        case "device_terminate_app":
            guard let appID = arguments["app_id"] else {
                return .error("Missing required argument: app_id")
            }
            try await driver.terminateApp(appID: appID)
            return .success("App terminated: \(appID)")

        case "device_pull_app_file":
            return try await executePullAppFile(driver: driver, arguments: arguments)

        case "device_uninstall_app":
            guard let appID = arguments["app_id"] else {
                return .error("Missing required argument: app_id")
            }
            try await driver.uninstallApp(appID: appID)
            return .success("App uninstalled: \(appID)")

        // Touch actions
        case "tap":
            guard let x = arguments["x"].flatMap(Double.init),
                  let y = arguments["y"].flatMap(Double.init)
            else {
                return .error("Missing required arguments: x, y (numbers)")
            }
            let point = try await convertToPoints(x: x, y: y, unit: arguments["unit"], driver: driver)
            try await driver.tap(at: Point(x: point.x, y: point.y))
            return .success("Tapped at (\(point.x), \(point.y)) pts")

        case "double_tap":
            guard let x = arguments["x"].flatMap(Double.init),
                  let y = arguments["y"].flatMap(Double.init)
            else {
                return .error("Missing required arguments: x, y (numbers)")
            }
            let point = try await convertToPoints(x: x, y: y, unit: arguments["unit"], driver: driver)
            try await driver.doubleTap(at: Point(x: point.x, y: point.y))
            return .success("Double tapped at (\(point.x), \(point.y)) pts")

        case "long_press":
            guard let x = arguments["x"].flatMap(Double.init),
                  let y = arguments["y"].flatMap(Double.init)
            else {
                return .error("Missing required arguments: x, y (numbers)")
            }
            let ms = arguments["duration_ms"].flatMap(Int.init) ?? 500
            let point = try await convertToPoints(x: x, y: y, unit: arguments["unit"], driver: driver)
            try await driver.longPress(
                at: Point(x: point.x, y: point.y),
                duration: Duration(milliseconds: ms)
            )
            return .success("Long pressed at (\(point.x), \(point.y)) pts for \(ms)ms")

        // Gesture actions
        case "swipe":
            guard let fromX = arguments["from_x"].flatMap(Double.init),
                  let fromY = arguments["from_y"].flatMap(Double.init),
                  let toX = arguments["to_x"].flatMap(Double.init),
                  let toY = arguments["to_y"].flatMap(Double.init)
            else {
                return .error("Missing required arguments: from_x, from_y, to_x, to_y")
            }
            let ms = arguments["duration_ms"].flatMap(Int.init) ?? 300
            let unit = arguments["unit"]
            let start = try await convertToPoints(x: fromX, y: fromY, unit: unit, driver: driver)
            let end = try await convertToPoints(x: toX, y: toY, unit: unit, driver: driver)
            try await driver.swipe(
                from: Point(x: start.x, y: start.y),
                to: Point(x: end.x, y: end.y),
                duration: Duration(milliseconds: ms)
            )
            return .success(
                "Swiped from (\(start.x),\(start.y)) to (\(end.x),\(end.y)) pts"
            )

        case "swipe_in_direction":
            guard let dirStr = arguments["direction"] else {
                return .error("Missing required argument: direction (up|down|left|right)")
            }
            guard let direction = parseDirection(dirStr) else {
                return .error("Invalid direction: \(dirStr). Use up, down, left, or right.")
            }
            if arguments["distance_fraction"] != nil {
                return try await swipeElementByFraction(direction, arguments: arguments, driver: driver)
            }
            let requested = SwipeRequest(arguments)
            let distance = requested.distance ?? 300
            if let tooShort = Self.gestureDistanceError(tool: "swipe_in_direction", distance: distance) {
                return tooShort
            }
            let ms = requested.milliseconds ?? 400
            // Both given means both must match, like id + label everywhere else.
            let elementID = arguments["element_id"].flatMap { $0.isEmpty ? nil : $0 }
            let elementLabel = arguments["element_label"].flatMap { $0.isEmpty ? nil : $0 }
            let element: ElementSelector? = elementID == nil && elementLabel == nil
                ? nil
                : ElementSelector(id: elementID, label: elementLabel)
            let gesture = PickedSwipe(
                direction: direction,
                distance: distance,
                durationMilliseconds: ms,
                lookUntil: Self.swipeLookDeadline(arguments: arguments)
            )
            if let pick = try ElementPick.parse(arguments) {
                guard let element else {
                    return .error(
                        "swipe_in_direction failed: index/first pick one of several matches of"
                            + " element_id or element_label; pass one of them."
                    )
                }
                return try await swipePickedElement(
                    element,
                    pick: pick,
                    gesture: gesture,
                    driver: driver,
                    appID: queryScopeAppID(arguments: arguments, driver: driver)
                )
            }
            try await swipeWaitingForElement(element, gesture: gesture, requested: requested, driver: driver)
            return await swipeOutcome(dirStr, requested: requested, driver: driver, arguments: arguments)

        case "scroll":
            guard let dirStr = arguments["direction"] else {
                return .error("Missing required argument: direction (up|down|left|right)")
            }
            guard let direction = parseDirection(dirStr) else {
                return .error("Invalid direction: \(dirStr). Use up, down, left, or right.")
            }
            let distance = arguments["distance"].flatMap(Double.init) ?? 300
            if let tooShort = Self.gestureDistanceError(tool: "scroll", distance: distance) {
                return tooShort
            }
            let (area, aboveKeyboard) = await scrollArea(
                driver: driver, appID: queryScopeAppID(arguments: arguments, driver: driver)
            )
            try await scroll(direction, by: distance, within: aboveKeyboard ? area : nil, driver: driver)
            return .success("Scrolled \(dirStr) by \(distance)" + (aboveKeyboard ? " above the keyboard" : ""))

        case "drag":
            return try await executeDrag(arguments: arguments, driver: driver)

        case "pinch":
            return try await executePinch(arguments: arguments, driver: driver)

        case "scroll_to_element":
            return try await executeScrollToElement(arguments: arguments, driver: driver)

        case "dismiss_keyboard":
            return try await executeDismissKeyboard(arguments: arguments, driver: driver)

        // Text actions
        case "type_text":
            guard let text = arguments["text"] else {
                return .error("Missing required argument: text or credential")
            }
            if CredentialDispatch.fieldClass == .secret {
                return ToolExecutionError(
                    code: "credential_field_not_secure",
                    message: "type_text refused: a secret credential needs a field amoo can check is secure. "
                        + "Use fill_field or set_text with the password field's id."
                ).result
            }
            try await driver.typeText(text)
            // Don't echo the typed text — it may contain passwords, PINs, or
            // other secrets that the test injects into the app.
            return .success("Typed \(text.count) character(s)")

        case "clear_text":
            let count = arguments["character_count"].flatMap(Int.init)
            try await driver.clearText(characterCount: count)
            return .success("Text cleared")

        case "set_text":
            guard let value = arguments["value"] else {
                return .error("Missing required argument: value or credential")
            }
            guard let selector = try preferredSelector(arguments: arguments) else {
                return .error("At least one of id, label, or contains_text is required")
            }
            return try await executeSetText(
                selector: selector,
                value: value,
                driver: driver,
                appID: queryScopeAppID(arguments: arguments, driver: driver),
                pick: ElementPick.parse(arguments),
                timeoutMS: arguments["timeout_ms"].flatMap(Int.init)
            )

        // Navigation
        case "press_back":
            return try await executePressBack(driver: driver)

        case "press_home":
            try await driver.pressHome()
            return .success("Pressed home")

        case "open_url":
            guard let url = arguments["url"] else {
                return .error("Missing required argument: url")
            }
            try await driver.openURL(url)
            return .success("Opened URL: \(url)")

        case "tap_element":
            guard let selector = try preferredSelector(arguments: arguments) else {
                return .error("At least one of id, label, or contains_text is required")
            }
            let appID = queryScopeAppID(arguments: arguments, driver: driver)
            let pick = try ElementPick.parse(arguments)
            let expectation = try TapExpectation.parse(arguments)
            var checks = tapChecks(arguments: arguments)
            if expectation != nil {
                checks.effect = .off
            }
            let request = TapRequest(selector: selector, pick: pick, checks: checks, arguments: arguments, appID: appID)
            let clock = ContinuousClock()
            let began = clock.now
            let prepared: PreparedTap
            do {
                prepared = try await beforeGesture {
                    try await preparedTap(request, driver: driver)
                }
            } catch let error as ToolExecutionError where error.code == "deadline_exceeded" {
                throw request.log.annotating(error, since: began)
            } catch var error as ToolExecutionError {
                // A miss after answering a dialog still says what the answer cost.
                if request.log.precheck >= .milliseconds(1) {
                    var stages = error.extra["stage_ms"]?.objectValue ?? [:]
                    stages["system_dialog_precheck"] = .int(Self.milliseconds(request.log.precheck))
                    error.extra["stage_ms"] = .object(stages)
                }
                throw error
            }
            let resolved = clock.now
            let settled: ElementInfo
            let preflight: TapPreflight
            let foregroundBefore: String?
            switch prepared {
            case let .refused(refusal):
                return request.log.annotatingPrecheck(refusal)
            case let .ready(matched, check, foreground):
                (settled, preflight, foregroundBefore) = (matched, check, foreground)
            }
            let tapPoint = settled.hitPoint ?? settled.frame.map(\.centre)
            var presentBeforeTap: Bool?
            if let expectation {
                presentBeforeTap = await expectationPresentBeforeTap(expectation, driver: driver, appID: appID)
            }
            // The verification query already resolved the element and returned XCTest/UIAutomator's
            // preferred screen-space hit point. Re-sending the selector makes the companion take and
            // walk another accessibility snapshot immediately before the gesture, duplicating the
            // most expensive part of this tool. Use that verified coordinate for the same gesture.
            // Fall back to the frame center for older companions that do not provide hit points.
            try Task.checkCancellation()
            var foregroundAfter: String?
            if let point = tapPoint {
                foregroundAfter = try await driver.tapReportingForeground(at: point)
            } else if pick != nil {
                // Re-sending the selector would let the device choose among the duplicates.
                return .error("tap_element failed: the picked element reports no frame or hit point to tap")
            } else {
                try await driver.tapElement(selector, appID: appID)
            }
            let tapped = clock.now
            let outcome = try await tapElementResult(
                TapOutcomeContext(
                    matched: settled,
                    foregroundBefore: foregroundBefore,
                    foregroundAfter: foregroundAfter,
                    hierarchyBefore: preflight.hierarchy,
                    effect: checks.effect,
                    appID: appID,
                    hittabilityChecked: preflight.hittabilityChecked,
                    dismissedBlock: preflight.dismissedBlock,
                    expectation: expectation,
                    expectationPresentBeforeTap: presentBeforeTap,
                    arguments: arguments
                ),
                driver: driver
            )
            return request.log.annotatingPrecheck(Self.addingStages(outcome, [
                "resolve": began.duration(to: resolved),
                "gesture": resolved.duration(to: tapped),
                "checks": tapped.duration(to: clock.now)
            ]))

        // Queries
        case "find_elements":
            return try await executeFindElements(arguments: arguments, driver: driver)

        case "get_view_hierarchy":
            let hierarchy = try await driver.getViewHierarchy(
                appID: queryScopeAppID(arguments: arguments, driver: driver)
            )
            // Full tree by default: the tool's own schema/description promise "the full UI view
            // hierarchy tree", and existing callers (including the E2E suite) read node content
            // out of it with no format argument. `format=summary` is an opt-in for a caller that
            // only needs node/interactable counts and wants to skip the token cost of the full tree.
            if arguments["format"]?.lowercased() == "summary" {
                let summary = hierarchySummary(hierarchy)
                let root = hierarchy.id.isEmpty ? "(none)" : hierarchy.id
                return .success(
                    "Hierarchy root=\(root) nodes=\(summary.nodes) interactable=\(summary.interactable)."
                )
            }
            return try renderHierarchy(hierarchy, arguments: arguments)

        case "get_screen_context":
            let observation = try await driver.observeScreen()
            let context = observation.context
            return .success(
                context.summary,
                structuredContent: .object([
                    "screen_summary": .string(context.summary),
                    "element_count": .int(observation.elements.count),
                    "semantic_readiness": .string(observation.hierarchy.children.isEmpty ? "empty" : "queryable"),
                    "screen_token": .string(observation.token)
                ])
            )

        case "take_screenshot":
            return try await executeTakeScreenshot(driver: driver, arguments: arguments)

        case "record_video":
            return try await executeRecordVideo(driver: driver, arguments: arguments)

        case "start_recording":
            return try await executeStartRecording(driver: driver, arguments: arguments)

        case "stop_recording":
            return try await executeStopRecording(arguments: arguments)

        case "is_keyboard_visible":
            let visible = try await driver.isKeyboardVisible()
            return .success(visible ? "true" : "false")

        case "current_app":
            let current = try await driver.currentApp()
            let target = current.targetBundleID.isEmpty ? "(unbound)" : current.targetBundleID
            let frontmost = current.bundleID.isEmpty ? "(unknown)" : current.bundleID
            var fields: [String: Value] = [
                "bundle_id": .string(current.bundleID), "target_bundle_id": .string(current.targetBundleID)
            ]
            var text = "frontmost=\(frontmost) target=\(target)"
            if let dialog = await blockingSystemDialog(frontmost: current.bundleID, driver: driver) {
                fields["blocking_dialog"] = dialog.value
                text += "\n\(dialog.sentence)."
            }
            return .success(text, structuredContent: .object(fields))

        case "set_target_app":
            let bundleID = arguments["bundle_id"]
            try await driver.setTargetApp(bundleID: bundleID)
            return .success(
                bundleID?.isEmpty == false
                    ? "Target app set to \(bundleID ?? "")"
                    : "Target app unbound; following the frontmost app"
            )

        // Configuration
        case "set_permission":
            guard let appID = arguments["app_id"],
                  let permission = arguments["permission"]
            else {
                return .error("Missing required arguments: app_id, permission")
            }
            let grantedRaw = arguments["granted"]?.lowercased() ?? "true"
            let granted: Bool
            switch grantedRaw {
            case "true", "1", "yes", "grant": granted = true
            case "false", "0", "no", "revoke": granted = false
            default:
                return .error("Invalid value for granted: '\(grantedRaw)'. Use true or false.")
            }
            try await driver.setPermission(PermissionChange(appID: appID, permission: permission, granted: granted))
            return .success("\(granted ? "Granted" : "Revoked") \(permission) for \(appID)")

        case "set_location":
            guard let lat = arguments["latitude"].flatMap(Double.init),
                  let lon = arguments["longitude"].flatMap(Double.init)
            else {
                return .error("Missing required arguments: latitude, longitude (numbers)")
            }
            try await driver.setLocation(latitude: lat, longitude: lon)
            return .success("Location set to (\(lat), \(lon))")

        case "clear_location":
            try await driver.clearLocation()
            return .success("Location cleared")

        case "set_appearance":
            guard let mode = arguments["appearance"] else {
                return .error("Missing required argument: appearance (light|dark)")
            }
            guard ["dark", "light"].contains(mode) else {
                throw ToolExecutionError(code: "invalid_argument", message: "appearance must be light or dark")
            }
            let appearance: Appearance = mode == "dark" ? .dark : .light
            try await driver.setAppearance(appearance)
            return .success("Appearance set to \(mode)")

        case "press_key":
            return try await executePressKey(arguments: arguments, driver: driver)

        case "set_orientation":
            let accepted = DeviceOrientation.allCases.map(\.rawValue).joined(separator: ", ")
            guard let value = arguments["orientation"] else {
                return .error("Missing required argument: orientation (\(accepted))")
            }
            guard let orientation = DeviceOrientation(rawValue: value) else {
                throw ToolExecutionError(code: "invalid_argument", message: "orientation must be one of: \(accepted)")
            }
            let reported = try await driver.setOrientation(orientation)
            guard reported == orientation else {
                return .error("Requested \(value) but the device reports \(reported.rawValue)")
            }
            return .success("Orientation set to \(reported.rawValue)")

        case "set_posture", "set_display_preset":
            return try await executeAdaptiveDevice(tool: toolName, arguments: arguments, driver: driver)

        // Audit tools
        case "assert_accessibility_journey":
            return try await executeAccessibilityJourney(driver: driver, arguments: arguments)

        case "check_accessibility":
            return try await executeAccessibilityCheck(driver: driver, arguments: arguments)

        case "audit_accessibility_native", "test_voiceover", "test_talkback", "assert_talkback_speech":
            return try await executeAccessibilityInspection(driver: driver, arguments: arguments, toolName: toolName)

        case "audit_app":
            return try await executeAudit(driver: driver, arguments: arguments, rulePacks: RulePacks.all)

        case "audit_accessibility":
            return try await executeAudit(
                driver: driver,
                arguments: arguments,
                rulePacks: RulePacks.accessibility
            )

        case "audit_security":
            return try await executeAudit(driver: driver, arguments: arguments, rulePacks: RulePacks.security)

        // Assistant-facing tools
        case "describe_screen":
            return try await executeDescribeScreen(driver: driver)

        case "suggest_test_actions":
            return try await executeSuggestActions(driver: driver)

        case "analyze_ai_testability":
            return try await executeAnalyzeAITestability(driver: driver)

        case "highlight_a11y_issues":
            return try await executeHighlightA11yIssues(driver: driver)

        case "find_element_by_description":
            guard let description = arguments["description"] else {
                return .error("Missing required argument: description")
            }
            return try await executeFindByDescription(description, driver: driver)

        // Device discovery / app inventory
        case "list_devices":
            return try await executeListDevices(arguments: arguments)

        case "list_apps":
            let apps = try await driver.listApps()
            return try formatListApps(apps, arguments: arguments)

        // Session management
        case "start_session":
            return try await executeStartSession(arguments: arguments)

        case "end_session":
            return try await executeEndSession(arguments: arguments)

        case "list_sessions":
            return try await executeListSessions(arguments: arguments)

        case "get_session_report":
            return try await executeGetSessionReport(arguments: arguments)

        case "compile_session_to_plan":
            return try await executeCompileSessionToPlan(arguments: arguments)

        case "companion_warm":
            return try await executeCompanionWarm(arguments: arguments)

        case "session_startup_status":
            return await .success(StartupProgressStore.shared.summaries())

        case "companion_status":
            return try await executeCompanionStatus(arguments: arguments)

        case "reset_companion":
            return try await executeResetCompanion(arguments: arguments)

        case "webview_eval":
            return await executeWebViewEval(arguments: arguments)

        case "webview_dom":
            return await executeWebViewDom(arguments: arguments)

        // Intent-level tools
        case "navigate_to":
            guard let description = arguments["description"] else {
                return .error("Missing required argument: description")
            }
            let timeout = arguments["timeout_ms"].flatMap(Int.init) ?? 3000
            return try await executeNavigateTo(description: description, timeoutMS: timeout, driver: driver)

        case "fill_field":
            guard let value = arguments["value"] else {
                return .error("Missing required argument: value or credential")
            }
            guard let selector = try preferredSelector(arguments: arguments, includeDescription: true) else {
                return .error("At least one of id, label, contains_text, or field_description is required")
            }
            return try await executeSetText(
                selector: selector,
                value: value,
                driver: driver,
                appID: queryScopeAppID(arguments: arguments, driver: driver),
                pick: ElementPick.parse(arguments),
                timeoutMS: arguments["timeout_ms"].flatMap(Int.init)
            )

        case "assert_visible":
            // Selector first, `description` as the fuzzy fallback — see `ElementAssertionKind`.
            if let selector = try preferredSelector(arguments: arguments, includeDescription: false) {
                return try await executeElementAssertion(
                    kind: .visible,
                    selector: selector,
                    arguments: arguments,
                    driver: driver
                )
            }
            guard let description = arguments["description"] else {
                return .error("An element selector is required: id, label, contains_text, or description")
            }
            let timeout = arguments["timeout_ms"].flatMap(Int.init) ?? 5000
            return try await executeAssertVisible(
                description: description,
                timeoutMS: timeout,
                driver: driver
            )

        case "assert_enabled":
            guard let selector = try preferredSelector(arguments: arguments, includeDescription: true) else {
                return .error("An element selector is required")
            }
            let disabled = arguments["expected"]?.lowercased() == "false"
            var assertion = arguments
            // The state is in `kind`; `expected` would read as a value comparison in the failure.
            assertion["expected"] = nil
            return try await executeElementAssertion(
                kind: disabled ? .disabled : .enabled,
                selector: selector,
                arguments: assertion,
                driver: driver
            )

        case "assert_absent":
            guard let selector = try preferredSelector(arguments: arguments, includeDescription: true) else {
                return .error("An element selector is required")
            }
            return try await executeElementAssertion(
                kind: .absent,
                selector: selector,
                arguments: arguments,
                driver: driver
            )

        case "assert_value":
            guard let selector = try preferredSelector(arguments: arguments, includeDescription: true) else {
                return .error("An element selector is required")
            }
            guard arguments["expected"] != nil || arguments["contains"] != nil else {
                return .error("One of expected or contains is required")
            }
            return try await executeElementAssertion(
                kind: .value,
                selector: selector,
                arguments: arguments,
                driver: driver
            )

        case "assert_checked", "assert_state_description":
            return try await executeStateAssertion(tool: toolName, arguments: arguments, driver: driver)

        case "assert_selected":
            return try await executeAssertSelected(arguments: arguments, driver: driver)

        case "assert_selected_count":
            return try await executeAssertSelectedCount(arguments: arguments, driver: driver)

        case "assert_screen_changed":
            guard let baseline = arguments["from_token"] else {
                return .error("Missing required argument: from_token")
            }
            return await executeAssertScreenChanged(
                baseline: baseline,
                timeoutMS: arguments["timeout_ms"].flatMap(Int.init) ?? 3000,
                driver: driver
            )

        default:
            return .error("Unknown tool: \(toolName)")
        }
    }

    // swiftlint:enable cyclomatic_complexity function_body_length
}
