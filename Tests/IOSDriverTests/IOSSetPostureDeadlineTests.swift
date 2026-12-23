import AmooCore
@testable import IOSDriver
import XCTest

/// `timeout_ms` of `set_posture` on iOS bounds the host reads too, not only the Device Hub session.
final class IOSSetPostureDeadlineTests: XCTestCase {
    private static let budget = Duration(milliseconds: 300)

    func testAHostReadThatHangsEndsAtTheBudgetWithoutAPress() async throws {
        for subcommand in ["list", "displays", "log"] {
            let simulator = FakeFoldableSimulator(hinge: "Closed") { $0.hungSubcommands = [subcommand] }

            let (failure, elapsed) = try await failure(opening: simulator)

            XCTAssertLessThan(elapsed, .seconds(3), subcommand)
            XCTAssertFalse(failure.acted, subcommand)
            XCTAssertTrue(simulator.presses.isEmpty, subcommand)
            XCTAssertEqual(failure.kind, .postureUnknown, subcommand)
            XCTAssertNil(failure.diagnostics.deviceHub, subcommand)
            XCTAssertEqual(failure.recovery.first, "Run this step again with a longer timeout_ms.", subcommand)
        }
    }

    func testAnExpiredReadIsNotBlamedOnTheTool() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed") { $0.hungSubcommands = ["displays"] }

        let (failure, _) = try await failure(opening: simulator)

        XCTAssertEqual(failure.observation.evidence["displays_error"], "Operation deadline exceeded")
    }

    func testAReadBackThatHangsEndsAtTheBudgetAsActed() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed") { $0.hungAfterPress = ["log"] }

        let (failure, elapsed) = try await failure(opening: simulator)

        XCTAssertLessThan(elapsed, .seconds(3))
        XCTAssertTrue(failure.acted)
        XCTAssertEqual(simulator.presses, [.open])
        XCTAssertEqual(failure.kind, .postureUnknown)
        XCTAssertEqual(failure.diagnostics.deviceHub?.selectionRestored, true)
    }

    private func failure(
        opening simulator: FakeFoldableSimulator
    ) async throws -> (PostureChangeFailure, Swift.Duration) {
        let started = ContinuousClock.now
        do {
            _ = try await simulator.backend.setPosture(device: "SIM-A", posture: .opened, timeout: Self.budget)
        } catch let failure as PostureChangeFailure {
            return (failure, started.duration(to: .now))
        }
        throw AmooError.commandFailed(command: "setPosture", output: "It succeeded.")
    }
}
