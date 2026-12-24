import AmooCore
@testable import AmooTools
import Synchronization
import XCTest

// swiftlint:disable multiline_arguments

/// `set_posture` on a device the driver can fold: the result fields, and the verdict each failure gets.
final class SetPostureToolTests: XCTestCase {
    private static func read(_ posture: DevicePosture, stale: Bool? = false) -> PostureObservation {
        PostureObservation(
            candidates: [posture], indeterminacy: nil, source: "simulator_hinge_log", settable: true,
            activeDisplayStale: stale
        )
    }

    private static let unread = PostureObservation.undetermined(.readFailed, source: "simulator_hinge_log")

    func testBothBackendsReportTheSameVerifiedPostureFields() async throws {
        for (source, method) in [("android_device_state", "emulator_console"), ("simulator_hinge_log", "device_hub")] {
            let result = await set(.success(PostureChange(
                posture: .closed, observation: .determined(.closed, source: source, settable: true), method: method
            )))
            let fields = try XCTUnwrap(result.structuredContent?.objectValue)
            XCTAssertEqual(fields["requested"], .string("closed"))
            XCTAssertEqual(fields["observed"], .string("closed"))
            XCTAssertEqual(fields["verified"], .bool(true))
            XCTAssertEqual(fields["source"], .string(source))
            XCTAssertEqual(fields["method"], .string(method))
            XCTAssertEqual(fields["postcondition_verified"], .bool(false))
        }
    }

