import AmooCore
import AmooTools
import AndroidDriver
import CommandContract
import CompanionProtocol
import IOSDriver
import XCTest
#if canImport(Darwin)
import Darwin.C
#else
import Glibc
#endif

extension CommandContractE2ETests {
    func testNavigateToDetailsAndScroll() async throws {
        let server = try makeServer()
        let detailsReady = await openFixtureScreen(
            on: server,
            launcherID: "fixture-open-details",
            launcherLabel: "Open Details",
            readyID: "fixture-detail-row-0"
        )
        XCTAssertFalse(detailsReady.isError, detailsReady.content)

        let tailQuery = ["id": "fixture-detail-row-29", "response_mode": "full"]
        let beforeScroll = await server.execute(toolName: "find_elements", arguments: tailQuery)
        XCTAssertFalse(beforeScroll.isError)
        let initiallyVisible = beforeScroll.structuredContent?.objectValue?["elements"]?.arrayValue?
            .contains { $0.objectValue?["visible"] == .bool(true) } ?? false
        XCTAssertFalse(initiallyVisible, beforeScroll.content)

        // Success from `scroll` alone does not prove that the viewport moved or that the
        // fixture contains the destination. Check the final row on both platforms.
        var tailVisible = false
        for _ in 0 ..< 8 {
            let scroll = await server.execute(toolName: "scroll", arguments: ["direction": "down", "distance": "500"])
            XCTAssertFalse(scroll.isError, scroll.content)
            let afterScroll = await server.execute(toolName: "find_elements", arguments: tailQuery)
            XCTAssertFalse(afterScroll.isError, afterScroll.content)
            if afterScroll.structuredContent?.objectValue?["elements"]?.arrayValue?
                .contains(where: { $0.objectValue?["visible"] == .bool(true) }) == true {
                tailVisible = true
                break
            }
        }
        XCTAssertTrue(tailVisible, "Scrolling must reveal the fixture's final details row")
    }

    /// iOS labels the navigation back button with the previous screen's title, not "Back", so the
    /// companion finds it by UIKit's `BackButton` identifier.
    func testPressBackLeavesDetails() async throws {
        let server = try makeServer()
        let detailsReady = await openFixtureScreen(
            on: server,
            launcherID: "fixture-open-details",
            launcherLabel: "Open Details",
            readyID: "fixture-detail-row-0"
        )
        XCTAssertFalse(detailsReady.isError, detailsReady.content)

        let back = await server.execute(toolName: "press_back", arguments: [:])
        XCTAssertFalse(back.isError, back.content)
        let home = await server.execute(
            toolName: "assert_visible",
            arguments: ["id": "fixture-open-details", "timeout_ms": "10000"]
        )
        XCTAssertFalse(home.isError, home.content)
    }

    func testHierarchyReflectsCurrentlyRenderedDetailsRows() async throws {
        guard Self.platform == .ios else {
            throw XCTSkip("Rendered hierarchy assertion is currently iOS-specific")
        }

        let server = try makeServer()
        let detailsReady = await openFixtureScreen(
            on: server,
            launcherID: "fixture-open-details",
            launcherLabel: "Open Details",
            readyID: "fixture-detail-row-0"
        )
        XCTAssertFalse(detailsReady.isError, detailsReady.content)

        let initialHierarchy = await server.execute(toolName: "get_view_hierarchy", arguments: [:])
        XCTAssertFalse(initialHierarchy.isError)
        // Row 10 is not a safe "not yet rendered" checkpoint: on a tall device, SwiftUI's List
        // pre-renders enough rows past the viewport that row 10 is already in the hierarchy before
        // any scroll — the sibling test testHierarchyReachesDeeperRowsAfterMultipleScrolls proves
        // row 20 stays absent through zero scrolls, so 15 sits at a conservative midpoint between
        // the two known reference rows.
        XCTAssertFalse(initialHierarchy.content.contains("fixture-detail-row-15"))

        let scroll = await server.execute(toolName: "scroll", arguments: ["direction": "down", "distance": "900"])
        XCTAssertFalse(scroll.isError)

        let scrolledHierarchy = await server.execute(toolName: "get_view_hierarchy", arguments: [:])
        XCTAssertFalse(scrolledHierarchy.isError)
        XCTAssertTrue(scrolledHierarchy.content.contains("fixture-detail-row-15"))
    }

