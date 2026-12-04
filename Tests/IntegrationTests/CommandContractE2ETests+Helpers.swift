import AmooCore
import AmooTools
import AndroidDriver
import CommandContract
import CompanionProtocol
import IOSDriver
import TestCommons
import XCTest
#if canImport(Darwin)
import Darwin.C
#endif

extension CommandContractE2ETests {
    func resetFixtureApp(on server: ToolCatalog) async -> ToolResult {
        _ = await server.execute(toolName: "device_terminate_app", arguments: ["app_id": Self.fixtureAppID])
        let launch = await server.execute(
            toolName: "device_launch_app",
            arguments: ["app_id": Self.fixtureAppID, "timeout_ms": "15000"]
        )
        guard !launch.isError else {
            return .error("Fixture app did not reach the foreground: \(launch.content)")
        }

        let homeReady = await waitForElement(
            on: server,
            id: "fixture-home-title",
            attempts: 50,
            sleepMilliseconds: 200
        )
        guard !homeReady.isError,
              homeReady.content.contains("fixture-home-title") || homeReady.content.contains("Fixture Home")
        else {
            return .error("Fixture home did not become ready after launch: \(homeReady.content)")
        }
        return homeReady
    }

    func androidLabelFallback(for id: String?) -> String? {
        guard Self.platform == .android, let id else { return nil }

        switch id {
        case "fixture-home-title": return "Fixture Home"
        case "fixture-open-details": return "Open Details"
        case "fixture-open-text": return "Open Text Input"
        case "fixture-open-gesture": return "Open Gesture Lab"
        case "fixture-detail-row-0": return "Fixture row 0"
        case "fixture-text-input": return "Hello from the fixture app"
        case "fixture-gesture-pad": return "Gesture Pad"
        default: return nil
        }
    }

    func waitForElement(
        on server: ToolCatalog,
        id: String? = nil,
        label: String? = nil,
        containsText: String? = nil,
        attempts: Int = 20,
        sleepMilliseconds: UInt64 = 200
    ) async -> ToolResult {
        let effectiveLabel = label ?? androidLabelFallback(for: id)
        let primaryArguments: [String: String]
        let fallbackArguments: [String: String]?

        if Self.platform == .android {
            primaryArguments = compactArguments(id: id, label: nil, containsText: containsText)
            fallbackArguments = effectiveLabel == nil ? nil : compactArguments(
                id: nil,
                label: effectiveLabel,
                containsText: containsText
            )
        } else {
            primaryArguments = compactArguments(id: id, label: effectiveLabel, containsText: containsText)
            fallbackArguments = nil
        }

        let successNeedles = [id, effectiveLabel, containsText].compactMap(\.self)

        var consecutiveMatches = 0
        var lastMatch: ToolResult?
        for attempt in 0 ..< attempts {
            let result = await server.execute(toolName: "find_elements", arguments: primaryArguments)
            if !result.isError, successNeedles.contains(where: { result.content.contains($0) }) {
                consecutiveMatches += 1
                lastMatch = result
            } else if let fallbackArguments {
                let fallbackResult = await server.execute(toolName: "find_elements", arguments: fallbackArguments)
                if !fallbackResult.isError, successNeedles.contains(where: { fallbackResult.content.contains($0) }) {
                    consecutiveMatches += 1
                    lastMatch = fallbackResult
                } else {
                    consecutiveMatches = 0
                    lastMatch = nil
                }
            } else {
                consecutiveMatches = 0
                lastMatch = nil
            }

            // A single hierarchy read can catch a transient node during activity launch or
            // recomposition. Two consecutive observations prove the screen has actually settled.
            if consecutiveMatches >= 2, let lastMatch {
                return lastMatch
            }

            if attempt < attempts - 1 {
                try? await Task.sleep(nanoseconds: sleepMilliseconds * 1_000_000)
            }
        }

        let primaryResult = await server.execute(toolName: "find_elements", arguments: primaryArguments)
        let fallbackResult: ToolResult? = if let fallbackArguments {
            await server.execute(toolName: "find_elements", arguments: fallbackArguments)
        } else {
            nil
        }
        return .error(
            "Element did not remain visible for two consecutive observations."
                + " primary=\(primaryResult.content)"
                + (fallbackResult.map { " fallback=\($0.content)" } ?? "")
        )
    }

