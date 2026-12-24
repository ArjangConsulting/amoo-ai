import AmooCore
@testable import AmooTools
import XCTest

// swiftlint:disable multiline_arguments

/// `set_text` / `fill_field` resolve their field the way `tap_element` resolves its target: a read
/// that raced a changing Android tree is retried within `timeout_ms`, and a failure before the write
/// says `not_dispatched`, so a caller knows no text reached the field.
final class SetTextCaptureRaceTests: XCTestCase {
    private func run(
        _ tool: String, _ arguments: [String: String], driver: FieldDriver
    ) async -> (ToolResult, [String: Value]) {
        let result = await DriverToolExecutor(driver: driver).execute(toolName: tool, arguments: arguments)
        return (result, result.structuredContent?.objectValue ?? [:])
    }

    func testAReadThatRacedAChangingTreeIsRetriedAndTheFieldIsWrittenOnce() async {
        for tool in ["set_text", "fill_field"] {
            let driver = FieldDriver(races: 2)
            let (result, _) = await run(tool, ["id": "email", "value": "a@example.com"], driver: driver)
            XCTAssertFalse(result.isError, "\(tool): \(result.content)")
            let writes = await driver.writes
            XCTAssertEqual(writes, 1, tool)
        }
    }

    func testARaceThatOutlastsTheTimeoutIsReportedAsNotDispatched() async {
        let driver = FieldDriver(races: .max)
        let (result, fields) = await run(
            "fill_field", ["id": "email", "value": "a@example.com", "timeout_ms": "600"], driver: driver
        )
        XCTAssertTrue(result.isError)
        XCTAssertEqual(fields["dispatch_status"], .string("not_dispatched"), result.content)
        XCTAssertEqual(fields["last_successful_stage"], .string("request_received"))
        XCTAssertFalse(result.content.contains("dispatch/application is unknown"), result.content)
        XCTAssertTrue(result.content.contains("hierarchy changed during capture"), result.content)
        let writes = await driver.writes
        XCTAssertEqual(writes, 0)
        let reads = await driver.reads
        XCTAssertGreaterThan(reads, 1, "retried until the timeout")
    }

    func testAMissingFieldIsASelectorMissThatWasNotDispatched() async {
        let driver = FieldDriver(races: 0, appearsAfterReads: .max)
        let (result, fields) = await run(
            "set_text", ["id": "email", "value": "a@example.com", "timeout_ms": "1"], driver: driver
        )
        XCTAssertTrue(result.isError)
        XCTAssertEqual(fields["code"], .string("element_not_found"), result.content)
        XCTAssertEqual(fields["dispatch_status"], .string("not_dispatched"))
        XCTAssertEqual(fields["failure_kind"], .string("selector_miss"))
        let looks = await driver.looksBeforeFirstAppRead
        XCTAssertEqual(looks, 1, "an explicit timeout_ms still bounds the look")
    }

    /// A fill right after a launch raced the first frame: its one look missed a field that was on
    /// screen a moment later.
    func testWithoutATimeoutAFieldThatAppearsLateIsStillFilled() async {
        for tool in ["set_text", "fill_field"] {
            let driver = FieldDriver(races: 0, appearsAfterReads: 3)
            let (result, fields) = await run(tool, ["id": "email", "value": "a@example.com"], driver: driver)
            XCTAssertFalse(result.isError, "\(tool): \(result.content)")
            let writes = await driver.writes
            XCTAssertEqual(writes, 1, tool)
            XCTAssertGreaterThan(fields["stage_ms"]?.objectValue?["field_wait"]?.intValue ?? 0, 0, tool)
        }
    }

    func testTimeoutWaitsForAFieldThatAppearsLate() async {
        let driver = FieldDriver(races: 0, appearsAfterReads: 3)
        let (result, _) = await run(
            "fill_field", ["id": "email", "value": "a@example.com", "timeout_ms": "3000"], driver: driver
        )
        XCTAssertFalse(result.isError, result.content)
        let writes = await driver.writes
        XCTAssertEqual(writes, 1)
    }