    func testAFoldReportsHowItWasDone() async throws {
        var activity = DeviceHubActivity()
        activity.window = "main"
        activity.selectionChanged = true
        activity.selectionRestored = true
        activity.windowReopened = true
        activity.selectionRestoreFailed = false
        activity.pressAttempts = 3
        activity.lockWaitMilliseconds = 0
        activity.recovery = "failed"
        let result = await set(.success(PostureChange(
            posture: .closed, changed: true, observation: Self.read(.closed, stale: true), method: "device_hub",
            diagnostics: .init(deviceHub: activity)
        )))

        XCTAssertEqual(result.verdict, .pass, result.content)
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["posture"], .string("closed"))
        XCTAssertEqual(fields["requested"], .string("closed"))
        XCTAssertEqual(fields["changed"], .bool(true))
        XCTAssertEqual(fields["verified"], .bool(true))
        XCTAssertEqual(fields["method"], .string("device_hub"))
        XCTAssertEqual(fields["active_display_stale"], .bool(true))
        XCTAssertNil(fields["read_attempts"])
        XCTAssertEqual(fields["device_hub"], .object([
            "window": .string("main"), "selection_changed": .bool(true), "selection_restored": .bool(true),
            "window_reopened": .bool(true), "selection_restore_failed": .bool(false),
            "press_attempts": .int(3), "lock_wait_ms": .int(0), "recovery": .string("failed")
        ]))
    }

    func testAnUnchangedPostureHasNoMethod() async throws {
        let result = await set(.success(PostureChange(
            posture: .closed, changed: false, observation: Self.read(.closed)
        )))

        XCTAssertTrue(result.content.hasPrefix("Posture is already closed"), result.content)
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["changed"], .bool(false))
        XCTAssertNil(fields["method"])
        XCTAssertNil(fields["device_hub"])
    }

    func testAHingeThatSettledElsewhereFailsTheFlowAsAPrecondition() async throws {
        let result = await set(.failure(PostureChangeFailure(
            kind: .postureNotReached, message: "The hinge settled elsewhere.", acted: true,
            observation: Self.read(.halfOpened), recovery: ["Run this step again."]
        )))

        XCTAssertEqual(result.verdict, .fail)
        XCTAssertEqual(result.failureClass, ToolFailureClass.precondition)
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["code"], .string("postcondition_failed"))
        XCTAssertEqual(fields["failure_kind"], .string("posture_not_reached"))
        XCTAssertEqual(fields["observed"], .string("half_opened"))
        XCTAssertEqual(fields["acted"], .bool(true))
        XCTAssertEqual(fields["recovery"], .array([.string("Run this step again.")]))
    }

    func testABlockedPressKeepsItsNameAndListsTheCopies() async throws {
        let result = await set(.failure(PostureChangeFailure(
            kind: .deviceHubMultipleCopies, message: "Several copies.", acted: false,
            observation: Self.read(.opened), recovery: ["Choose one."],
            diagnostics: .init(candidates: [
                .init(path: "/A/DeviceHub.app", version: "27.3", processID: 42),
                .init(path: "/B/DeviceHub.app")
            ])
        )))

        XCTAssertEqual(result.verdict, .fail)
        XCTAssertEqual(result.failureClass, ToolFailureClass.precondition)
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["code"], .string("posture_not_controllable"))
        XCTAssertEqual(fields["failure_kind"], .string("device_hub_multiple_copies"))
        XCTAssertEqual(fields["acted"], .bool(false))
        XCTAssertEqual(fields["device_hub"], .object(["candidates": .array([
            .object(["path": .string("/A/DeviceHub.app"), "version": .string("27.3"), "pid": .int(42)]),
            .object(["path": .string("/B/DeviceHub.app")])
        ])]))
    }

    func testAPressNoReadCanConfirmIsUnknown() async throws {
        let result = await set(.failure(PostureChangeFailure(
            kind: .postureUnknown, message: "No read back.", acted: true, observation: Self.unread,
            recovery: ["Read it."]
        )))

        XCTAssertEqual(result.verdict, .unknown)
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["failure_kind"], .string("posture_unknown"))
        XCTAssertEqual(fields["acted"], .bool(true))
        XCTAssertNil(fields["blocker"])
    }

    func testABlockedPressOnAnUnreadableDeviceIsUnknownAndNamesTheBlocker() async throws {
        let result = await set(.failure(PostureChangeFailure(
            kind: .accessibilityNotGranted, message: "Not granted.", acted: false, observation: Self.unread,
            recovery: ["Grant it."]
        )))

        XCTAssertEqual(result.verdict, .unknown)
        let fields = try XCTUnwrap(result.structuredContent?.objectValue)
        XCTAssertEqual(fields["failure_kind"], .string("posture_unknown"))
        XCTAssertEqual(fields["blocker"], .string("accessibility_not_granted"))
    }

    func testAnOuterDeadlineKeepsItsOwnCode() async {
        let result = await set(.failure(OperationDeadline.DeadlineExceeded()))
        XCTAssertEqual(result.structuredContent?.objectValue?["code"], .string("deadline_exceeded"))
    }

    func testABudgetSpentBeforeAChangeSaysNothingWasSent() async {
        let result = await set(.failure(PostureChangeFailure.expiredBeforeChange(observation: Self.read(.opened))))
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(result.verdict, .fail)
        XCTAssertEqual(fields?["acted"], .bool(false))
        XCTAssertEqual(fields?["observed"], .string("opened"))
    }

    func testTimeoutReachesTheDriverAndMustBeANumber() async {
        let driver = PostureChangeDriver(.success(PostureChange(posture: .closed, observation: Self.read(.closed))))
        let executor = DriverToolExecutor(driver: driver, defaultPlatform: .ios)

        _ = await executor.execute(toolName: "set_posture", arguments: ["posture": "closed", "timeout_ms": "1500"])
        _ = await executor.execute(toolName: "set_posture", arguments: ["posture": "closed"])
        let refused = await executor.execute(
            toolName: "set_posture", arguments: ["posture": "closed", "timeout_ms": "soon"]
        )

        XCTAssertTrue(refused.isError)
        XCTAssertEqual(driver.timeouts, [Duration(milliseconds: 1500), nil])
    }

    func testADeviceWithoutAPostureIsUnsupported() async {
        let result = await set(.failure(
            AmooError.unsupportedCapability(key: "device.posture", reason: "This device has one display.")
        ))

        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["code"], .string("unsupported_capability"))
        XCTAssertEqual(fields?["failure_kind"], .string("posture_unsupported"))
    }

    private func set(_ answer: Result<PostureChange, any Error>) async -> ToolResult {
        await DriverToolExecutor(driver: PostureChangeDriver(answer), defaultPlatform: .ios)
            .execute(toolName: "set_posture", arguments: ["posture": "closed"])
    }
}

/// Answers every `setPosture` the same way and records the budgets it was given.
private final class PostureChangeDriver: PlatformDriver {
    private let answer: Result<PostureChange, any Error>
    private let recorded = Mutex<[Duration?]>([])

    init(_ answer: Result<PostureChange, any Error>) {
        self.answer = answer
    }

    var timeouts: [Duration?] {
        recorded.withLock { $0 }
    }

    func setPosture(_: DevicePosture, timeout: Duration?) async throws -> PostureChange {
        recorded.withLock { $0.append(timeout) }
        return try answer.get()
    }
}

// swiftlint:enable multiline_arguments