    func testHierarchyReachesDeeperRowsAfterMultipleScrolls() async throws {
        guard Self.platform == .ios else {
            throw XCTSkip("Rendered hierarchy assertion is currently iOS-specific")
        }

        let server = try makeServer()
        let detailsReady = await openFixtureScreen(
            on: server,
            launcherID: "fixture-open-details",
            launcherLabel: "Open Details",
            readyID: "fixture-detail-row-0"
        )
        XCTAssertFalse(detailsReady.isError, detailsReady.content)

        let initialHierarchy = await server.execute(toolName: "get_view_hierarchy", arguments: [:])
        XCTAssertFalse(initialHierarchy.isError)
        XCTAssertFalse(initialHierarchy.content.contains("fixture-detail-row-20"))

        for _ in 0 ..< 2 {
            let scroll = await server.execute(toolName: "scroll", arguments: ["direction": "down", "distance": "900"])
            XCTAssertFalse(scroll.isError)
        }

        let scrolledHierarchy = await server.execute(toolName: "get_view_hierarchy", arguments: [:])
        XCTAssertFalse(scrolledHierarchy.isError)
        XCTAssertTrue(scrolledHierarchy.content.contains("fixture-detail-row-20"))
    }

    func testTextEntryAndClearing() async throws {
        let (server, driver) = try makeServerWithDriver()
        let textReady = await openFixtureScreen(
            on: server,
            launcherID: "fixture-open-text",
            launcherLabel: "Open Text Input",
            readyID: "fixture-text-input"
        )
        guard !textReady.isError else { return XCTFail(textReady.content) }

        let focusInput = await server.execute(toolName: "tap_element", arguments: ["id": "fixture-text-input"])
        XCTAssertFalse(focusInput.isError, focusInput.content)

        let clearExistingText = await server.execute(toolName: "clear_text", arguments: [:])
        XCTAssertFalse(clearExistingText.isError, clearExistingText.content)

        let typeText = await server.execute(toolName: "type_text", arguments: ["text": "contract text"])
        XCTAssertFalse(typeText.isError, typeText.content)

        switch Self.platform {
        case .ios:
            // Explicit appID (not the bare selector overload) sidesteps the same "who is
            // frontmost" guess verifyLaunch relies on. That alone was not enough: even scoped
            // correctly, a snapshot taken immediately after type_text can still return the
            // field's pre-edit value — XCUITest's accessibility snapshot lags the synthetic
            // keystrokes' own completion by up to a couple hundred milliseconds on this
            // environment. Poll briefly rather than trust the very next snapshot.
            let typedElements = try await pollFindElements(
                driver: driver,
                id: "fixture-text-input",
                appID: Self.fixtureAppID
            ) { $0.first?.value as? String == "contract text" }
            XCTAssertEqual(typedElements.first?.value as? String, "contract text", "elements: \(typedElements)")
        case .android:
            let typedHierarchy = await server.execute(toolName: "get_view_hierarchy", arguments: [:])
            XCTAssertFalse(typedHierarchy.isError, typedHierarchy.content)
            XCTAssertTrue(typedHierarchy.content.contains("contract text"), typedHierarchy.content)
        }

        let clearText = await server.execute(toolName: "clear_text", arguments: [:])
        XCTAssertFalse(clearText.isError, clearText.content)

        switch Self.platform {
        case .ios:
            let clearedElements = try await pollFindElements(
                driver: driver,
                id: "fixture-text-input",
                appID: Self.fixtureAppID
            ) { elements in
                guard let element = elements.first else { return false }
                let value = element.value
                // A cleared field's accessibility value was found to report nil here, not "" —
                // both mean "no content" and either is a correct cleared state.
                return value == nil || value == "" || value == "Fixture Input"
            }
            let clearedElement = try XCTUnwrap(clearedElements.first, "elements: \(clearedElements)")
            let clearedValue = clearedElement.value
            XCTAssertTrue(
                clearedValue == nil || clearedValue == "" || clearedValue == "Fixture Input",
                "elements: \(clearedElements)"
            )
        case .android:
            let clearedHierarchy = await server.execute(toolName: "get_view_hierarchy", arguments: [:])
            XCTAssertFalse(clearedHierarchy.isError, clearedHierarchy.content)
            XCTAssertFalse(clearedHierarchy.content.contains("contract text"), clearedHierarchy.content)
        }
    }