    /// `run` alone could not say whether a slow fill waited for its field, retried a raced read,
    /// wrote slowly or waited to confirm the value.
    func testAFillReportsWhereItsRunWent() async {
        let driver = FieldDriver(races: 1, appearsAfterReads: 3)
        let (result, fields) = await run(
            "fill_field", ["id": "email", "value": "a@example.com", "timeout_ms": "3000"], driver: driver
        )
        XCTAssertFalse(result.isError, result.content)
        let stages = fields["stage_ms"]?.objectValue ?? [:]
        for stage in ["resolve", "field_wait", "capture_retry", "write", "verify", "run", "total"] {
            XCTAssertNotNil(stages[stage], "\(stage): \(stages)")
        }
        XCTAssertGreaterThan(stages["field_wait"]?.intValue ?? 0, 0, "\(stages)")
        XCTAssertGreaterThan(stages["capture_retry"]?.intValue ?? 0, 0, "\(stages)")
    }

    func testAHiddenFieldIsNotActionableAndNotDispatched() async {
        let driver = FieldDriver(races: 0, disabled: true)
        let (result, fields) = await run(
            "set_text", ["id": "email", "value": "a@example.com", "timeout_ms": "1"], driver: driver
        )
        XCTAssertTrue(result.isError)
        XCTAssertEqual(fields["code"], .string("element_not_actionable"), result.content)
        XCTAssertEqual(fields["dispatch_status"], .string("not_dispatched"))
        let writes = await driver.writes
        XCTAssertEqual(writes, 0)
    }

    func testARaceWhileConfirmingTheWrittenValueIsRetried() async {
        let driver = FieldDriver(races: 0, racesAfterWrite: 2)
        let (result, fields) = await run("fill_field", ["id": "email", "value": "a@example.com"], driver: driver)
        XCTAssertFalse(result.isError, result.content)
        XCTAssertEqual(fields["verification_mode"], .string("exact"), result.content)
        let writes = await driver.writes
        XCTAssertEqual(writes, 1)
    }

    func testTimeoutIsInTheSchema() {
        let tools = ToolCatalog(executor: DriverToolExecutor(driver: FieldDriver(races: 0))).toolDefinitions()
        for name in ["set_text", "fill_field"] {
            XCTAssertNotNil(tools.first { $0.name == name }?.properties["timeout_ms"], name)
        }
    }
}

/// `timeout_ms` bounds only the selector look, so a step can run past it; `stage_ms` shows where
/// the time went.
final class StageTimingTests: XCTestCase {
    func testAMissReportsTheSlowDiagnosticsAsTheirOwnStage() async {
        let driver = FieldDriver(races: 0, appearsAfterReads: .max, slowAppReads: true)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element",
            arguments: ["id": "email", "check_hittable": "false", "check_effect": "false"]
        )
        let stages = result.structuredContent?.objectValue?["stage_ms"]?.objectValue ?? [:]
        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.structuredContent?.objectValue?["code"], .string("element_not_found"), result.content)
        let diagnostics = stages["diagnostics"]?.intValue ?? 0
        let run = stages["run"]?.intValue ?? 0
        let total = stages["total"]?.intValue ?? 0
        XCTAssertGreaterThanOrEqual(diagnostics, 900, "the slow foreground read: \(stages)")
        XCTAssertGreaterThan(run, 0, "the selector look was measured: \(stages)")
        XCTAssertGreaterThanOrEqual(total, run + diagnostics, "\(stages)")
        XCTAssertNil(stages["system_dialog_retry"], "no dialog was answered: \(stages)")
    }

    func testATapSplitsItsRunIntoResolveGestureAndChecks() async {
        let driver = FieldDriver(races: 0)
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "tap_element", arguments: ["id": "email", "check_hittable": "false", "check_effect": "false"]
        )
        XCTAssertFalse(result.isError, result.content)
        let stages = result.structuredContent?.objectValue?["stage_ms"]?.objectValue ?? [:]
        for stage in ["prepare", "resolve", "gesture", "checks", "run", "diagnostics", "total"] {
            XCTAssertNotNil(stages[stage], "\(stage) in \(stages)")
        }
    }

    func testACompactSuccessLeavesStagesOut() async {
        let result = await DriverToolExecutor(driver: FieldDriver(races: 0)).execute(
            toolName: "tap_element",
            arguments: ["id": "email", "check_hittable": "false", "check_effect": "false", "response_mode": "compact"]
        )
        XCTAssertFalse(result.isError, result.content)
        XCTAssertNil(result.structuredContent?.objectValue?["stage_ms"], result.content)
    }

    func testFillFieldReportsStages() async {
        let result = await DriverToolExecutor(driver: FieldDriver(races: 0)).execute(
            toolName: "fill_field", arguments: ["id": "email", "value": "a@example.com"]
        )
        XCTAssertFalse(result.isError, result.content)
        XCTAssertNotNil(result.structuredContent?.objectValue?["stage_ms"]?.objectValue?["run"], result.content)
    }
}

