import AmooCore
@testable import AmooTools
import XCTest

final class GetPostureToolTests: XCTestCase {
    func testKnownPostureReportsTheReadAndItsEvidence() async throws {
        let evidence = ["cover_display_active": "true", "inner_display_active": "false"]
        let driver = ScriptedPostureDriver([
            .success(.determined(.closed, source: "devicectl_displays", evidence: evidence))
        ])

        let result = await DriverToolExecutor(driver: driver).execute(toolName: "get_posture", arguments: [:])

        XCTAssertFalse(result.isError, result.content)
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["posture"], .string("closed"))
        XCTAssertEqual(fields["posture_status"], .string("known"))
        XCTAssertEqual(fields["candidates"], .array([.string("closed")]))
        XCTAssertEqual(fields["source"], .string("devicectl_displays"))
        XCTAssertEqual(fields["evidence"]?.objectValue?["inner_display_active"], .string("false"))
        XCTAssertEqual(fields["settable"], .bool(false))
        XCTAssertEqual(fields["read_attempts"], .int(1))
        XCTAssertNil(fields["reason"])
        XCTAssertEqual(result.content, "Posture: closed (cover display active, inner display off; devicectl).")
        let calls = await driver.calls
        XCTAssertEqual(calls, 1)
    }

    func testSimulatorHingeReadReportsAStaleDisplayRead() async throws {
        let evidence = ["hinge_state": "Closed", "cover_display_active": "false", "inner_display_active": "true"]
        let observation = PostureObservation(
            candidates: [.closed],
            indeterminacy: nil,
            source: "simulator_hinge_log",
            evidence: evidence,
            activeDisplayStale: true
        )
        let driver = ScriptedPostureDriver([.success(observation)])

        let result = await DriverToolExecutor(driver: driver).execute(toolName: "get_posture", arguments: [:])

        XCTAssertFalse(result.isError, result.content)
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["posture"], .string("closed"))
        XCTAssertEqual(fields["source"], .string("simulator_hinge_log"))
        XCTAssertEqual(fields["active_display_stale"], .bool(true))
        XCTAssertTrue(result.content.hasPrefix("Posture: closed (simulator hinge state Closed)."), result.content)
        XCTAssertTrue(result.content.contains("stale"), result.content)
    }

    func testActiveDisplayStaleIsAbsentWhenNothingWasCompared() async {
        let driver = ScriptedPostureDriver([
            .success(.determined(.opened, source: "android_device_state", settable: true))
        ])
        let result = await DriverToolExecutor(driver: driver).execute(toolName: "get_posture", arguments: [:])
        XCTAssertNil(result.structuredContent?.objectValue?["active_display_stale"])
    }

    func testIndistinguishableReadSucceedsAsUnknownWithoutARetry() async throws {
        let driver = ScriptedPostureDriver([.success(PostureObservation(
            candidates: [.halfOpened, .opened], indeterminacy: .indistinguishable, source: "devicectl_displays"
        ))])

        let result = await DriverToolExecutor(driver: driver).execute(toolName: "get_posture", arguments: [:])

        XCTAssertFalse(result.isError, "unknown is the read's answer, not a failure")
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["posture"], .string("unknown"))
        XCTAssertEqual(fields["posture_status"], .string("indeterminate"))
        XCTAssertEqual(fields["candidates"], .array([.string("half_opened"), .string("opened")]))
        XCTAssertEqual(fields["reason"], .string("indistinguishable"))
        XCTAssertTrue(result.content.contains("half_opened or opened"), result.content)
        let calls = await driver.calls
        XCTAssertEqual(calls, 1, "reading again cannot separate indistinguishable postures")
    }

    func testTransientReadIsReadOnceMore() async throws {
        let driver = ScriptedPostureDriver([
            .success(.undetermined(.transitional, source: "devicectl_displays")),
            .success(.determined(.opened, source: "android_device_state", settable: true))
        ])

        let result = await DriverToolExecutor(driver: driver).execute(toolName: "get_posture", arguments: [:])

        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["posture"], .string("opened"))
        XCTAssertEqual(fields["read_attempts"], .int(2))
        XCTAssertEqual(fields["settable"], .bool(true))
        let calls = await driver.calls
        XCTAssertEqual(calls, 2)
    }

    func testFailedReadIsRetriedOnlyOnce() async throws {
        let failed = PostureObservation.undetermined(
            .readFailed, source: "devicectl_displays", evidence: ["error": "devicectl timed out"]
        )
        let driver = ScriptedPostureDriver([.success(failed), .success(failed), .success(failed)])

        let result = await DriverToolExecutor(driver: driver).execute(toolName: "get_posture", arguments: [:])

        XCTAssertFalse(result.isError)
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["posture"], .string("unknown"))
        XCTAssertEqual(fields["reason"], .string("read_failed"))
        XCTAssertEqual(fields["candidates"]?.arrayValue?.count, 3)
        XCTAssertTrue(result.content.contains("devicectl timed out"), result.content)
        let calls = await driver.calls
        XCTAssertEqual(calls, 2)
    }

    func testNonTransientReasonsAreNotReadAgain() async {
        for reason in [PostureIndeterminacy.unrecognizedState, .deviceNotResolved] {
            let driver = ScriptedPostureDriver([.success(.undetermined(reason, source: "android_device_state"))])
            let result = await DriverToolExecutor(driver: driver).execute(toolName: "get_posture", arguments: [:])
            XCTAssertEqual(result.structuredContent?.objectValue?["reason"], .string(reason.rawValue))
            let calls = await driver.calls
            XCTAssertEqual(calls, 1, reason.rawValue)
        }
    }

    func testDeviceWithoutPostureFailsAsUnsupported() async {
        for driver in [
            ScriptedPostureDriver([.failure(AmooError.unsupportedCapability(
                key: "device.posture", reason: "This device has one display, so it has no hinge posture."
            ))]) as any PlatformDriver,
            NoPostureDriver()
        ] {
            let result = await DriverToolExecutor(driver: driver).execute(toolName: "get_posture", arguments: [:])
            XCTAssertTrue(result.isError)
            let fields = result.structuredContent?.objectValue
            XCTAssertEqual(fields?["code"], .string("unsupported_capability"))
            XCTAssertEqual(fields?["capability"], .string("device.posture"))
            XCTAssertTrue(result.content.contains("hinge posture"), result.content)
        }
    }

    func testUnknownArgumentIsRefusedBeforeReading() async {
        let driver = ScriptedPostureDriver([])
        let result = await DriverToolExecutor(driver: driver)
            .execute(toolName: "get_posture", arguments: ["posture": "closed"])
        XCTAssertTrue(result.isError, result.content)
        let calls = await driver.calls
        XCTAssertEqual(calls, 0)
    }

    func testCatalogDeclaresAReadOnlyObservationWithItsResultShape() throws {
        let definition = try XCTUnwrap(ToolCatalog().toolDefinitions().first { $0.name == "get_posture" })
        XCTAssertEqual(definition.readOnly, true)
        XCTAssertEqual(definition.destructive, false)
        XCTAssertEqual(definition.category, .device)
        XCTAssertEqual(definition.required, [])
        let output = try XCTUnwrap(definition.outputSchema)
        XCTAssertEqual(
            Set(output.required),
            ["posture", "posture_status", "candidates", "source", "evidence", "settable"]
        )
        XCTAssertEqual(output.properties["candidates"]?.items, .scalar(type: "string"))
        XCTAssertNotNil(output.properties["reason"])

        let declared = try XCTUnwrap(DeviceTools.definitions.first { $0.name == "get_posture" })
        XCTAssertTrue(declared.properties.isEmpty, "get_posture takes no arguments of its own")
        let cli = try XCTUnwrap(ToolCatalog().cliToolDefinitions().first { $0.name == "get_posture" })
        XCTAssertNil(cli.properties["session_id"])
        XCTAssertEqual(cli.inputSchemaValue().objectValue?["additionalProperties"], .bool(false))
        XCTAssertTrue(ToolProfile.drive.includes("get_posture"))
    }

    func testSetPostureSaysWhatItNeedsAndTakesATimeout() throws {
        let definition = try XCTUnwrap(ToolCatalog().toolDefinitions().first { $0.name == "set_posture" })
        XCTAssertTrue(definition.description.contains("Accessibility"), definition.description)
        XCTAssertNotNil(definition.properties["timeout_ms"])
    }
}

/// Answers `posture()` from a script, counting reads.
private actor ScriptedPostureDriver: PlatformDriver {
    private var answers: [Result<PostureObservation, any Error>]
    private(set) var calls = 0

    init(_ answers: [Result<PostureObservation, any Error>]) {
        self.answers = answers
    }

    func posture() async throws -> PostureObservation {
        calls += 1
        guard !answers.isEmpty else {
            throw AmooError.commandFailed(command: "posture", output: "no scripted answer")
        }
        return try answers.removeFirst().get()
    }
}

private actor NoPostureDriver: PlatformDriver {}
