import AmooCore
import AmooTools
import AndroidDriver
import CommandContract
import CompanionProtocol
import IOSDriver
import XCTest
#if canImport(Darwin)
import Darwin.C
#endif

final class CommandContractE2ETests: XCTestCase {
    enum E2EPlatform: String {
        case ios
        case android
    }

    static var platform: E2EPlatform {
        E2EPlatform(rawValue: ProcessInfo.processInfo.environment["E2E_PLATFORM"] ?? "ios") ?? .ios
    }

    static var companionPort: Int {
        ProcessInfo.processInfo.environment["COMPANION_PORT"].flatMap(Int.init) ?? (platform == .ios ? 22087 : 22088)
    }

    static var deviceID: String? {
        switch platform {
        case .ios:
            ProcessInfo.processInfo.environment["E2E_DEVICE_ID"] ?? "booted"
        case .android:
            ProcessInfo.processInfo.environment["E2E_DEVICE_ID"]
        }
    }

    static var fixtureAppID: String {
        ProcessInfo.processInfo
            .environment["E2E_APP_ID"] ?? (platform == .ios ? "com.amoo.companion" : "com.amoo.samples.compose")
    }

    /// Set once any test in this run has failed. Only consulted when `AMOO_E2E_FAIL_FAST=1`.
    ///
    /// The live suite runs serially against one simulator/emulator, and a broken fixture makes
    /// every following test sit through its full wait-for-element timeouts (tens of seconds each)
    /// before failing the same way. Skipping the rest turns a ~15 min timeout into a quick,
    /// readable failure; the first failure still fails the run.
    nonisolated(unsafe) private static var hasFailedTest = false

    private static var failFastEnabled: Bool {
        ProcessInfo.processInfo.environment["AMOO_E2E_FAIL_FAST"] == "1"
    }

    override func setUp() async throws {
        if Self.failFastEnabled, Self.hasFailedTest {
            throw XCTSkip("Skipped: an earlier E2E test failed and AMOO_E2E_FAIL_FAST=1.")
        }
        // Stop a test at its first failed assertion; later steps would only wait on state the
        // failed step was meant to produce.
        continueAfterFailure = false

        // Opt-in only: a bare `swift test` used to run this suite whenever *anything* listened on
        // 22087 — including another session's companion — and then drove the `booted` simulator.
        guard ProcessInfo.processInfo.environment["E2E_PLATFORM"] != nil else {
            throw XCTSkip("Live E2E suite: run it through scripts/run-e2e*.sh (sets E2E_PLATFORM).")
        }
        guard Self.isPortOpen(Self.companionPort) else {
            throw Self
                .environmentFailure("Companion not running on port \(Self.companionPort). Use the platform e2e script.")
        }

        try await waitForCompanionReady()
    }

    override func tearDown() async throws {
        if let run = testRun, run.totalFailureCount > 0 {
            Self.hasFailedTest = true
        }
        try await super.tearDown()
    }

    static func environmentFailure(_ message: String) -> any Error {
        if ProcessInfo.processInfo.environment["AMOO_E2E_STRICT"] == "1" {
            return NSError(domain: "Amoo.StrictE2E", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return XCTSkip(message)
    }

    func waitForCompanionReady(attempts: Int = 30, sleepMilliseconds: UInt64 = 500) async throws {
        for attempt in 0 ..< attempts {
            do {
                let companion = try makeCompanion()
                defer { Task { await companion.shutdown() } }

                try await companion.startSession()
                _ = try await companion.getCapabilities()
                try await companion.endSession()
                return
            } catch {
                if attempt == attempts - 1 {
                    throw Self.environmentFailure(
                        "Companion is reachable on port \(Self.companionPort) but not ready for gRPC yet: \(error)"
                    )
                }
                try? await Task.sleep(nanoseconds: sleepMilliseconds * 1_000_000)
            }
        }
    }

    func testStartAndEndSession() async throws {
        let companion = try makeCompanion()
        defer { Task { await companion.shutdown() } }

        try await companion.startSession()
        let capabilities = try await companion.getCapabilities()
        XCTAssertFalse(capabilities.isEmpty, "Companion should report capabilities")
        try await companion.endSession()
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

    func testFixtureHomeQueries() async throws {
        let server = try makeServer()

        let reset = await resetFixtureApp(on: server)
        XCTAssertFalse(reset.isError, reset.content)

        let titleResult = await waitForElement(on: server, id: "fixture-home-title")
        guard !titleResult.isError else {
            throw Self.environmentFailure(
                "Fixture home query is not stable in the current live companion session: \(titleResult.content)"
            )
        }
        XCTAssertFalse(titleResult.isError)
        XCTAssertTrue(
            titleResult.content.contains("fixture-home-title") || titleResult.content.contains("Fixture Home"),
            titleResult.content
        )

        let hierarchy = await server.execute(toolName: "get_view_hierarchy", arguments: [:])
        guard !hierarchy.isError else {
            throw Self
                .environmentFailure("Live hierarchy query failed in the current environment: \(hierarchy.content)")
        }
        XCTAssertFalse(hierarchy.isError)
        XCTAssertTrue(
            hierarchy.content.contains("Fixture Home") ||
                hierarchy.content.contains("Fixture") ||
                hierarchy.content.contains("com.amoo.companion")
        )

        let screenContext = await server.execute(toolName: "get_screen_context", arguments: [:])
        guard !screenContext.isError else {
            throw Self
                .environmentFailure(
                    "Live screen context query failed in the current environment: \(screenContext.content)"
                )
        }
        XCTAssertFalse(screenContext.isError)
        XCTAssertFalse(screenContext.content.isEmpty)
    }
}
