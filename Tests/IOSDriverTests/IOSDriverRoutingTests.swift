import AmooCore
import CompanionProtocol
@testable import IOSDriver
import XCTest

/// Which app a driver call is scoped to, and what it refuses before the companion hears of it.
final class IOSDriverRoutingTests: XCTestCase {
    private let selector = ElementSelector(id: "save")
    private let element = ElementInfo(id: "save", label: "Save")

    /// An app named in the call wins over the launched one; an empty name means none was given.
    func testANamedAppWinsOverTheLaunchedOne() async throws {
        let companion = RecordingCompanionClient()
        let driver = simulatorDriver(companion)
        try await driver.launchApp(appID: "com.example.launched")

        for appID in ["com.example.named", "", nil] {
            try await driver.tapElement(selector, appID: appID)
            _ = try await driver.findElements(selector, appID: appID)
            _ = try await driver.getViewHierarchy(appID: appID)
            let verdict = try await driver.hitTest(element, appID: appID)
            XCTAssertEqual(verdict, .notHittable)
        }

        let calls = await companion.calls
        XCTAssertEqual(calls, ["named", "launched", "launched"].flatMap { app in
            [
                "tapElement save in com.example.\(app)", "findElements save in com.example.\(app)",
                "getViewHierarchy in com.example.\(app)", "hitTest save in com.example.\(app)"
            ]
        })
    }

    func testGesturesAndKeysReachTheCompanionUnchanged() async throws {
        let companion = RecordingCompanionClient()
        let driver = simulatorDriver(companion)

        try await driver.drag(
            from: Point(x: 1, y: 2),
            to: Point(x: 3, y: 4),
            duration: Duration(milliseconds: 500),
            holdDuration: Duration(milliseconds: 700)
        )
        try await driver.pinch(
            center: Point(x: 5, y: 6),
            scale: 2,
            velocity: 1.5,
            bounds: Rect(x: 0, y: 0, width: 80, height: 90)
        )
        try await driver.pressKey(.character("a"), modifiers: [.shift, .command])
        try await driver.setTargetApp(bundleID: "com.example.app")
        let orientation = try await driver.setOrientation(.landscapeLeft)

        XCTAssertEqual(orientation, .landscapeLeft)
        let calls = await companion.calls
        XCTAssertEqual(calls, [
            "drag 1.0>3.0 500ms hold 700ms", "pinch 5.0 x2.0 v1.5 in 80.0", "pressKey command+shift+a",
            "setTargetApp com.example.app", "setOrientation \(DeviceOrientation.landscapeLeft.rawValue)"
        ])
    }

    /// Points and pixels differ on a Retina screen, and element frames are already in points.
    func testGeometryKeepsPointsAndPixelsApart() async throws {
        let driver = simulatorDriver(RecordingCompanionClient())

        let screen = try await driver.screenGeometry()
        let elements = try await driver.elementGeometry()

        XCTAssertEqual(
            screen,
            ScreenSize(widthPoints: 100, heightPoints: 200, widthPixels: 300, heightPixels: 600, scale: 3)
        )
        XCTAssertEqual(elements, ElementGeometry(unit: "points", framesPerUnit: 1))
    }

    func testCurrentAppReportsTheFrontmostAndTheBoundApp() async throws {
        let info = CurrentAppInfo(bundleID: "com.example.front", targetBundleID: "com.example.bound")

        let app = try await simulatorDriver(RecordingCompanionClient(app: info)).currentApp()

        XCTAssertEqual(app, CurrentApp(bundleID: "com.example.front", targetBundleID: "com.example.bound"))
    }

    func testAppStateNamesEachStateTheCompanionReports() async throws {
        let companion = MockCompanionClient()
        let driver = IOSDriver(companion: companion, simctl: MockSimctlRunner())
        for (reported, expected) in [
            ("running", AppState.running), ("suspended", .suspended), ("notRunning", .notRunning), ("odd", .unknown)
        ] {
            await companion.setAppStateResult(reported)

            let state = try await driver.appState(appID: "com.example.app")

            XCTAssertEqual(state, expected, reported)
        }
    }

