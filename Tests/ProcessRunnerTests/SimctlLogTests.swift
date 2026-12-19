import Foundation
import ProcessRunner
import SwiftyShell
import XCTest

#if os(macOS)
/// `showLog`, the bounded `simctl spawn <device> log show` the simulator hinge read runs.
final class SimctlLogTests: XCTestCase {
    func testShowLogRunsLogShowInsideTheSimulatorWithItsDeadline() async throws {
        let mock = MockExecutor { _, _ in ShellOutput(stdout: "Timestamp Ty Process\n", stderr: "", exitCode: 0) }
        let runner = SimctlRunner(context: ShellContext(executor: mock))

        let output = try await runner.showLog(
            device: "SIM-A", predicate: #"process == "SpringBoard""#, last: "2m", timeoutSeconds: 10
        )

        XCTAssertEqual(output, "Timestamp Ty Process\n")
        let command = try XCTUnwrap(mock.recordedCommands.first)
        XCTAssertEqual(
            command.arguments,
            [
                "simctl", "spawn", "SIM-A", "log", "show", "--last", "2m", "--style", "compact",
                "--predicate", #"process == "SpringBoard""#
            ]
        )
        XCTAssertEqual(command.timeoutOverride, .seconds(10))
    }

    func testAHungLogReadSurfacesAsATimeout() async throws {
        let mock = MockExecutor { _, _ in
            throw ShellError.timeout(
                command: "xcrun simctl spawn SIM-A log show",
                duration: .seconds(30),
                partialOutput: ShellOutput(stdout: "", stderr: "", exitCode: 0)
            )
        }
        do {
            _ = try await SimctlRunner(context: ShellContext(executor: mock))
                .showLog(device: "SIM-A", predicate: "true", last: "boot", timeoutSeconds: 30)
            XCTFail("A hung log read must surface a timeout")
        } catch let ShellError.timeout(_, duration, _) {
            XCTAssertEqual(duration, .seconds(30))
        }
    }
}
#endif
