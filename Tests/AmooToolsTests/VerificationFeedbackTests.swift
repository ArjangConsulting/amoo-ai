import AmooCore
@testable import AmooTools
import Foundation
import TestSession
import XCTest

private struct FeedbackBootstrapper: SessionBootstrapper {
    func bootstrap(_: SessionBootstrapRequest) async throws -> BootstrapResult {
        BootstrapResult(driver: ReliabilityVerificationDriver(), deviceID: "fixture", platform: .ios, cleanup: {})
    }

    func listDevices(platform _: Platform?) async throws -> [DeviceInfo] {
        [DeviceInfo(id: "fixture", name: "Fixture", platform: .ios, osVersion: "27", state: .booted)]
    }

    func deviceLeases() async -> [String: SessionDeviceLease] {
        ["fixture": SessionDeviceLease(
            owner: "amoo-init",
            runtimeID: "runtime-fixture",
            expiresAt: "2030-01-01T00:00:00Z"
        )]
    }
}

private struct UnleasedBootstrapper: SessionBootstrapper {
    func bootstrap(_: SessionBootstrapRequest) async throws -> BootstrapResult {
        BootstrapResult(driver: ReliabilityVerificationDriver(), deviceID: "fixture", platform: .ios, cleanup: {})
    }

    func listDevices(platform _: Platform?) async throws -> [DeviceInfo] {
        [DeviceInfo(id: "fixture", name: "Fixture", platform: .ios, osVersion: "27", state: .booted)]
    }
}

final class VerificationFeedbackTests: XCTestCase {
    func testInvalidRunIDHasConcreteUUIDExample() async {
        let result = await DriverToolExecutor(driver: MockDriver()).execute(
            toolName: "start_session",
            arguments: ["app_id": "app", "run_id": "practice-settings-ios"]
        )
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.content.contains("UUID"), result.content)
        XCTAssertTrue(result.content.contains("550e8400-e29b-41d4-a716-446655440000"), result.content)
    }

    func testFreshInstallWithoutArtifactFailsBeforeBootstrap() async {
        let bootstrapper = MockSessionBootstrapper()
        let executor = DriverToolExecutor(
            driver: MockDriver(),
            sessionManager: SessionManager(bootstrapper: bootstrapper)
        )
        let result = await executor.execute(
            toolName: "start_session",
            arguments: ["app_id": "app", "fresh_install": "true"]
        )
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.content.contains("requires build_path"))
        let driver = await bootstrapper.lastDriver
        XCTAssertNil(driver)
    }

    func testFailedPreconditionFailsTheStepAndTheReportKeepsItsProvenance() async throws {
        let manager = SessionManager(bootstrapper: FeedbackBootstrapper())
        let executor = DriverToolExecutor(driver: MockDriver(), sessionManager: manager)
        let started = await executor.execute(
            toolName: "start_session",
            arguments: ["app_id": "app", "environment": "LANG=en_US.UTF-8"]
        )
        let id = try XCTUnwrap(started.structuredContent?.objectValue?["session_id"]?.stringValue)
        let precondition = await executor.execute(
            toolName: "assert_visible",
            arguments: ["session_id": id, "id": "missing", "timeout_ms": "0", "precondition": "true"]
        )
        XCTAssertTrue(precondition.isError, precondition.content)
        XCTAssertEqual(precondition.structuredContent?.objectValue?["passed"], .bool(false))
        _ = await executor.execute(toolName: "end_session", arguments: ["session_id": id])
        let snapshot = await manager.report(for: id)
        let stored = try XCTUnwrap(snapshot)
        let decoded = try SessionReport.makeJSONDecoder().decode(
            SessionReport.self, from: SessionReport.makeJSONEncoder().encode(stored)
        )
        XCTAssertEqual(decoded.provenance?["run_id"], started.structuredContent?.objectValue?["run_id"]?.stringValue)
        XCTAssertEqual(decoded.provenance?["locale"], "en_US.UTF-8")
        XCTAssertEqual(decoded.actions.map(\.toolName), ["assert_visible"])
    }

    func testLeasesAppearBeforeSessionStartup() async throws {
        let executor = DriverToolExecutor(
            driver: MockDriver(), sessionManager: SessionManager(bootstrapper: FeedbackBootstrapper())
        )
        let result = await executor.execute(toolName: "list_devices", arguments: [:])
        let device = try XCTUnwrap(result.structuredContent?.objectValue?["devices"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(device["lease"]?.objectValue?["owner"], .string("amoo-init"))
        XCTAssertEqual(device["lease"]?.objectValue?["expiresAt"], .string("2030-01-01T00:00:00Z"))
        XCTAssertTrue(result.content.contains("amoo-init"))
    }

    func testUnleasedDeviceOmitsLeaseSoTheOutputSchemaValidates() async throws {
        let executor = DriverToolExecutor(
            driver: MockDriver(), sessionManager: SessionManager(bootstrapper: UnleasedBootstrapper())
        )
        let result = await executor.execute(toolName: "list_devices", arguments: [:])
        let device = try XCTUnwrap(result.structuredContent?.objectValue?["devices"]?.arrayValue?.first?.objectValue)
        XCTAssertNil(device["lease"])
        XCTAssertTrue(result.content.contains("free"), result.content)
    }
}