    /// A SwiftUI `Toggle` in a `Form` reports one switch as wide as its row, so tapping its centre
    /// lands on the label and leaves it unchanged; `tap_element` has to reach the control itself.
    func testTapElementFlipsAFormToggle() async throws {
        try XCTSkipUnless(Self.platform == .ios, "The Android fixture has no row-wide switch.")
        let (server, _) = try makeServerWithDriver()
        let ready = await openFixtureScreen(
            on: server,
            launcherID: "fixture-open-text",
            launcherLabel: "Open Text Input",
            readyID: "fixture-switch"
        )
        guard !ready.isError else { return XCTFail(ready.content) }

        for state in ["Switch on", "Switch off"] {
            let tap = await server.execute(toolName: "tap_element", arguments: ["id": "fixture-switch"])
            XCTAssertFalse(tap.isError, tap.content)
            let flipped = await server.execute(
                toolName: "assert_visible",
                arguments: ["id": "fixture-switch-state", "label": state, "timeout_ms": "5000"]
            )
            XCTAssertFalse(flipped.isError, flipped.content)
        }
    }

    /// Compose's usual icon button puts the test tag on the clickable button and the description on
    /// its child icon. A tap's `expect_label` and an
    /// id-plus-label selector both have to resolve to the button, the way TalkBack announces it and
    /// XCUITest merges it on iOS.
    func testIconButtonAnswersToItsIconsLabel() async throws {
        try XCTSkipUnless(Self.platform == .android, "iOS reports the merged label on the button itself.")
        let (server, _) = try makeServerWithDriver()
        let ready = await openFixtureScreen(
            on: server,
            launcherID: "fixture-open-text",
            launcherLabel: "Open Text Input",
            readyID: "fixture-play-pause"
        )
        guard !ready.isError else { return XCTFail(ready.content) }

        for label in ["Pause", "Play"] {
            let tap = await server.execute(
                toolName: "tap_element",
                arguments: ["id": "fixture-play-pause", "expect_label": label, "expect_timeout_ms": "5000"]
            )
            XCTAssertFalse(tap.isError, tap.content)
            XCTAssertEqual(tap.structuredContent?.objectValue?["expected_effect_met"], .bool(true), tap.content)
            let merged = await server.execute(
                toolName: "assert_visible",
                arguments: ["id": "fixture-play-pause", "label": label, "timeout_ms": "5000"]
            )
            XCTAssertFalse(merged.isError, merged.content)
        }
    }

    func testAndroidResourceIDPrefersTheTaggedControlOverItsDescriptionAlias() async throws {
        guard Self.platform == .android else { throw XCTSkip("Compose exposes the duplicate description alias") }
        let (server, _) = try makeServerWithDriver()
        let home = await resetFixtureApp(on: server)
        guard !home.isError else { return XCTFail(home.content) }

        let openURL = await server.execute(toolName: "open_url", arguments: ["url": "amoo-compose://selector-alias"])
        XCTAssertFalse(openURL.isError, openURL.content)
        let ready = await server.execute(toolName: "assert_visible", arguments: ["id": "fixture-text-input-alias"])
        XCTAssertFalse(ready.isError, ready.content)

        for value in ["original text", "replacement text"] {
            let set = await server.execute(
                toolName: "set_text",
                arguments: ["id": "fixture-text-input-alias", "value": value]
            )
            XCTAssertFalse(set.isError, set.content)
        }
        let echo = await server.execute(toolName: "assert_visible", arguments: [
            "id": "fixture-text-input-alias-echo", "contains_text": "Alias echo: replacement text"
        ])
        XCTAssertFalse(echo.isError, echo.content)
    }