extension SetTextCaptureRaceTests {
    /// A read of the written value begun inside the polling window finishes past it: one slow read
    /// of a busy simulator must not turn text that was typed into `deadline_exceeded`.
    func testAWrittenValueReadThatOutlastsTheWindowStillConfirmsIt() async throws {
        let driver = FieldDriver(races: 0, slowReadAfterWrite: .milliseconds(600))
        let executor = DriverToolExecutor(driver: driver)
        let field = ElementInfo(id: "email", label: "Email", value: "", type: .textField)
        try await driver.setText(ElementSelector(id: "email"), text: "a@example.com")

        let mode = try await executor.verifyWrittenText(
            "a@example.com", in: field, before: "", reread: ElementSelector(id: "email"),
            driver: driver, appID: nil, window: .milliseconds(200)
        )

        XCTAssertEqual(mode, "exact")
    }
}

/// One text field, `email`, that can race a changing tree, appear only after some reads, or report
/// the foreground app slowly (a diagnostic read).
private actor FieldDriver: PlatformDriver {
    private var races: Int
    private let appearsAfterReads: Int
    private let slowAppReads: Bool
    private let disabled: Bool
    private var racesAfterWrite: Int
    /// How long the first read after a write takes, as a busy simulator's read of a password field can.
    private let slowReadAfterWrite: Swift.Duration
    private var slowedAfterWrite = false
    private var value = ""
    private(set) var reads = 0
    private(set) var looksBeforeFirstAppRead = 0
    private var appRead = false
    private(set) var writes = 0

    init(
        races: Int,
        appearsAfterReads: Int = 0,
        slowAppReads: Bool = false,
        disabled: Bool = false,
        racesAfterWrite: Int = 0,
        slowReadAfterWrite: Swift.Duration = .zero
    ) {
        self.races = races
        self.slowReadAfterWrite = slowReadAfterWrite
        self.disabled = disabled
        self.racesAfterWrite = racesAfterWrite
        self.appearsAfterReads = appearsAfterReads
        self.slowAppReads = slowAppReads
    }

    func findElements(_ selector: ElementSelector) async throws -> [ElementInfo] {
        try await findElements(selector, appID: nil)
    }

    func findElements(_: ElementSelector, appID _: String?) async throws -> [ElementInfo] {
        reads += 1
        if writes > 0, !slowedAfterWrite, slowReadAfterWrite > .zero {
            slowedAfterWrite = true
            try await Task.sleep(for: slowReadAfterWrite)
        }
        if !appRead {
            looksBeforeFirstAppRead += 1
        }
        if races > 0 || (writes > 0 && racesAfterWrite > 0) {
            if writes > 0 {
                racesAfterWrite -= 1
            } else {
                races -= 1
            }
            throw AmooError.commandFailed(
                command: "findElements", output: "unknown: \"Accessibility hierarchy changed during capture\""
            )
        }
        guard reads > appearsAfterReads else { return [] }
        return [ElementInfo(
            id: "email", label: "Email", value: value, type: .textField,
            frame: Rect(x: 0, y: 0, width: 200, height: 40), isEnabled: !disabled
        )]
    }

    func tap(at _: Point) async throws {}

    func setText(_: ElementSelector, text: String) async throws {
        writes += 1
        value = text
    }

    func currentApp() async throws -> CurrentApp {
        appRead = true
        if slowAppReads {
            try await Task.sleep(for: .seconds(1))
        }
        return CurrentApp(bundleID: "com.example.app", targetBundleID: "com.example.app")
    }
}

// swiftlint:enable multiline_arguments
