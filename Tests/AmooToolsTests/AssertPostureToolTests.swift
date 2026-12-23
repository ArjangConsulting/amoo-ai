import AmooCore
@testable import AmooTools
import XCTest

/// `assert_posture` and `set_posture` on a device amoo cannot fold: a known posture passes or fails,
/// and a read that cannot tell is the unknown verdict.
final class AssertPostureToolTests: XCTestCase {
    private static let closed = PostureObservation.determined(
        .closed, source: "simulator_hinge_log", evidence: ["hinge_state": "Closed"]
    )
    private static let unknown = PostureObservation.undetermined(
        .readFailed, source: "simulator_hinge_log", evidence: ["error": "simctl timed out"]
    )

    // MARK: - assert_posture

    func testTheExpectedPosturePasses() async throws {
        let driver = PostureScriptDriver(reads: [Self.closed])

        let result = await DriverToolExecutor(driver: driver, defaultPlatform: .ios)
            .execute(toolName: "assert_posture", arguments: ["expected": "closed"])

        XCTAssertFalse(result.isError, result.content)
        XCTAssertEqual(result.verdict, .pass)
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["passed"], .bool(true))
        XCTAssertEqual(fields["expected"], .string("closed"))
        XCTAssertEqual(fields["observed"], .string("closed"))
        XCTAssertEqual(fields["source"], .string("simulator_hinge_log"))
        XCTAssertEqual(fields["outcome_status"], .string("target_state_confirmed"))
        XCTAssertNil(fields["failure_class"])
    }

    func testAnotherKnownPostureFailsAsAPrecondition() async throws {
        let driver = PostureScriptDriver(reads: [Self.closed])

        let result = await DriverToolExecutor(driver: driver, defaultPlatform: .ios)
            .execute(toolName: "assert_posture", arguments: ["expected": "opened"])

        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.verdict, .fail)
        XCTAssertEqual(result.failureClass, ToolFailureClass.precondition)
        XCTAssertEqual(result.verdictReason, "posture_mismatch")
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["passed"], .bool(false))
        XCTAssertEqual(fields["observed"], .string("closed"))
        XCTAssertEqual(fields["expected"], .string("opened"))
        XCTAssertTrue(result.content.contains("expected opened, but the device is closed"), result.content)
        let recovery = fields["recovery"]?.arrayValue?.compactMap(\.stringValue).joined() ?? ""
        XCTAssertTrue(recovery.contains("by hand"), recovery)
        XCTAssertTrue(recovery.contains("amoo preflight --platform ios"), recovery)
    }

    func testASettableDeviceIsToldToAddASetPostureStep() async {
        let driver = PostureScriptDriver(reads: [
            .determined(.opened, source: "android_device_state", settable: true)
        ])

        let result = await DriverToolExecutor(driver: driver, defaultPlatform: .android)
            .execute(toolName: "assert_posture", arguments: ["expected": "closed"])

        XCTAssertEqual(result.verdict, .fail)
        let recovery = result.structuredContent?.objectValue?["recovery"]?.arrayValue?.compactMap(\.stringValue)
        XCTAssertEqual(recovery, ["Add a set_posture posture=closed step before this assertion."])
    }

    func testAReadThatCannotTellIsUnknownWithRecovery() async throws {
        let driver = PostureScriptDriver(reads: [Self.unknown, Self.unknown])

        let result = await DriverToolExecutor(driver: driver, defaultPlatform: .ios)
            .execute(toolName: "assert_posture", arguments: ["expected": "closed", "precondition": "true"])

        XCTAssertTrue(result.isError, "an unknown result must stop whatever only reads isError")
        XCTAssertEqual(result.verdict, .unknown)
        XCTAssertNil(result.failureClass, "nothing was asserted, so it is not a failed precondition")
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["code"], .string("posture_unknown"))
        XCTAssertEqual(fields["observed"], .string("unknown"))
        XCTAssertEqual(fields["read_attempts"], .int(2), "a transient read is read once more")
        let recovery = fields["recovery"]?.arrayValue?.compactMap(\.stringValue) ?? []
        XCTAssertEqual(recovery.count, 3)
        XCTAssertTrue(recovery[0].contains("get_posture"), recovery[0])
        XCTAssertTrue(recovery[1].contains("set_posture posture=closed"), recovery[1])
        XCTAssertTrue(recovery[2].contains("by hand"), recovery[2])
        XCTAssertTrue(result.content.contains("simctl timed out"), result.content)
    }

    func testCandidatesThatIncludeTheExpectedPostureAreStillUnknown() async {
        let driver = PostureScriptDriver(reads: [PostureObservation(
            candidates: Set(DevicePosture.allCases), indeterminacy: .indistinguishable, source: "devicectl_displays"
        )])

        let result = await DriverToolExecutor(driver: driver, defaultPlatform: .ios)
            .execute(toolName: "assert_posture", arguments: ["expected": "opened"])

        XCTAssertEqual(result.verdict, .unknown)
        let reads = await driver.reads
        XCTAssertEqual(reads, 1, "an indistinguishable read is not read again")
    }

    func testADeviceWithoutAPostureFails() async {
        let result = await DriverToolExecutor(driver: PostureScriptDriver(reads: []), defaultPlatform: .ios)
            .execute(toolName: "assert_posture", arguments: ["expected": "closed"])

        XCTAssertEqual(result.verdict, .fail)
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["code"], .string("unsupported_capability"))
        XCTAssertEqual(fields?["failure_kind"], .string("posture_unsupported"))
    }

    func testOnlyOneOfTheThreePosturesIsAccepted() async {
        let driver = PostureScriptDriver(reads: [Self.closed])
        let executor = DriverToolExecutor(driver: driver, defaultPlatform: .ios)
        for arguments in [["expected": "half_opened,opened"], ["expected": "folded"], [:]] {
            let result = await executor.execute(toolName: "assert_posture", arguments: arguments)
            XCTAssertTrue(result.isError, "\(arguments)")
            XCTAssertEqual(result.verdict, .fail, "\(arguments)")
        }
        let reads = await driver.reads
        XCTAssertEqual(reads, 0, "a refused argument reads nothing")
    }

    // MARK: - set_posture on an iOS device amoo cannot fold

    func testSettingThePostureTheDeviceIsInSucceedsUnchanged() async throws {
        let driver = PostureScriptDriver(reads: [Self.closed])

        let result = await DriverToolExecutor(driver: driver, defaultPlatform: .ios)
            .execute(toolName: "set_posture", arguments: ["posture": "closed"])

        XCTAssertFalse(result.isError, result.content)
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["changed"], .bool(false))
        XCTAssertEqual(fields["posture"], .string("closed"))
        XCTAssertEqual(fields["requested"], .string("closed"))
        XCTAssertTrue(result.content.hasPrefix("Posture is already closed"), result.content)
    }

    func testSettingAnotherPostureFailsAsNotControllable() async throws {
        let driver = PostureScriptDriver(reads: [Self.closed])

        let result = await DriverToolExecutor(driver: driver, defaultPlatform: .ios)
            .execute(toolName: "set_posture", arguments: ["posture": "half_opened"])

        XCTAssertEqual(result.verdict, .fail)
        XCTAssertEqual(result.failureClass, ToolFailureClass.precondition)
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["code"], .string("posture_not_controllable"))
        XCTAssertEqual(fields["observed"], .string("closed"))
        XCTAssertTrue(result.content.contains("cannot fold a physical iOS foldable"), result.content)
    }

    func testSettingAPostureTheReadCannotConfirmIsUnknown() async {
        let driver = PostureScriptDriver(reads: [Self.unknown, Self.unknown])

        let result = await DriverToolExecutor(driver: driver, defaultPlatform: .ios)
            .execute(toolName: "set_posture", arguments: ["posture": "opened"])

        XCTAssertEqual(result.verdict, .unknown)
        XCTAssertEqual(result.structuredContent?.objectValue?["code"], .string("posture_unknown"))
    }

    func testPhysicalReadBackCannotOutliveTheChangeBudget() async {
        let driver = PostureScriptDriver(reads: [Self.unknown, Self.closed])
        let result = await DriverToolExecutor(driver: driver, defaultPlatform: .ios)
            .execute(toolName: "set_posture", arguments: ["posture": "closed", "timeout_ms": "50"])
        XCTAssertEqual(result.verdict, .unknown)
        XCTAssertEqual(result.structuredContent?.objectValue?["code"], .string("posture_unknown"))
        XCTAssertEqual(result.structuredContent?.objectValue?["acted"], .bool(false))
        let reads = await driver.reads
        XCTAssertEqual(reads, 1, "the second read, a second later, would pass the budget")
    }

    func testAndroidKeepsReportingThatItCannotSetThePosture() async {
        let driver = PostureScriptDriver(reads: [Self.closed])

        let result = await DriverToolExecutor(driver: driver, defaultPlatform: .android)
            .execute(toolName: "set_posture", arguments: ["posture": "closed"])

        XCTAssertEqual(result.verdict, .fail)
        XCTAssertTrue(result.content.contains("device.posture.set"), result.content)
        let reads = await driver.reads
        XCTAssertEqual(reads, 0, "Android set_posture does not read first")
    }

    // MARK: - Catalog

    func testCatalogDeclaresAReadOnlyAssertionWithOneExpectedPosture() throws {
        let definition = try XCTUnwrap(ToolCatalog().toolDefinitions().first { $0.name == "assert_posture" })
        XCTAssertEqual(definition.readOnly, true)
        XCTAssertEqual(definition.destructive, false)
        XCTAssertEqual(definition.category, .assertion)
        XCTAssertEqual(definition.required, ["expected"])
        XCTAssertEqual(definition.properties["expected"]?.values, ["closed", "half_opened", "opened"])
        XCTAssertNotNil(definition.properties["precondition"])
        XCTAssertTrue(ToolProfile.drive.includes("assert_posture"))
        XCTAssertEqual(InspectionCapabilities(platform: .ios).assertions["assert_posture"], "conditional")
        XCTAssertNil(ToolCatalog.validateArguments(tool: "assert_posture", arguments: ["expected": "opened"]))
        XCTAssertNotNil(ToolCatalog.validateArguments(tool: "assert_posture", arguments: ["expected": "open"]))
    }
}

/// Answers `posture()` from a script, counting reads; it cannot set a posture.
private actor PostureScriptDriver: PlatformDriver {
    private var answers: [PostureObservation]
    private(set) var reads = 0

    init(reads answers: [PostureObservation]) {
        self.answers = answers
    }

    func posture() async throws -> PostureObservation {
        reads += 1
        guard !answers.isEmpty else {
            throw AmooError.unsupportedCapability(key: "device.posture", reason: "This device has no hinge posture.")
        }
        return answers.removeFirst()
    }
}