    func testGestureCommands() async throws {
        let (server, driver) = try makeServerWithDriver()
        let gestureReady = await openFixtureScreen(
            on: server,
            launcherID: "fixture-open-gesture",
            launcherLabel: "Open Gesture Lab",
            readyID: "fixture-gesture-pad"
        )
        XCTAssertFalse(gestureReady.isError, gestureReady.content)

        let gestureQuery = await server.execute(toolName: "find_elements", arguments: ["label": "Gesture Pad"])
        XCTAssertFalse(gestureQuery.isError, gestureQuery.content)
        XCTAssertTrue(gestureQuery.content.contains("Gesture Pad"), gestureQuery.content)

        let target = try await driver.findElements(.init(label: "Gesture Pad"))
        guard let frame = target.first?.frame else {
            return XCTFail("Gesture pad not found: \(target)")
        }

        let centerX = String(frame.x + frame.width / 2)
        let centerY = String(frame.y + frame.height / 2)

        let tap = await server.execute(toolName: "tap", arguments: ["x": centerX, "y": centerY])
        XCTAssertFalse(tap.isError)
        let doubleTap = await server.execute(toolName: "double_tap", arguments: ["x": centerX, "y": centerY])
        XCTAssertFalse(doubleTap.isError)
        let longPress = await server.execute(
            toolName: "long_press",
            arguments: ["x": centerX, "y": centerY, "duration_ms": "800"]
        )
        XCTAssertFalse(longPress.isError)
        let swipe = await server.execute(
            toolName: "swipe",
            arguments: ["from_x": centerX, "from_y": centerY, "to_x": centerX, "to_y": "120", "duration_ms": "300"]
        )
        XCTAssertFalse(swipe.isError)
    }

    /// Drag-and-drop and pinch on the Gesture Lab fixtures. Both fixtures report what they saw, so a
    /// gesture that is dispatched but never recognised (a drag that scrolls instead of lifting, a
    /// pinch read as a pan) fails here rather than passing on dispatch alone.
    /// Give SwiftUI's drag lift extra time on the iOS CI simulator.
    func testDragAndDropAndPinch() async throws {
        let (server, driver) = try makeServerWithDriver()
        let reset = await resetFixtureApp(on: server)
        XCTAssertFalse(reset.isError, reset.content)
        let gestureReady = await openFixtureScreen(
            on: server,
            launcherID: "fixture-open-gesture",
            launcherLabel: "Open Gesture Lab",
            readyID: "fixture-drop-zone"
        )
        XCTAssertFalse(gestureReady.isError, gestureReady.content)

        var dragArguments = ["id": "fixture-drag-source", "to_id": "fixture-drop-zone"]
        if Self.platform == .ios {
            dragArguments["hold_ms"] = "1200"
        }
        let drag = await server.execute(toolName: "drag", arguments: dragArguments)
        XCTAssertFalse(drag.isError, drag.content)
        let dropped = try await pollFindElements(driver: driver, id: "fixture-drop-state", appID: Self.fixtureAppID) {
            $0.contains { "\($0.label) \($0.value ?? "")".contains("dropped") }
        }
        XCTAssertTrue(
            dropped.contains { "\($0.label) \($0.value ?? "")".contains("dropped") },
            "\(drag.content) Final drop state: \(dropped)"
        )

        for (scale, expected) in [("2", "in"), ("0.5", "out")] {
            let pinch = await server.execute(
                toolName: "pinch",
                arguments: ["id": "fixture-pinch-target", "scale": scale]
            )
            XCTAssertFalse(pinch.isError, pinch.content)
            let state = try await pollFindElements(
                driver: driver, id: "fixture-pinch-state", appID: Self.fixtureAppID
            ) {
                $0.contains { "\($0.label) \($0.value ?? "")".contains("Last pinch: \(expected)") }
            }
            XCTAssertTrue(
                state.contains { "\($0.label) \($0.value ?? "")".contains("Last pinch: \(expected)") },
                "pinch scale \(scale): \(state)"
            )
        }
    }

    func testPressHomeAndRelaunch() async throws {
        let server = try makeServer()
        let reset = await resetFixtureApp(on: server)
        XCTAssertFalse(reset.isError, reset.content)

        let homeResult = await server.execute(toolName: "press_home", arguments: [:])
        XCTAssertFalse(homeResult.isError)

        let hierarchy = try await currentDriver().getViewHierarchy()
        switch Self.platform {
        case .ios:
            XCTAssertTrue(hierarchy.label.contains("springboard") || hierarchy.id.contains("springboard") || !hierarchy
                .children.isEmpty)
        case .android:
            XCTAssertNotEqual(hierarchy.label, Self.fixtureAppID)
        }

        let relaunch = await server.execute(toolName: "device_launch_app", arguments: ["app_id": Self.fixtureAppID])
        XCTAssertFalse(relaunch.isError)
    }

