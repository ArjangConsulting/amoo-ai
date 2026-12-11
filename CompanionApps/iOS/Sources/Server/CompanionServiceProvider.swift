import CryptoKit
import Foundation
import GRPCCore
import SwiftProtobuf
import TestCommons
import XCTest

// swiftformat:disable wrapMultilineStatementBraces

/// gRPC service provider implementing the CompanionService proto contract.
/// Routes each RPC to the appropriate handler via XCUITestBridge.
///
/// Uses grpc-swift v2 async APIs. All handler calls are async because
/// XCUITestBridge is @MainActor and requires main thread dispatch.
actor CompanionServiceProvider: Amoo_CompanionService.SimpleServiceProtocol {
    func inspectAccessibility(
        request: Amoo_AccessibilityInspectionRequest, context: ServerContext
    ) async throws -> Amoo_AccessibilityInspectionResponse {
        #if os(macOS)
        _ = (request, context)
        throw RPCError(code: .unimplemented, message: "Native accessibility inspection is iOS-only")
        #else
        await NativeAccessibilityInspector.inspect(request, isCancelled: { context.cancellation.isCancelled })
        #endif
    }

    private let touch: TouchHandler
    private let gesture: GestureHandler
    private let text: TextHandler
    private let accessibility: AccessibilityHandler
    private var sessionID: String?

    init(
        touch: TouchHandler,
        gesture: GestureHandler,
        text: TextHandler,
        accessibility: AccessibilityHandler
    ) {
        self.touch = touch
        self.gesture = gesture
        self.text = text
        self.accessibility = accessibility
    }

    // MARK: - Session

    func startSession(
        request: Amoo_StartSessionRequest,
        context _: ServerContext
    ) async throws -> Amoo_StartSessionResponse {
        let id = request.requestedSessionID.isEmpty ? UUID().uuidString : request.requestedSessionID
        sessionID = id

        var response = Amoo_StartSessionResponse()
        response.sessionID = id
        return response
    }

    func getCapabilities(
        request _: Amoo_CapabilitiesRequest,
        context _: ServerContext
    ) async throws -> Amoo_CapabilitiesResponse {
        let capabilities: [(String, Amoo_CapabilityTier)] = [
            ("protocol.amoo.v1", .required),
            ("action.tap", .required),
            ("action.doubleTap", .required),
            ("action.longPress", .required),
            ("action.swipe", .required),
            ("action.scroll", .required),
            ("action.swipeInDirection", .required),
            ("action.drag", .optional),
            ("action.pinch", .optional),
            ("action.typeText", .required),
            ("action.clearText", .required),
            ("action.setText", .required),
            ("action.pressBack", .required),
            ("query.findElements", .required),
            ("query.getViewHierarchy", .required),
            ("query.waitForElement.absent", .optional),
            ("query.isKeyboardVisible", .required),
            ("query.currentApp", .required),
            ("query.screenInfo", .required),
            ("action.setTargetApp", .required),
            ("action.setOrientation", .optional),
            ("action.pressKey", .optional),
            ("capture.screenshot", .required),
            ("ai.screenContext", .optional)
        ]

        var response = Amoo_CapabilitiesResponse()
        response.capabilities = capabilities.map { key, tier in
            var cap = Amoo_CapabilityDescriptor()
            cap.key = key
            cap.tier = tier
            cap.supported = true
            return cap
        }
        #if os(macOS)
        // A Mac has no second finger, rotation, or VoiceOver bridge to drive from XCUITest.
        for index in response.capabilities.indices
            where ["action.pinch", "action.setOrientation"].contains(response.capabilities[index].key) {
            response.capabilities[index].supported = false
            response.capabilities[index].reasonIfUnsupported = "Not available on macOS"
        }
        return response
        #else
        var audit = Amoo_CapabilityDescriptor()
        audit.key = "accessibility.nativeAudit"
        audit.tier = .optional
        audit.supported = true
        response.capabilities.append(audit)
        var speech = Amoo_CapabilityDescriptor()
        speech.key = "accessibility.voiceOverTraversal"
        speech.tier = .optional
        speech.reasonIfUnsupported = "Requires an Xcode 27+ companion build and iOS 27 public VoiceOver service"
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            speech.supported = true
            speech.reasonIfUnsupported = ""
        }
        #endif
        response.capabilities.append(speech)
        var phases = speech
        phases.key = "accessibility.voiceOverPhases"
        response.capabilities.append(phases)
        var recovery = speech
        recovery.key = "accessibility.voiceOverRecovery"
        if recovery.supported, (try? NativeAccessibilityInspector.recoveryJournal) == nil {
            recovery.supported = false
            recovery.reasonIfUnsupported = "Shared app-group recovery storage is unavailable; check signing entitlements."
        }
        response.capabilities.append(recovery)
        var journey = recovery
        journey.key = "accessibility.authoredJourney.v1"
        response.capabilities.append(journey)
        return response
        #endif
    }

    func endSession(
        request _: Amoo_EndSessionRequest,
        context _: ServerContext
    ) async throws -> Amoo_EndSessionResponse {
        sessionID = nil
        var response = Amoo_EndSessionResponse()
        response.ended = true
        return response
    }

    // MARK: - Touch

    func tap(
        request: Amoo_TapRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        await touch.tap(x: request.point.x, y: request.point.y)
        return successResponse()
    }

    func doubleTap(
        request: Amoo_TapRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        await touch.doubleTap(x: request.point.x, y: request.point.y)
        return successResponse()
    }

    func longPress(
        request: Amoo_LongPressRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        await touch.longPress(x: request.point.x, y: request.point.y, durationMs: Int(request.duration.milliseconds))
        return successResponse()
    }

    func tapElement(
        request: Amoo_TapElementRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        let id = request.selector.id.isEmpty ? nil : request.selector.id
        let label = request.selector.label.isEmpty ? nil : request.selector.label
        let containsText = request.selector.containsText.isEmpty ? nil : request.selector.containsText
        let bundleID = request.appID.isEmpty ? nil : request.appID
        let tapped = await touch.tapElement(
            id: id,
            label: label,
            containsText: containsText,
            bundleID: bundleID,
            candidateBundleIDs: request.candidateBundleIds
        )
        return tapped ? successResponse() : failResponse("Element not found or not hittable")
    }

    func hitTest(
        request: Amoo_HitTestRequest,
        context _: ServerContext
    ) async throws -> Amoo_HitTestResponse {
        let frame = request.hasFrame
            ? CGRect(x: request.frame.x, y: request.frame.y, width: request.frame.width, height: request.frame.height)
            : nil
        let outcome = await touch.hitTest(
            id: request.id,
            label: request.label,
            frame: frame,
            bundleID: request.appID.isEmpty ? nil : request.appID,
            candidateBundleIDs: request.candidateBundleIds
        )
        var response = Amoo_HitTestResponse()
        response.verdict = switch outcome {
        case .hittable: .hittable
        case .notHittable: .notHittable
        case .unresolved: .unresolved
        }
        return response
    }

    // MARK: - Gestures

    func swipe(
        request: Amoo_SwipeRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        await gesture.swipe(
            fromX: request.from.x, fromY: request.from.y,
            toX: request.to.x, toY: request.to.y,
            durationMs: Int(request.duration.milliseconds)
        )
        return successResponse()
    }

    func swipeInDirection(
        request: Amoo_SwipeDirectionRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        let direction: ScrollDirection = switch request.direction {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        default: .down
        }
        let id = request.selector.id.isEmpty ? nil : request.selector.id
        let label = request.selector.label.isEmpty ? nil : request.selector.label
        let containsText = request.selector.containsText.isEmpty ? nil : request.selector.containsText
        // The host sends 0 for what the step left out; neither given keeps XCUITest's own swipe.
        let travel: SwipeTravel? = request.distance <= 0 && request.durationMs <= 0 ? nil : SwipeTravel(
            distance: request.distance > 0 ? CGFloat(request.distance) : 300,
            milliseconds: request.durationMs > 0 ? Int(request.durationMs) : 400
        )
        let swiped = await gesture.swipeInDirection(
            direction: direction,
            id: id,
            label: label,
            containsText: containsText,
            travel: travel
        )
        return swiped ? successResponse() : failResponse("Element not found for swipe")
    }

    func scroll(
        request: Amoo_ScrollRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        let direction: ScrollDirection = switch request.direction {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        default: .down
        }
        await gesture.scroll(direction: direction, distance: Double(request.distance))
        return successResponse()
    }

    func scrollToElement(
        request: Amoo_ScrollToElementRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        let direction: ScrollDirection = switch request.direction {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        default: .down
        }
        let id = request.selector.id.isEmpty ? nil : request.selector.id
        let label = request.selector.label.isEmpty ? nil : request.selector.label
        let maxScrolls = Int(request.maxScrolls)

        for _ in 0 ..< maxScrolls {
            let elements = await accessibility.findElements(id: id, label: label, containsText: nil)
            if !elements.isEmpty {
                return successResponse()
            }
            await gesture.scroll(direction: direction, distance: 300)
        }
        return failResponse("Element not found after \(maxScrolls) scrolls")
    }

    func pinch(
        request: Amoo_PinchRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        let bounds = request.hasBounds
            ? CGRect(
                x: request.bounds.x,
                y: request.bounds.y,
                width: request.bounds.width,
                height: request.bounds.height
            )
            : nil
        let failure = await gesture.pinch(
            x: request.center.x,
            y: request.center.y,
            scale: Double(request.scale),
            velocity: Double(request.velocity),
            bounds: bounds
        )
        if let failure {
            return failResponse(failure)
        }
        return successResponse()
    }

    func drag(
        request: Amoo_DragRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        // `hold_duration` is a message field, so an explicit zero (caller wants no dwell)
        // is distinguishable from an omitted field (caller has no opinion).
        let holdMs = request.hasHoldDuration
            ? Int(request.holdDuration.milliseconds)
            : Self.defaultDragHoldMilliseconds
        await gesture.drag(
            fromX: request.from.x, fromY: request.from.y,
            toX: request.to.x, toY: request.to.y,
            durationMs: Int(request.duration.milliseconds),
            holdMs: holdMs
        )
        return successResponse()
    }

    /// Hold applied at the drag origin when the caller doesn't specify one. Matches the
    /// iOS long-press threshold, so an unqualified drag picks the target up rather than
    /// degrading into a swipe.
    private static let defaultDragHoldMilliseconds = 500

    // MARK: - Text

    func typeText(
        request: Amoo_TypeTextRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        await text.typeText(request.text)
        return successResponse()
    }

    func pressKey(
        request: Amoo_PressKeyRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        let pressed = await text.pressKey(request.key, modifiers: request.modifiers)
        return pressed ? successResponse() : failResponse("Unknown key or modifier: \(request.key)")
    }

    func clearText(
        request: Amoo_ClearTextRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        let count = request.characterCount > 0 ? Int(request.characterCount) : nil
        await text.clearText(characterCount: count)
        return successResponse()
    }

    func setText(
        request: Amoo_SetTextRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        let selector = request.selector
        let outcome = await text.setText(
            id: selector.id.nonEmpty,
            label: selector.label.nonEmpty,
            containsText: selector.containsText.nonEmpty,
            text: request.text,
            bundleID: request.appID.nonEmpty,
            candidateBundleIDs: request.candidateBundleIds
        )
        switch outcome {
        case .set: return successResponse()
        case .fieldNotFound: return failResponse("text field not found")
        case .valueNotAccepted:
            return failResponse(
                "text field was focused and typed into, but did not read back the requested text; "
                    + "read its value before retrying so partial text is not appended to"
            )
        }
    }

    // MARK: - Navigation

    func pressBack(
        request _: Amoo_Empty,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        let tapped = await touch.tapBackButton()
        return tapped ? successResponse() : failResponse("Back button not found")
    }

    func pressHome(
        request _: Amoo_Empty,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        #if os(macOS)
        return failResponse("press_home is not available on macOS")
        #else
        await MainActor.run { XCUIDevice.shared.press(.home) }
        return successResponse()
        #endif
    }

    // MARK: - Orientation

    func setOrientation(
        request: Amoo_SetOrientationRequest,
        context _: ServerContext
    ) async throws -> Amoo_OrientationResponse {
        #if os(macOS)
        _ = request
        throw RPCError(code: .unimplemented, message: "set_orientation is not available on macOS")
        #else
        let requested: UIDeviceOrientation
        switch request.orientation {
        case .portrait: requested = .portrait
        case .portraitUpsideDown: requested = .portraitUpsideDown
        case .landscapeLeft: requested = .landscapeLeft
        case .landscapeRight: requested = .landscapeRight
        case .unspecified, .UNRECOGNIZED:
            throw RPCError(code: .invalidArgument, message: "orientation is unspecified")
        }
        let reported = await MainActor.run {
            XCUIDevice.shared.orientation = requested
            return XCUIDevice.shared.orientation
        }
        await Self.waitForStableScreen()
        // `XCUIDevice.orientation` echoes the request, but on a multi-display device (iPhone Duo)
        // the large display can stay landscape whatever is requested. Report what the display the
        // app renders on actually shows, so a rotation that did nothing is reported as such.
        let points = await accessibility.screenInfo().points
        let screenIsLandscape = points.width > points.height
        let reportedIsLandscape = reported == .landscapeLeft || reported == .landscapeRight
        let effective: UIDeviceOrientation = if screenIsLandscape == reportedIsLandscape {
            reported
        } else if screenIsLandscape {
            .landscapeLeft
        } else {
            .portrait
        }
        var response = Amoo_OrientationResponse()
        response.orientation = switch effective {
        case .portrait: .portrait
        case .portraitUpsideDown: .portraitUpsideDown
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        default: .unspecified
        }
        return response
        #endif
    }

    /// Returns once two consecutive frames match, or after `timeout`.
    ///
    /// XCUIDevice's own idle wait can finish while a rotation is still animating — a 180° turn
    /// between the landscapes was captured mid-spin — so the next screenshot or coordinate read
    /// saw a tilted screen. Comparing frames waits out any animation without guessing a duration.
    private static func waitForStableScreen(timeout: Duration = .seconds(2)) async {
        let deadline = ContinuousClock.now + timeout
        var previous = await MainActor.run { XCUIScreen.main.screenshot().pngRepresentation }
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
            let current = await MainActor.run { XCUIScreen.main.screenshot().pngRepresentation }
            if current == previous {
                return
            }
            previous = current
        }
    }

    // MARK: - Accessibility

    func getViewHierarchy(
        request: Amoo_ViewHierarchyRequest,
        context _: ServerContext
    ) async throws -> Amoo_ViewHierarchyResponse {
        let root = await hierarchyRoot(request)
        var response = Amoo_ViewHierarchyResponse()
        response.root = root
        response.digest = Self.digest(of: root)
        return response
    }

    private func hierarchyRoot(_ request: Amoo_ViewHierarchyRequest) async -> Amoo_ViewNode {
        let bundleID = request.appID.isEmpty ? nil : request.appID
        let candidates = request.candidateBundleIds
        return await accessibility.getViewHierarchy(bundleID: bundleID, candidateBundleIDs: candidates).toProto()
    }

    /// SHA-256 of the deterministically serialized tree, so equal hierarchies always hash equal.
    private static func digest(of root: Amoo_ViewNode) -> String {
        var options = BinaryEncodingOptions()
        options.useDeterministicOrdering = true
        guard let bytes: Data = try? root.serializedBytes(options: options) else { return "" }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func findElements(
        request: Amoo_FindElementsRequest,
        context _: ServerContext
    ) async throws -> Amoo_FindElementsResponse {
        let id = request.selector.id.isEmpty ? nil : request.selector.id
        let label = request.selector.label.isEmpty ? nil : request.selector.label
        let containsText = request.selector.containsText.isEmpty ? nil : request.selector.containsText
        let bundleID = request.appID.isEmpty ? nil : request.appID

        let elements = await accessibility.findElements(
            id: id,
            label: label,
            containsText: containsText,
            bundleID: bundleID,
            candidateBundleIDs: request.candidateBundleIds,
            labeledOnly: request.selector.labeledOnly
        )
        var response = Amoo_FindElementsResponse()
        response.elements = elements.map { $0.toProto() }
        return response
    }

    func waitForElement(
        request: Amoo_WaitForElementRequest,
        context _: ServerContext
    ) async throws -> Amoo_WaitForElementResponse {
        let id = request.selector.id.isEmpty ? nil : request.selector.id
        let label = request.selector.label.isEmpty ? nil : request.selector.label
        let containsText = request.selector.containsText.isEmpty ? nil : request.selector.containsText
        let timeout = Duration.milliseconds(max(0, Int(request.timeout.milliseconds)))
        let bundleID = request.appID.isEmpty ? nil : request.appID
        let candidateBundleIDs = request.candidateBundleIds
        let present = request.condition != .absent

        // `waitUntil` observes once even for a zero timeout and measures its deadline on a
        // monotonic clock; the poll interval only bounds how late an arrival is noticed, since
        // each observation already costs a whole accessibility snapshot.
        var response = Amoo_WaitForElementResponse()
        do {
            _ = try await waitUntil(
                timeout: timeout,
                pollInterval: Self.waitPollInterval,
                operation: { [accessibility] in
                    await accessibility.findElements(
                        id: id,
                        label: label,
                        containsText: containsText,
                        bundleID: bundleID,
                        candidateBundleIDs: candidateBundleIDs
                    ).isEmpty == false
                },
                matching: { $0 == present }
            )
            response.found = true
        } catch is ObservationTimeout<Bool> {
            response.found = false
        }
        return response
    }

    private static let waitPollInterval = Duration.milliseconds(50)

    func isKeyboardVisible(
        request _: Amoo_Empty,
        context _: ServerContext
    ) async throws -> Amoo_KeyboardVisibleResponse {
        var response = Amoo_KeyboardVisibleResponse()
        response.visible = await accessibility.isKeyboardVisible()
        return response
    }

    // MARK: - Target app

    /// Which app a gesture would land in right now, without the caller paying for a screenshot
    /// to work it out.
    func getCurrentApp(
        request _: Amoo_Empty,
        context _: ServerContext
    ) async throws -> Amoo_CurrentAppResponse {
        var response = Amoo_CurrentAppResponse()
        response.bundleID = await accessibility.currentAppBundleID() ?? ""
        response.targetBundleID = await accessibility.targetAppBundleID() ?? ""
        return response
    }

    func setTargetApp(
        request: Amoo_SetTargetAppRequest,
        context _: ServerContext
    ) async throws -> Amoo_ActionResponse {
        await accessibility.setTargetApp(
            bundleID: request.bundleID.isEmpty ? nil : request.bundleID
        )
        var response = Amoo_ActionResponse()
        response.success = true
        return response
    }

    func getAppState(
        request: Amoo_GetAppStateRequest,
        context _: ServerContext
    ) async throws -> Amoo_GetAppStateResponse {
        var response = Amoo_GetAppStateResponse()
        response.state = await accessibility.appState(appID: request.appID)
        return response
    }

    // MARK: - AI Context

    func getScreenContext(
        request _: Amoo_ScreenContextRequest,
        context _: ServerContext
    ) async throws -> Amoo_ScreenContextResponse {
        let hierarchy = await accessibility.getViewHierarchy()
        // Labeled only: the summary describes a screen by what its elements are called, and its
        // element count is the baseline `assert_screen_changed` compares against. Neither gains
        // anything from frame-only entries.
        let elements = await accessibility.findElements(id: nil, label: nil, containsText: nil, labeledOnly: true)
        let interactable = elements.filter { $0.isEnabled && $0.isVisible }

        var response = Amoo_ScreenContextResponse()
        response.summary = summarizeScreen(hierarchy: hierarchy, elements: elements, interactable: interactable)
        return response
    }

    func findByDescription(
        request: Amoo_FindByDescriptionRequest,
        context _: ServerContext
    ) async throws -> Amoo_FindElementsResponse {
        let elements = await accessibility.findElements(id: nil, label: nil, containsText: request.description_p)
        var response = Amoo_FindElementsResponse()
        response.elements = elements.map { $0.toProto() }
        return response
    }

    func getInteractableElements(
        request _: Amoo_Empty,
        context _: ServerContext
    ) async throws -> Amoo_InteractableElementsResponse {
        // Unlabeled elements included, deliberately: this feeds the accessibility reports, and
        // an element with neither identifier nor label is the finding they exist to produce.
        // UX-001 (MissingAccessibilityLabelRule) selects on exactly `label.isEmpty && id.isEmpty`,
        // so filtering those out here leaves the rule unable to fire at all, and
        // highlight_a11y_issues with nothing to draw a red box around.
        let elements = await accessibility.findElements(id: nil, label: nil, containsText: nil)
        let interactable = elements.filter { $0.isEnabled && $0.isVisible }

        var response = Amoo_InteractableElementsResponse()
        response.elements = interactable.map { $0.toProto() }
        return response
    }

    // MARK: - Capture

    func takeScreenshot(
        request: Amoo_ScreenshotRequest,
        context _: ServerContext
    ) async throws -> Amoo_ScreenshotResponse {
        let jpeg = request.format == "jpeg" || request.format == "jpg"
        let capture = await accessibility.captureScreen(
            fraction: request.scale,
            pointResolution: request.pointResolution,
            jpegQuality: jpeg ? (request.quality > 0 && request.quality <= 1 ? request.quality : 0.8) : nil
        )
        var response = Amoo_ScreenshotResponse()
        response.data = capture.data
        response.format = capture.format
        response.appliedScale = capture.appliedScale
        response.density = capture.density
        var screen = Amoo_ScreenInfoResponse()
        screen.widthPoints = Double(capture.points.width)
        screen.heightPoints = Double(capture.points.height)
        screen.widthPixels = Double(capture.pixels.width)
        screen.heightPixels = Double(capture.pixels.height)
        screen.scale = capture.density
        response.screen = screen
        return response
    }

    func getScreenInfo(
        request _: Amoo_Empty,
        context _: ServerContext
    ) async throws -> Amoo_ScreenInfoResponse {
        await screenInfoResponse()
    }

    private func screenInfoResponse() async -> Amoo_ScreenInfoResponse {
        let info = await accessibility.screenInfo()
        var response = Amoo_ScreenInfoResponse()
        response.widthPoints = Double(info.points.width)
        response.heightPoints = Double(info.points.height)
        response.widthPixels = Double(info.pixels.width)
        response.heightPixels = Double(info.pixels.height)
        response.scale = info.scale
        return response
    }

    // MARK: - Helpers

    private func successResponse() -> Amoo_ActionResponse {
        var response = Amoo_ActionResponse()
        response.success = true
        return response
    }

    private func failResponse(_ message: String) -> Amoo_ActionResponse {
        var response = Amoo_ActionResponse()
        response.success = false
        response.message = message
        return response
    }

    private func summarizeScreen(
        hierarchy: ViewNodeSnapshot,
        elements: [ElementSnapshot],
        interactable: [ElementSnapshot]
    ) -> String {
        let title = inferredScreenTitle(from: elements, hierarchy: hierarchy)
        let primaryActions = appRelevantInteractables(interactable)
            .prefix(3)
            .compactMap { preferredText(label: $0.label, id: normalizedIdentifier($0.id)) }
        let textHighlights = elements
            .filter { $0.isVisible && $0.type == "staticText" }
            .prefix(4)
            .compactMap { preferredText(label: $0.label, id: nil) }
        let formFields = elements
            .filter { $0.isVisible && $0.type == "textField" }
            .prefix(3)
            .compactMap { preferredText(label: $0.label, id: normalizedIdentifier($0.id)) }

        let parts = [
            title.map { "title=\($0)" },
            !primaryActions.isEmpty ? "primary_actions=\(primaryActions.joined(separator: ", "))" : nil,
            !formFields.isEmpty ? "form_fields=\(formFields.joined(separator: ", "))" : nil,
            !textHighlights.isEmpty ? "visible_text=\(textHighlights.joined(separator: ", "))" : nil,
            "interactable=\(appRelevantInteractables(interactable).count)",
            "visible_elements=\(elements.filter(\.isVisible).count)",
            hierarchy.id.isEmpty ? nil : "root=\(hierarchy.id)"
        ].compactMap(\.self)

        return parts.joined(separator: " | ")
    }

    private func inferredScreenTitle(from elements: [ElementSnapshot], hierarchy: ViewNodeSnapshot) -> String? {
        if let navigationTitle = hierarchy.children.first(where: {
            $0.type == "navigationBar" && !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })?.label, !navigationTitle.isEmpty {
            return navigationTitle
        }

        if let firstTitle = elements.first(where: {
            $0.isVisible && $0.type == "staticText" && !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })?.label, !firstTitle.isEmpty {
            return firstTitle
        }

        if !hierarchy.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return hierarchy.label
        }

        return nil
    }

    private func appRelevantInteractables(_ elements: [ElementSnapshot]) -> [ElementSnapshot] {
        elements.filter {
            $0.isVisible && $0.isEnabled && !isLikelySystemElement($0)
        }
    }

    private func isLikelySystemElement(_ element: ElementSnapshot) -> Bool {
        let raw = "\(element.id) \(element.label) \(element.value)".lowercased()
        let systemTerms = [
            "wifi", "wi-fi", "battery", "signal", "carrier", "clock", "time", "status bar", "cellular"
        ]
        return systemTerms.contains(where: { raw.contains($0) }) || raw.hasPrefix("status") || raw.contains("system")
    }

    private func preferredText(label: String, id: String?) -> String? {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLabel.isEmpty {
            return trimmedLabel
        }
        guard let id else { return nil }
        return id.isEmpty ? nil : id
    }

    private func normalizedIdentifier(_ id: String) -> String? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lowered = trimmed.lowercased()
        let genericTerms = ["button", "view", "cell", "image", "label", "text"]
        if genericTerms.contains(where: { lowered == $0 || lowered.hasPrefix($0) && lowered.count <= $0.count + 2 }) {
            return nil
        }

        return trimmed
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}

