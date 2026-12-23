import AmooCore
@testable import IOSDriver
import MobileDeviceHub
import MobileDevices
import XCTest

// swiftlint:disable multiline_arguments large_tuple

/// `set_posture` on iOS through the driver: what is pressed, what comes back, and how Device Hub's
/// failures are named.
final class IOSSetPostureTests: XCTestCase {
    func testExpiredParentDeadlinePreventsAPress() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed")
        let failure = try await OperationDeadline.$current.withValue(.now - .seconds(1)) {
            try await failure(of: .opened, on: simulator)
        }
        XCTAssertEqual(failure.kind, .postureUnknown)
        XCTAssertFalse(failure.acted)
        XCTAssertTrue(simulator.presses.isEmpty)
    }

    func testCancelledChangePressesNothing() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed")
        let backend = simulator.backend
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await backend.setPosture(device: "SIM-A", posture: .opened, timeout: nil)
        }
        do {
            _ = try await operation.value
            XCTFail("Cancelled change succeeded")
        } catch is CancellationError {
            XCTAssertTrue(simulator.presses.isEmpty)
        }
    }

    func testAHingeThatNeverMovesEndsAtTheBudgetAsActed() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed") { $0.ignoresPresses = true }
        let failure = try await failure(of: .opened, on: simulator, timeout: Duration(milliseconds: 1000))
        XCTAssertEqual(failure.kind, .postureNotReached)
        XCTAssertTrue(failure.acted)
        XCTAssertEqual(failure.observation.known, .closed)
        XCTAssertLessThan(simulator.elapsed, .seconds(3))
    }

    func testAPressIsVerifiedByTheHinge() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed")

        let (change, notes) = try await set(.halfOpened, on: simulator)

        XCTAssertEqual(simulator.presses, [.partiallyOpen])
        XCTAssertEqual(change.posture, .halfOpened)
        XCTAssertEqual(change.changed, true)
        XCTAssertEqual(change.method, "device_hub")
        XCTAssertEqual(change.observation.known, .halfOpened)
        XCTAssertEqual(change.diagnostics.deviceHub?.window, "main")
        XCTAssertEqual(change.diagnostics.deviceHub?.windowReopened, true)
        XCTAssertEqual(change.diagnostics.deviceHub?.lockWaitMilliseconds, 250)
        XCTAssertEqual(change.diagnostics.deviceHub?.recovery, "none")
        XCTAssertEqual(change.diagnostics.deviceHub?.appVersion, "27.3")
        XCTAssertEqual(notes, [])
    }

    func testADeviceAlreadyThereIsNotTouchedEvenWithoutDeviceHub() async throws {
        let simulator = FakeFoldableSimulator(hinge: "OpenFlat") { $0.availability = .notInstalled }

        let (change, _) = try await set(.opened, on: simulator)

        XCTAssertEqual(change.changed, false)
        XCTAssertNil(change.method)
        XCTAssertNil(change.diagnostics.deviceHub)
        XCTAssertTrue(simulator.presses.isEmpty)
    }

    func testAStaleClosedDisplayIsRepairedByReclosing() async throws {
        let simulator = FakeFoldableSimulator(hinge: "OpenFlat") { $0.staleAfterClose = [true, false] }

        let (change, notes) = try await set(.closed, on: simulator)

        XCTAssertEqual(simulator.presses, [.closed, .partiallyOpen, .closed])
        XCTAssertEqual(change.diagnostics.deviceHub?.recovery, "reclosed")
        XCTAssertEqual(change.observation.activeDisplayStale, false)
        XCTAssertEqual(notes, [])
    }

    func testADisplayThatStaysStaleIsASuccessWithAWarning() async throws {
        let simulator = FakeFoldableSimulator(hinge: "OpenFlat") { $0.staleAfterClose = [true, true] }

        let (change, notes) = try await set(.closed, on: simulator)

        XCTAssertEqual(change.posture, .closed)
        XCTAssertEqual(change.diagnostics.deviceHub?.recovery, "failed")
        XCTAssertEqual(change.observation.activeDisplayStale, true)
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes.first?.contains("Launch the app under test next") == true, "\(notes)")
    }

    func testAlreadyClosedAndStaleWithoutDeviceHubStillSucceedsWithAWarning() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed") {
            $0.stale = true
            $0.availability = .noDesktopSession
        }

        let (change, notes) = try await set(.closed, on: simulator)

        XCTAssertEqual(change.changed, false)
        XCTAssertNil(change.method)
        XCTAssertEqual(notes.count, 1)
    }

    func testASelectionThatCouldNotBePutBackIsAWarning() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed") {
            $0.selectionRestored = false
            $0.selectionRestoreFailed = true
        }

        let (change, notes) = try await set(.opened, on: simulator)

        XCTAssertEqual(change.diagnostics.deviceHub?.selectionRestoreFailed, true)
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes.first?.contains("could not be put back") == true, "\(notes)")
    }

    /// Nothing was selected before, or someone picked another device meanwhile.
    func testASelectionThatNeededNoRestoreIsNotAWarning() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed") { $0.selectionRestored = false }

        let (change, notes) = try await set(.opened, on: simulator)

        XCTAssertEqual(change.diagnostics.deviceHub?.selectionRestored, false)
        XCTAssertEqual(notes, [])
    }

    func testAFailedChangeAlsoWarnsAboutTheSelection() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed") {
            $0.sessionError = .controlsMissing(found: 0)
            $0.selectionRestoreFailed = true
        }
        let notes = DriverNotes()

        let failure = try await failure(of: .opened, on: simulator, notes: notes)

        XCTAssertFalse(failure.acted)
        XCTAssertEqual(failure.diagnostics.deviceHub?.pressAttempts, 0)
        XCTAssertEqual(failure.diagnostics.deviceHub?.selectionRestoreFailed, true)
        XCTAssertEqual(notes.all.count, 1)
    }

    func testASessionThatFailsAfterItsPressIsASuccessPressedByDeviceHub() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed") {
            $0.errorAfterPress = .timedOut(phase: "press", accessibilityTimeouts: 1)
        }

        let (change, _) = try await set(.opened, on: simulator)

        XCTAssertEqual(change.changed, true)
        XCTAssertEqual(change.method, "device_hub")
        XCTAssertEqual(change.diagnostics.deviceHub?.pressAttempts, 1)
    }

    func testASessionWithoutAPressHasNoMethod() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed") {
            $0.stale = true
            $0.sessionError = .deviceNotShown(reason: "no row")
        }

        let (change, _) = try await set(.closed, on: simulator)

        XCTAssertNil(change.method)
        XCTAssertEqual(change.diagnostics.deviceHub?.pressAttempts, 0)
        XCTAssertEqual(change.diagnostics.deviceHub?.recovery, "not_attempted")
    }

    func testAHingeThatSettlesElsewhereIsNotReached() {
        let before = FoldPostureObservation.determined(.closed, source: "simulator_hinge_log")
        let failure = PostureChangeFailure(
            SimulatorPostureChangeFailure(
                kind: .postureNotReached, requested: .opened, acted: true, before: before,
                observation: .determined(.halfOpened, source: "simulator_hinge_log"),
                session: DeviceHubSessionReport(pressAttempts: 2)
            ),
            udid: "SIM-A", settable: true
        )

        XCTAssertEqual(failure.kind, .postureNotReached)
        XCTAssertTrue(failure.acted)
        XCTAssertEqual(failure.observation.known, .halfOpened)
        XCTAssertEqual(failure.diagnostics.deviceHub?.pressAttempts, 2)
        XCTAssertNil(failure.diagnostics.deviceHub?.recovery)
        XCTAssertFalse(failure.message.contains("Nothing was changed"), failure.message)
    }

    func testEveryDeviceHubFailureKeepsItsName() {
        for kind in DeviceHubFailureKind.allCases {
            XCTAssertEqual(PostureChangeFailure.Kind(kind).rawValue, kind.rawValue)
        }
    }

    func testBlockedDeviceHubNamesTheCauseAndPressesNothing() async throws {
        let copies = [DeviceHubApp(path: "/A/DeviceHub.app", version: "27.3"), DeviceHubApp(path: "/B/DeviceHub.app")]
        let cases: [(DeviceHubAvailability, PostureChangeFailure.Kind, String)] = [
            (.unsupportedHost, .unsupportedHost, "Mac"),
            (.noDesktopSession, .desktopSessionMissing, "desktop session"),
            (.accessibilityNotGranted(hostApp: "Example Terminal"), .accessibilityNotGranted, "\"Example Terminal\""),
            (.accessibilityNotGranted(hostApp: nil), .accessibilityNotGranted, "the app amoo runs in"),
            (.notInstalled, .deviceHubNotRunning, "Install Xcode"),
            (.multipleCopies(copies), .deviceHubMultipleCopies, "AMOO_DEVICE_HUB_PATH"),
            (.chosenCopyInvalid(path: "/A", reason: .pathMissing), .deviceHubInvalidCopy, "AMOO_DEVICE_HUB_PATH")
        ]
        for (availability, kind, hint) in cases {
            let simulator = FakeFoldableSimulator(hinge: "Closed") { $0.availability = availability }
            let failure = try await failure(of: .opened, on: simulator)

            XCTAssertEqual(failure.kind, kind)
            XCTAssertFalse(failure.acted)
            XCTAssertEqual(failure.observation.known, .closed)
            XCTAssertFalse(failure.observation.settable)
            XCTAssertTrue(failure.recovery.joined().contains(hint), "\(failure.recovery)")
            XCTAssertTrue(failure.message.contains("Nothing was changed"), failure.message)
            XCTAssertEqual(failure.diagnostics.candidates.map(\.path), availability.candidates.map(\.path))
            XCTAssertTrue(simulator.presses.isEmpty)
        }
    }

    func testASessionThatFailsBeforeAPressNamesTheDevice() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed") { $0.sessionError = .deviceNotShown(reason: "no row") }

        let failure = try await failure(of: .opened, on: simulator)

        XCTAssertEqual(failure.kind, .deviceHubDeviceNotShown)
        XCTAssertTrue(failure.message.hasSuffix("no row. Nothing was changed on the device."), failure.message)
        XCTAssertTrue(failure.recovery.joined().contains("SIM-A"), "\(failure.recovery)")
    }

    func testASameNamedBootedSimulatorIsNeverGuessedBetween() async throws {
        let simulator = FakeFoldableSimulator(hinge: "Closed") {
            $0.simulators.append(("SIM-B", "Example Fold", "Booted"))
        }

        let failure = try await failure(of: .opened, on: simulator)

        XCTAssertEqual(failure.kind, .deviceHubNameAmbiguous)
        XCTAssertTrue(simulator.presses.isEmpty)
    }

    func testPhysicalDevicesAndTheMacCannotBeFolded() async {
        let backends: [any IOSHostBackend] = [
            PhysicalDeviceHostBackend(devicectl: MockDeviceCtlRunner()), MacHostBackend(workspace: FakeMacWorkspace())
        ]
        for backend in backends {
            let driver = IOSDriver(companion: MockCompanionClient(), backend: backend, deviceID: "DEVICE-1")
            do {
                _ = try await driver.setPosture(.opened, timeout: nil)
                XCTFail("Only a simulator can be folded")
            } catch let AmooError.unsupportedCapability(key, reason) {
                XCTAssertEqual(key, "device.posture.set")
                XCTAssertTrue(reason.contains("cannot be changed from the host"), reason)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testTheEnvironmentChoosesTheDeviceHubCopy() {
        XCTAssertNil(DeviceHubSupport.chosenApplication(environment: [:]))
        XCTAssertNil(DeviceHubSupport.chosenApplication(environment: ["AMOO_DEVICE_HUB_PATH": ""]))
        let chosen = DeviceHubSupport.controller(environment: ["AMOO_DEVICE_HUB_PATH": "/A/DeviceHub.app"])
        XCTAssertEqual((chosen as? DeviceHubController)?.application, "/A/DeviceHub.app")
    }

    // MARK: - Helpers

    private func set(
        _ posture: DevicePosture,
        on simulator: FakeFoldableSimulator,
        notes: DriverNotes = DriverNotes(),
        timeout: Duration? = nil
    ) async throws -> (PostureChange, [String]) {
        let driver = IOSDriver(companion: MockCompanionClient(), backend: simulator.backend, deviceID: "SIM-A")
        let change = try await DriverNotes.$current.withValue(notes) {
            try await driver.setPosture(posture, timeout: timeout)
        }
        return (change, notes.all)
    }

    private func failure(
        of posture: DevicePosture,
        on simulator: FakeFoldableSimulator,
        notes: DriverNotes = DriverNotes(),
        timeout: Duration? = nil
    ) async throws -> PostureChangeFailure {
        do {
            _ = try await set(posture, on: simulator, notes: notes, timeout: timeout)
        } catch let failure as PostureChangeFailure {
            return failure
        }
        throw AmooError.commandFailed(command: "setPosture", output: "It succeeded.")
    }
}

// swiftlint:enable multiline_arguments large_tuple