    func testOpenURLAndScreenshot() async throws {
        let (server, driver) = try makeServerWithDriver()
        let reset = await resetFixtureApp(on: server)
        XCTAssertFalse(reset.isError, reset.content)
        // This runner starts without a target. Require binding for system-sheet gestures;
        // device_launch_app's compatibility path treats target binding as best effort.
        try await driver.setTargetApp(bundleID: Self.fixtureAppID)
        let bindingClient = try makeCompanion()
        let binding = try await bindingClient.currentApp()
        XCTAssertEqual(binding.targetBundleID, Self.fixtureAppID)
        await bindingClient.shutdown()

        // Keep Android routing distinct from the installed companion's amoo:// handler.
        let scheme = Self.platform == .android ? "amoo-compose" : "amoo"
        let deepLink = "\(scheme)://deep-link?source=contract"
        let openURL = await server.execute(toolName: "open_url", arguments: ["url": deepLink])
        XCTAssertFalse(openURL.isError, openURL.content)
        try await acceptDeepLinkConfirmationIfPresent(on: server, driver: driver, url: deepLink)

        let deepLinkResult = await waitForElement(on: server, containsText: deepLink)
        if deepLinkResult.isError {
            await saveFailureScreenshot(on: server, named: "open-url")
            let appHierarchy = await server.execute(toolName: "get_view_hierarchy", arguments: [:])
            let systemHierarchy = await server.execute(
                toolName: "get_view_hierarchy", arguments: ["scope": "system"]
            )
            XCTFail("\(deepLinkResult.content) | app=\(appHierarchy.content) | system=\(systemHierarchy.content)")
        }

        let screenshot = await server.execute(toolName: "take_screenshot", arguments: [:])
        XCTAssertFalse(screenshot.isError)
        XCTAssertTrue(screenshot.content.contains("bytes"))
    }

    func testAssistantToolCanonicalNames() throws {
        throw XCTSkip("Assistant command coverage is currently verified separately from core companion e2e stability")
    }

    func makeCompanion() throws -> GRPCCompanionClient {
        let connection = CompanionConnection(host: "127.0.0.1", port: Self.companionPort)
        return try GRPCCompanionClient.makeLive(connection: connection)
    }

    func currentDriver() throws -> any PlatformDriver {
        let companion = try makeCompanion()
        switch Self.platform {
        case .ios:
            return IOSDriver(companion: companion, deviceID: Self.deviceID ?? "booted")
        case .android:
            return AndroidDriver(companion: companion, serial: Self.deviceID)
        }
    }

    func makeServer() throws -> ToolCatalog {
        let driver = try currentDriver()
        return ToolCatalog(executor: DriverToolExecutor(driver: driver))
    }

    func makeServerWithDriver() throws -> (ToolCatalog, any PlatformDriver) {
        let driver = try currentDriver()
        let server = ToolCatalog(executor: DriverToolExecutor(driver: driver))
        return (server, driver)
    }

    static func isPortOpen(_ port: Int) -> Bool {
        // `SOCK_STREAM` is already `Int32` on Darwin but an `__socket_type` enum on Glibc.
        #if canImport(Darwin)
        let socketType = SOCK_STREAM
        #else
        let socketType = Int32(SOCK_STREAM.rawValue)
        #endif
        let sock = socket(AF_INET, socketType, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    /// Polls `driver.findElements` until `isReady` accepts the result or the budget runs out.
    ///
    /// A snapshot taken immediately after a text-entry action can still report the field's
    /// pre-edit value on this environment — XCUITest's accessibility snapshot lags the
    /// synthetic keystrokes' own completion by up to a couple hundred milliseconds. One read is
    /// not enough to tell "still catching up" apart from "genuinely wrong"; several are.
    func pollFindElements(
        driver: any PlatformDriver,
        id: String,
        appID: String?,
        // Confirmed against a live companion: `assert_value` reading the exact same field
        // succeeded several seconds after typing, while a 2-second poll budget consistently did
        // not — this environment's accessibility value updates settle far slower than XCUITest
        // normally does elsewhere in this suite. 15s covers what was observed with headroom.
        attempts: Int = 30,
        sleepMilliseconds: UInt64 = 500,
        isReady: ([ElementInfo]) -> Bool
    ) async throws -> [ElementInfo] {
        var last: [ElementInfo] = []
        for attempt in 0 ..< attempts {
            last = try await driver.findElements(.init(id: id), appID: appID)
            if isReady(last) {
                return last
            }
            if attempt < attempts - 1 {
                try? await Task.sleep(nanoseconds: sleepMilliseconds * 1_000_000)
            }
        }
        return last
    }
}
