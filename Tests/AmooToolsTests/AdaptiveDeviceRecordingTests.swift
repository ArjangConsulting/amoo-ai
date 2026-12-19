// swiftlint:disable multiline_arguments
import Foundation
@testable import SessionCompiler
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
        XCTAssertEqual(
            Set(compiled.warnings.filter { $0.kind == .excluded }.map(\.toolName)),
            ["set_posture", "set_display_preset"]
        )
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
