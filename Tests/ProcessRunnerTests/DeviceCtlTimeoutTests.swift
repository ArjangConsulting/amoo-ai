import Foundation
import ProcessRunner
import SwiftyShell
import XCTest

final class DeviceCtlTimeoutTests: XCTestCase {
    func testReadOnlyQueriesHaveBoundedTimeouts() async throws {
        let context = ShellContext(executor: MockExecutor { command, _ in
            XCTAssertEqual(command.timeoutOverride, .seconds(20))
            return ShellOutput(stdout: "{}", stderr: "", exitCode: 0)
        })
        let runner = DeviceCtlRunner(context: context)

        _ = try await runner.listDevices()
        _ = try await runner.listApps(device: "device-1")
        try await runner.terminate(device: "device-1", appID: "com.example.app")
    }

    func testDisplayInfoIsBoundedByDevicectlAndByTheProcessDeadline() async throws {
        let recorded = CommandBox()
        let context = ShellContext(executor: MockExecutor { command, _ in
            await recorded.append(command.arguments, timeout: command.timeoutOverride)
            return ShellOutput(stdout: #"{"info":{"outcome":"success"}}"#, stderr: "", exitCode: 0)
        })

        let json = try await DeviceCtlRunner(context: context).displayInfo(device: "UDID-1")

        XCTAssertEqual(json, #"{"info":{"outcome":"success"}}"#)
        let calls = await recorded.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(
            calls.first?.arguments,
            ["devicectl", "device", "info", "displays", "--device", "UDID-1", "--timeout", "10", "--json-output", "-"]
        )
        XCTAssertEqual(calls.first?.timeout, .seconds(15))
    }

    func testDisplayInfoHangSurfacesAsATimeout() async throws {
        let context = ShellContext(executor: MockExecutor { _, _ in
            throw ShellError.timeout(
                command: "xcrun devicectl device info displays",
                duration: .seconds(15),
                partialOutput: ShellOutput(stdout: "", stderr: "", exitCode: 0)
            )
        })

        do {
            _ = try await DeviceCtlRunner(context: context).displayInfo(device: "UDID-1")
            XCTFail("A hung devicectl must surface a timeout")
        } catch let ShellError.timeout(_, duration, _) {
            XCTAssertEqual(duration, .seconds(15))
        }
    }

    func testDisplayInfoFailureCarriesDevicectlsMessage() async throws {
        let context = ShellContext(executor: MockExecutor { _, _ in
            ShellOutput(stdout: "{}", stderr: "ERROR: The specified device was not found.", exitCode: 1)
        })

        do {
            _ = try await DeviceCtlRunner(context: context).displayInfo(device: "UDID-1")
            XCTFail("An unknown device must fail")
        } catch let ProcessRunnerError.nonZeroExit(_, exitCode, stderr) {
            XCTAssertEqual(exitCode, 1)
            XCTAssertTrue(stderr.contains("not found"), stderr)
        }
    }

    func testInstallDoesNotInheritShortQueryTimeout() async throws {
        let context = ShellContext(executor: MockExecutor { command, _ in
            XCTAssertNil(command.timeoutOverride)
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        })

        try await DeviceCtlRunner(context: context).install(device: "device-1", appPath: "/tmp/App.app")
    }

    func testQueryTimeoutIsPropagatedRatherThanReportedAsEmptyDiscovery() async throws {
        let context = ShellContext(executor: MockExecutor { _, _ in
            throw ShellError.timeout(
                command: "xcrun devicectl list devices",
                duration: .seconds(20),
                partialOutput: ShellOutput(stdout: "partial", stderr: "", exitCode: 0)
            )
        })

        do {
            _ = try await DeviceCtlRunner(context: context).listDevices()
            XCTFail("Unreachable devices must surface a timeout")
        } catch let ShellError.timeout(_, duration, output) {
            XCTAssertEqual(duration, .seconds(20))
            XCTAssertEqual(output.stdout, "partial")
        }
    }
}

/// Commands a mock executor saw, with the process deadline each carried.
private actor CommandBox {
    private(set) var calls: [(arguments: [String], timeout: Duration?)] = []

    func append(_ arguments: [String], timeout: Duration?) {
        calls.append((arguments, timeout))
    }
}