    func testDisplaySettingsGoThroughTheDriverToTheSimulator() async throws {
        let driver = simulatorDriver(RecordingCompanionClient())

        let changed = try await driver.setDisplaySetting(.appearance, to: "dark")
        let read = try await driver.displaySetting(.appearance)

        XCTAssertEqual([changed, read], ["dark", "dark"])
    }

    /// A description that matches no field is an error here: typing would land in whatever has focus.
    func testSetTextFailsWhenNoFieldMatchesTheDescription() async throws {
        let companion = RecordingCompanionClient()
        do {
            try await simulatorDriver(companion).setText(ElementSelector(description: "Email"), text: "a")
            XCTFail("No field matches")
        } catch let AmooError.commandFailed(_, output) {
            XCTAssertEqual(output, "No text field matched description: Email")
        }
        let calls = await companion.calls
        XCTAssertEqual(calls.count, 3, "the id, label and text are each looked up: \(calls)")
    }

    // MARK: - Accessibility

    func testInspectionsReachTheCompanionForTheNamedApp() async throws {
        let companion = RecordingCompanionClient()
        let driver = simulatorDriver(companion)
        let journey = AccessibilityJourney(id: "checkout", steps: [
            AccessibilityJourneyStep(
                id: "next",
                kind: .element,
                element: AccessibilityElementExpectation(id: "save", name: "Save")
            )
        ])

        _ = try await driver.inspectVoiceOver(
            appID: "com.example.app",
            phases: [VoiceOverPhase(steps: 2, direction: "forward")]
        )
        _ = try await driver.inspectAccessibility(
            appID: "com.example.app",
            operation: "voiceOver",
            categories: [],
            steps: 1,
            direction: "forward"
        )
        _ = try await driver.inspectAccessibilityJourney(appID: "com.example.app", journey: journey)

        let calls = await companion.calls
        XCTAssertEqual(calls, [
            "inspectVoiceOver com.example.app phases 1", "inspectAccessibility com.example.app voiceOver 1 forward",
            "inspectAccessibilityJourney com.example.app checkout"
        ])
    }

    /// An invalid request is refused on the host, before VoiceOver is switched on for nothing.
    func testInvalidInspectionsNeverReachTheCompanion() async {
        let companion = RecordingCompanionClient()
        let driver = simulatorDriver(companion)
        let requests: [@Sendable () async throws -> AccessibilityInspection] = [
            { try await driver.inspectVoiceOver(appID: "com.example.app", phases: []) },
            {
                try await driver.inspectAccessibility(
                    appID: "com.example.app",
                    operation: "unknown",
                    categories: [],
                    steps: 1,
                    direction: "forward"
                )
            },
            {
                try await driver.inspectAccessibilityJourney(
                    appID: "com.example.app",
                    journey: AccessibilityJourney(id: "empty", steps: [])
                )
            }
        ]
        for request in requests {
            do {
                _ = try await request()
                XCTFail("The request is invalid")
            } catch {}
        }
        let calls = await companion.calls
        XCTAssertEqual(calls, [])
    }

    func testConnectivityTellsAnAnsweringCompanionFromAFailingOne() async {
        let healthy = await simulatorDriver(RecordingCompanionClient()).connectivityHealth()
        let broken = await simulatorDriver(
            RecordingCompanionClient(failure: AmooError.commandFailed(command: "rpc", output: "refused"))
        ).connectivityHealth()

        XCTAssertEqual(healthy.companionRPC.status, "responded")
        XCTAssertEqual(broken.companionRPC.status, "failed")
        XCTAssertEqual(healthy.deviceTransport.status, "unavailable")
    }

    private func simulatorDriver(_ companion: any CompanionClient) -> IOSDriver {
        IOSDriver(companion: companion, simctl: MockSimctlRunner(), deviceID: "SIM-1")
    }
}