// MARK: - Proto Conversions

extension ElementSnapshot {
    func toProto() -> Amoo_ElementInfo {
        var element = Amoo_ElementInfo()
        element.id = id
        element.label = label
        element.value = value
        element.type = type
        element.isSecureTextEntry = isSecureTextEntry
        element.isEnabled = isEnabled
        element.isVisible = isVisible
        if let isSelected {
            element.isSelected = isSelected
        }
        if let placeholder {
            element.placeholder = placeholder
        }
        // Sent in the semantics attributes, which the host lifts into its element's `toolkitType`.
        if let toolkitType {
            element.semantics.attributes[ElementSemantics.toolkitTypeAttribute] = toolkitType
        }

        var rect = Amoo_Rect()
        rect.x = frame.origin.x
        rect.y = frame.origin.y
        rect.width = frame.size.width
        rect.height = frame.size.height
        element.frame = rect

        var hitPoint = Amoo_Point()
        hitPoint.x = self.hitPoint.x
        hitPoint.y = self.hitPoint.y
        element.hitPoint = hitPoint

        return element
    }
}

extension ViewNodeSnapshot {
    func toProto() -> Amoo_ViewNode {
        var node = Amoo_ViewNode()
        node.id = id
        node.label = label
        node.value = value
        node.isSecureTextEntry = isSecureTextEntry
        node.type = type
        node.isEnabled = isEnabled
        if let isSelected {
            node.isSelected = isSelected
        }
        node.isVisible = isVisible
        if let placeholder {
            node.placeholder = placeholder
        }

        var rect = Amoo_Rect()
        rect.x = frame.origin.x
        rect.y = frame.origin.y
        rect.width = frame.size.width
        rect.height = frame.size.height
        node.frame = rect

        var hitPoint = Amoo_Point()
        hitPoint.x = self.hitPoint.x
        hitPoint.y = self.hitPoint.y
        node.hitPoint = hitPoint

        node.children = children.map { $0.toProto() }
        return node
    }
}

// swiftformat:enable wrapMultilineStatementBraces
