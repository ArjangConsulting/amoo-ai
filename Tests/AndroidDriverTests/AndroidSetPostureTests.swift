import AmooCore
@testable import AndroidDriver
import XCTest

/// `set_posture` on an Android emulator: what the console is sent, and what each outcome reports.
final class AndroidSetPostureTests: XCTestCase {
    private static let stateCommand = ["shell", "cmd", "device_state", "state"]

    private static func committed(_ name: String) -> String {
        "Committed state: DeviceState{identifier=42, name='\(name)'}"
    }

    func testEachPostureUsesEmulatorIDsAndReturnsTheReadThatVerifiedIt() async throws {
        for (posture, identifier, name, before) in [
            (DevicePosture.closed, "1", "CLOSED", "OPENED"), (.halfOpened, "2", "HALF_OPENED", "OPENED"),
            (.opened, "3", "OPENED", "CLOSED")
        ] {
            let adb = MockADBRunner()
            await adb.stubRawCommand(["emu", "posture", identifier], outputs: ["OK\r\n"])
            await adb.stubRawCommand(Self.stateCommand, outputs: [Self.committed(before), Self.committed(name)])
            let change = try await driver(adb, serial: "emulator-5556").setPosture(posture, timeout: nil)
            XCTAssertEqual(change.posture, posture)
            XCTAssertEqual(change.changed, true)
            XCTAssertEqual(change.observation.known, posture)
            XCTAssertEqual(change.observation.evidence["committed_state"], name)
            XCTAssertTrue(change.observation.settable)
            XCTAssertEqual(change.method, "emulator_console")
            let commands = await adb.rawCommands()
            XCTAssertEqual(
                commands.map { Array($0.dropFirst(2)) },
                [Self.stateCommand, ["emu", "posture", identifier], Self.stateCommand]
            )
            XCTAssertTrue(commands.allSatisfy { Array($0.prefix(2)) == ["-s", "emulator-5556"] })
        }
    }

    func testADeviceAlreadyInThePostureIsNotTouched() async throws {
        let adb = MockADBRunner()
        await adb.stubRawCommand(Self.stateCommand, outputs: [Self.committed("CLOSED")])
        let change = try await driver(adb).setPosture(.closed, timeout: nil)
        XCTAssertEqual(change.changed, false)
        XCTAssertNil(change.method)
        XCTAssertEqual(change.observation.known, .closed)
        let commands = await adb.rawCommands()
        XCTAssertEqual(commands.count, 1)
    }

    func testAnUnreadableFirstPostureLeavesChangedUnknown() async throws {
        let adb = MockADBRunner()
        await adb.failRawCommand(Self.stateCommand, times: 1)
        await adb.stubRawCommand(Self.stateCommand, outputs: [Self.committed("CLOSED")])
        await adb.stubRawCommand(["emu", "posture", "1"], outputs: ["OK"])
        let change = try await driver(adb).setPosture(.closed, timeout: nil)
        XCTAssertNil(change.changed)
        XCTAssertEqual(change.method, "emulator_console")
    }

    func testAnExpiredBudgetSendsNothing() async throws {
        let adb = MockADBRunner()
        let failure = try await OperationDeadline.$current.withValue(.now - .seconds(1)) {
            try await postureFailure(driver(adb), .opened)
        }
        XCTAssertEqual(failure.kind, .postureUnknown)
        XCTAssertFalse(failure.acted)
        let commands = await adb.rawCommands()
        XCTAssertTrue(commands.isEmpty)
    }

    func testAFirstReadThatHangsEndsAtTheBudgetWithNothingSent() async throws {
        let adb = MockADBRunner()
        await adb.hangRawCommand(Self.stateCommand)
        let started = ContinuousClock.now
        let failure = try await postureFailure(driver(adb), .opened, timeoutMilliseconds: 100)
        XCTAssertLessThan(started.duration(to: .now), .seconds(4))
        XCTAssertEqual(failure.kind, .postureUnknown)
        XCTAssertFalse(failure.acted)
        let commands = await adb.rawCommands()
        XCTAssertFalse(commands.contains { $0.contains("emu") })
    }