    func openFixtureScreen(
        on server: ToolCatalog,
        launcherID: String,
        launcherLabel: String,
        readyID: String? = nil,
        readyLabel: String? = nil
    ) async -> ToolResult {
        let effectiveLauncherLabel = Self
            .platform == .android ? androidLabelFallback(for: launcherID) ?? launcherLabel : launcherLabel
        let effectiveReadyLabel = Self
            .platform == .android ? readyLabel ?? androidLabelFallback(for: readyID) : readyLabel
        let readyNeedles = [readyID, effectiveReadyLabel].compactMap(\.self)
        let launcherSelector = Self.platform == .ios
            ? ["id": launcherID, "label": effectiveLauncherLabel]
            : ["id": launcherID]

        func prepareHome() async -> ToolResult {
            await resetFixtureApp(on: server)
        }

        let launcherByID = await server.execute(toolName: "find_elements", arguments: launcherSelector)
        let launcherByLabel = await server.execute(
            toolName: "find_elements",
            arguments: ["label": effectiveLauncherLabel]
        )

        let homeReady = await prepareHome()
        guard !homeReady.isError else {
            return homeReady
        }

        if Self.platform == .ios {
            let reveal = await server.execute(toolName: "scroll_to_element", arguments: launcherSelector)
            guard !reveal.isError else { return reveal }
        }

        let context = FixtureLauncherContext(
            server: server,
            launcherID: launcherID,
            effectiveLauncherLabel: effectiveLauncherLabel,
            readyID: readyID,
            effectiveReadyLabel: effectiveReadyLabel,
            readyNeedles: readyNeedles,
            launcherByID: launcherByID,
            launcherByLabel: launcherByLabel
        )

        let openByID = await server.execute(toolName: "tap_element", arguments: launcherSelector)
        guard !openByID.isError else {
            if Self.platform == .ios {
                return openByID
            }
            return await openFixtureScreenViaLabelFallback(context)
        }

        let readyAfterID = await waitForElement(on: server, id: readyID, label: effectiveReadyLabel)
        if !readyAfterID.isError, readyNeedles.contains(where: { readyAfterID.content.contains($0) }) {
            return readyAfterID
        }

        if Self.platform == .ios {
            return .error("Fixture screen did not become ready after \(openByID.content): \(readyAfterID.content)")
        }
        return await retryFixtureScreenViaLabel(context, prepareHome: prepareHome, readyAfterID: readyAfterID)
    }

    struct FixtureLauncherContext {
        let server: ToolCatalog
        let launcherID: String
        let effectiveLauncherLabel: String
        let readyID: String?
        let effectiveReadyLabel: String?
        let readyNeedles: [String]
        let launcherByID: ToolResult
        let launcherByLabel: ToolResult
    }

    func openFixtureScreenViaLabelFallback(_ context: FixtureLauncherContext) async -> ToolResult {
        let openByLabel = await context.server.execute(
            toolName: "tap_element",
            arguments: ["label": context.effectiveLauncherLabel]
        )
        guard !openByLabel.isError else {
            return .error(
                "Failed to open fixture screen: \(openByLabel.content)"
                    + " | idQuery=\(context.launcherByID.content) | labelQuery=\(context.launcherByLabel.content)"
            )
        }
        let ready = await waitForElement(on: context.server, id: context.readyID, label: context.effectiveReadyLabel)
        guard !ready.isError, context.readyNeedles.contains(where: { ready.content.contains($0) }) else {
            return .error("Fixture screen did not become ready: \(ready.content)")
        }
        return ready
    }

