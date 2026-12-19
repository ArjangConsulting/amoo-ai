// swiftlint:disable multiline_arguments
import Foundation
@testable import SessionCompiler
import StudioProtocol
import TestCodeGenerator
import TestSession
import XCTest

final class AdaptiveDeviceRecordingTests: XCTestCase {
    func testConfigurationStepsReplayAndBlockIncompleteNativeExport() throws {
        let actions = [
            SessionAction(
                timestamp: Date(), toolName: "set_posture", arguments: ["posture": "closed"],
                result: "verified", isError: false
            ),
            SessionAction(
                timestamp: Date(), toolName: "set_display_preset", arguments: ["preset": "tablet"],
                result: "verified", isError: false
            )
        ]
        let report = SessionReport(
            sessionID: "adaptive", appID: "com.example.app", deviceID: "emulator-5554", platform: "android",
            startedAt: Date(), endedAt: Date(), durationSeconds: 1,
            actionCount: actions.count, errorCount: 0, isActive: false, actions: actions
        )
        let compiled = try SessionPlanCompiler.compile(report: report, testName: nil, testDescription: nil)
        XCTAssertEqual(compiled.testFlow.steps.map(\.tool), ["set_posture", "set_display_preset"])
        XCTAssertEqual(compiled.testFlow.steps.map(\.arguments), actions.map(\.arguments))
        XCTAssertEqual(compiled.warnings.filter { $0.kind == .excluded }.map(\.toolName), ["set_display_preset"])
    }

    /// A generated test cannot fold a device or read its hinge, so posture steps are left out with a
    /// categorized warning and never block generation.
    func testPostureStepsAreUntranslatableWithoutBlockingGeneration() throws {
        let actions = [
            SessionAction(
                timestamp: Date(), toolName: "set_posture", arguments: ["posture": "closed"],
                result: "Posture is already closed", isError: false
            ),
            SessionAction(
                timestamp: Date(), toolName: "assert_posture", arguments: ["expected": "closed"],
                result: "Posture is closed, as expected.", isError: false, intent: .assertion
            ),
            SessionAction(
                timestamp: Date(), toolName: "tap_element", arguments: ["id": "fold.toggle"],
                result: "Tapped", isError: false
            )
        ]
        let report = SessionReport(
            sessionID: "posture", appID: "com.example.app", deviceID: "SIM-A", platform: "ios",
            startedAt: Date(), endedAt: Date(), durationSeconds: 1,
            actionCount: actions.count, errorCount: 0, isActive: false, actions: actions
        )

        let compiled = try SessionPlanCompiler.compile(report: report, testName: nil, testDescription: nil)

        let operations = compiled.studioTest.compiledPlan?.toolOperations?.map(\.tool) ?? []
        XCTAssertFalse(operations.contains("set_posture"), "\(operations)")
        XCTAssertFalse(operations.contains("assert_posture"), "\(operations)")
        XCTAssertTrue(compiled.studioTest.compiledPlan?.excludedWarnings.isEmpty == true)
        let posture = compiled.warnings.filter { $0.category == .deviceStateUntranslatable }
        XCTAssertEqual(posture.map(\.toolName), ["set_posture", "assert_posture"])
        XCTAssertEqual(posture.map(\.kind), [.notApplicable, .notApplicable])
        XCTAssertEqual(posture.map(\.state), ["posture=closed", "posture=closed"])
        XCTAssertTrue(
            posture.allSatisfy { $0.reason.contains("cannot be accurately translated to code") },
            posture.map(\.reason).joined(separator: "\n")
        )
        XCTAssertEqual(StudioPlanWarning.Category.deviceStateUntranslatable.rawValue, "device_state_untranslatable")

        let printed = try XCTUnwrap(UntranslatableStepsWarning.warning(for: compiled.studioTest))
        XCTAssertTrue(printed.hasPrefix("warning: this test cannot be accurately translated to code:"), printed)
        XCTAssertTrue(printed.contains("action 0 set_posture (posture=closed)"), printed)
        XCTAssertTrue(printed.contains("action 1 assert_posture (posture=closed)"), printed)
    }

    func testPostureReadIsAnObservationThatCompilesToNothing() throws {
        let actions = [
            SessionAction(
                timestamp: Date(), toolName: "get_posture", arguments: [:],
                result: "Posture: closed", isError: false, intent: .diagnostic
            ),
            SessionAction(
                timestamp: Date(), toolName: "tap_element", arguments: ["id": "fold.toggle"],
                result: "Tapped", isError: false
            )
        ]
        let report = SessionReport(
            sessionID: "posture", appID: "com.example.app", deviceID: "SIM-A", platform: "ios",
            startedAt: Date(), endedAt: Date(), durationSeconds: 1,
            actionCount: actions.count, errorCount: 0, isActive: false, actions: actions
        )
        let compiled = try SessionPlanCompiler.compile(report: report, testName: nil, testDescription: nil)
        XCTAssertEqual(compiled.testFlow.steps.map(\.tool), ["get_posture", "tap_element"])
        let operations = compiled.studioTest.compiledPlan?.toolOperations?.map(\.tool) ?? []
        XCTAssertFalse(operations.contains("get_posture"), "\(operations)")
        let warning = try XCTUnwrap(compiled.warnings.first { $0.toolName == "get_posture" })
        XCTAssertEqual(warning.kind, .notApplicable)
        XCTAssertFalse(SessionPlanCompiler.invalidatesRecordedGeometry("get_posture"))
    }

    func testConfigurationChangesInvalidatePreviouslyRecordedCoordinates() {
        for tool in ["set_orientation", "set_posture", "set_display_preset"] {
            XCTAssertTrue(SessionPlanCompiler.invalidatesRecordedGeometry(tool), tool)
        }
    }
}

// swiftlint:enable multiline_arguments