    func testCancelledChangeDoesNotSendAConsoleCommand() async throws {
        let adb = MockADBRunner()
        let driver = driver(adb)
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await driver.setPosture(.opened, timeout: nil)
        }
        do {
            _ = try await operation.value
            XCTFail("Cancelled change succeeded")
        } catch is CancellationError {
            let commands = await adb.rawCommands()
            XCTAssertFalse(commands.contains { $0.contains("emu") })
        }
    }

    func testPostureWaitsForCommittedStateInsteadOfEchoingDispatch() async throws {
        let adb = MockADBRunner()
        await adb.stubRawCommand(["emu", "posture", "2"], outputs: ["OK"])
        await adb.stubRawCommand(
            Self.stateCommand,
            outputs: [Self.committed("OPENED"), Self.committed("OPENED"), Self.committed("HALF_OPENED")]
        )
        let result = try await driver(adb).setPosture(.halfOpened, timeout: nil).posture
        XCTAssertEqual(result, .halfOpened)
        let commands = await adb.rawCommands()
        XCTAssertEqual(commands.filter { $0.last == "state" }.count, 3)
    }

    func testATimeoutReplacesTheDefaultCommitWait() async throws {
        let adb = MockADBRunner()
        await adb.stubRawCommand(["emu", "posture", "2"], outputs: ["OK"])
        await adb.stubRawCommand(Self.stateCommand, outputs: [Self.committed("OPENED")])
        let started = ContinuousClock.now
        let failure = try await postureFailure(driver(adb), .halfOpened, timeoutMilliseconds: 500)
        XCTAssertLessThan(started.duration(to: .now), .seconds(4))
        XCTAssertEqual(failure.kind, .postureNotReached)
        XCTAssertTrue(failure.acted)
        XCTAssertEqual(failure.observation.known, .opened)
        let sent = await adb.timeouts[["emu", "posture", "2"]]
        XCTAssertLessThanOrEqual(try XCTUnwrap(sent), 0.5)
    }

    /// The read after the command saw another posture and the next one hung, so the known one is reported.
    func testAReadThatHangsAfterTheCommandKeepsTheLastKnownPosture() async throws {
        for (answers, kind, known) in [
            (1, PostureChangeFailure.Kind.postureUnknown, DevicePosture?.none), (2, .postureNotReached, .opened)
        ] {
            let adb = MockADBRunner()
            await adb.stubRawCommand(["emu", "posture", "1"], outputs: ["OK"])
            await adb.stubRawCommand(Self.stateCommand, outputs: [Self.committed("OPENED")])
            await adb.hangRawCommand(Self.stateCommand, afterAnswers: answers)
            let started = ContinuousClock.now
            let failure = try await postureFailure(driver(adb), .closed, timeoutMilliseconds: 1000)
            XCTAssertLessThan(started.duration(to: .now), .seconds(5))
            XCTAssertEqual(failure.kind, kind)
            XCTAssertTrue(failure.acted)
            XCTAssertEqual(failure.observation.known, known)
        }
    }

    func testConsoleKOIsARefusalThatMovedNothing() async throws {
        let adb = MockADBRunner()
        await adb.stubRawCommand(Self.stateCommand, outputs: [Self.committed("OPENED")])
        await adb.stubRawCommand(["emu", "posture", "1"], outputs: ["KO: Failed to set posture\r\n"])
        let failure = try await postureFailure(driver(adb), .closed)
        XCTAssertEqual(failure.kind, .changeRefused)
        XCTAssertFalse(failure.acted)
        XCTAssertEqual(failure.observation.known, .opened)
        XCTAssertTrue(failure.message.contains("KO: Failed to set posture"), failure.message)
        let commands = await adb.rawCommands()
        XCTAssertEqual(commands.count, 2, "a refused change is not read back")
    }

    /// A command that timed out may still have moved the hinge, so the read-back decides.
    func testACommandThatTimedOutIsDecidedByTheReadBack() async throws {
        let moved = MockADBRunner()
        await moved.failRawCommand(["emu", "posture", "1"], times: 1)
        await moved.stubRawCommand(Self.stateCommand, outputs: [Self.committed("OPENED"), Self.committed("CLOSED")])
        let change = try await driver(moved).setPosture(.closed, timeout: nil)
        XCTAssertEqual(change.changed, true)

        let stayed = MockADBRunner()
        await stayed.failRawCommand(["emu", "posture", "1"], times: 1)
        await stayed.stubRawCommand(Self.stateCommand, outputs: [Self.committed("OPENED")])
        let failure = try await postureFailure(driver(stayed), .closed, timeoutMilliseconds: 500)
        XCTAssertEqual(failure.kind, .postureNotReached)
        XCTAssertTrue(failure.acted)
    }

    func testAnEmulatorWithoutFoldStatesIsUnsupportedAndNotTouched() async throws {
        let adb = MockADBRunner()
        await adb.stubRawCommand(Self.stateCommand, outputs: [Self.committed("DEFAULT")])
        await adb.stubRawCommand(["shell", "cmd", "device_state", "print-states"], outputs: ["name='DEFAULT'"])
        do {
            _ = try await driver(adb).setPosture(.closed, timeout: nil)
            XCTFail("A phone has no hinge")
        } catch let AmooError.unsupportedCapability(key, _) {
            XCTAssertEqual(key, "device.posture")
        }
        let commands = await adb.rawCommands()
        XCTAssertFalse(commands.contains { $0.contains("emu") })
    }

    func testPhysicalDeviceIsRejectedWithoutCommands() async throws {
        let adb = MockADBRunner()
        let driver = AndroidDriver(
            companion: MockCompanionClient(),
            adb: adb,
            emulator: MockEmulatorRunner(),
            serial: "physical-phone"
        )
        do {
            _ = try await driver.setPosture(.closed, timeout: nil)
            XCTFail("A physical hinge cannot be moved by the emulator console")
        } catch let AmooError.unsupportedCapability(key, _) {
            XCTAssertEqual(key, "device.posture.set")
        }
        let commands = await adb.rawCommands()
        XCTAssertTrue(commands.isEmpty)
    }

    func testRequestedOrBaseStateIsNotCommittedPosture() {
        XCTAssertNil(AndroidDriver.committedPosture("Base state: DeviceState{name='OPENED'}"))
        XCTAssertNil(AndroidDriver.committedPosture("Requested state: DeviceState{name='CLOSED'}"))
        XCTAssertNil(AndroidDriver.committedPosture("Committed state: DeviceState{name='REAR_DISPLAY_MODE'}"))
    }

    private func driver(_ adb: MockADBRunner, serial: String = "emulator-5554") -> AndroidDriver {
        AndroidDriver(companion: MockCompanionClient(), adb: adb, emulator: MockEmulatorRunner(), serial: serial)
    }

    private func postureFailure(
        _ driver: AndroidDriver,
        _ posture: DevicePosture,
        timeoutMilliseconds: Int? = nil
    ) async throws -> PostureChangeFailure {
        do {
            _ = try await driver.setPosture(posture, timeout: timeoutMilliseconds.map { Duration(milliseconds: $0) })
        } catch let failure as PostureChangeFailure {
            return failure
        }
        throw AmooError.commandFailed(command: "setPosture", output: "It succeeded.")
    }
}