    func retryFixtureScreenViaLabel(
        _ context: FixtureLauncherContext,
        prepareHome: () async -> ToolResult,
        readyAfterID: ToolResult
    ) async -> ToolResult {
        let homeReadyForLabel = await prepareHome()
        guard !homeReadyForLabel.isError else {
            return homeReadyForLabel
        }

        let openByLabel = await context.server.execute(
            toolName: "tap_element",
            arguments: ["label": context.effectiveLauncherLabel]
        )
        guard !openByLabel.isError else {
            return .error(
                "Failed to open fixture screen: \(openByLabel.content)"
                    + " | idQuery=\(context.launcherByID.content) | labelQuery=\(context.launcherByLabel.content)"
            )
        }

        let readyAfterLabel = await waitForElement(
            on: context.server,
            id: context.readyID,
            label: context.effectiveReadyLabel
        )
        guard !readyAfterLabel.isError,
              context.readyNeedles.contains(where: { readyAfterLabel.content.contains($0) })
        else {
            return .error(
                "Fixture screen did not become ready: \(readyAfterLabel.content)"
                    + " | readyAfterID=\(readyAfterID.content)"
                    + " | idQuery=\(context.launcherByID.content) | labelQuery=\(context.launcherByLabel.content)"
            )
        }

        return readyAfterLabel
    }

    /// Waits for the fixture to display the URL after clearing any iOS confirmation.
    func waitForOpenedDeepLink(
        on server: ToolCatalog,
        driver: any PlatformDriver,
        url: String
    ) async throws -> ToolResult {
        do {
            try await acceptDeepLinkConfirmationIfPresent(on: server, driver: driver, url: url)
        } catch let timeout as ObservationTimeout<Bool?> {
            return .error("iOS showed neither the confirmation nor the opened deep link: \(timeout)")
        }
        return await waitForElement(on: server, containsText: url)
    }

    /// A fresh iOS installation can require system confirmation before delivering a custom URL.
    /// App-scoped queries cannot see that modal, and relaunching the fixture does not dismiss it.
    private func acceptDeepLinkConfirmationIfPresent(
        on server: ToolCatalog,
        driver: any PlatformDriver,
        url: String
    ) async throws {
        guard Self.platform == .ios else { return }
        let systemAppID = try XCTUnwrap(driver.systemUIAppID, "iOS deep-link confirmation needs system scope")
        let fixtureAppID = Self.fixtureAppID
        let needsConfirmation = try await waitUntil(
            timeout: .seconds(15),
            pollInterval: .milliseconds(200),
            operation: { () async throws -> Bool? in
                // An app snapshot can expose the delivered URL behind a system alert.
                // Clear confirmation before accepting that app state as ready.
                let confirmation = try await driver.findElements(.init(label: "Open"), appID: systemAppID)
                if !confirmation.isEmpty {
                    return true
                }
                let delivered = try await driver.findElements(
                    .init(id: "fixture-deeplink-value", containsText: url),
                    appID: fixtureAppID
                )
                return delivered.isEmpty ? nil : false
            },
            matching: { $0 != nil }
        )
        if needsConfirmation == true {
            // A tap on an alert still animating in can be dropped while the dispatch reports success,
            // so let it settle and tap with an expectation that proves the prompt went away.
            let settled = await server.execute(
                toolName: "take_screenshot",
                arguments: ["settle_timeout_ms": "1500", "return_image": "false"]
            )
            XCTAssertFalse(settled.isError, settled.content)
            let accepted = await server.execute(
                toolName: "tap_element",
                arguments: ["label": "Open", "scope": "system", "expect_label": "Open", "expect_absent": "true"]
            )
            XCTAssertEqual(
                accepted.structuredContent?.objectValue?["expected_effect_met"], .bool(true), accepted.content
            )
        }
    }

    func compactArguments(id: String?, label: String?, containsText: String?) -> [String: String] {
        var arguments: [String: String] = [:]
        if let id {
            arguments["id"] = id
        }
        if let label {
            arguments["label"] = label
        }
        if let containsText {
            arguments["contains_text"] = containsText
        }
        return arguments
    }

    /// Saves the screen as `<platform>-<name>.png` in `AMOO_E2E_ARTIFACTS_DIR`, which CI uploads, so a
    /// failure that a hierarchy dump cannot explain (a system alert another process draws) shows what
    /// was on screen. Does nothing when the variable is unset.
    func saveFailureScreenshot(on server: ToolCatalog, named name: String) async {
        let directory = ProcessInfo.processInfo.environment["AMOO_E2E_ARTIFACTS_DIR"] ?? ""
        guard !directory.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = URL(fileURLWithPath: directory).appending(path: "\(Self.platform.rawValue)-\(name).png").path
        _ = await server.execute(toolName: "take_screenshot", arguments: ["output": path, "return_image": "false"])
    }
}
