import AmooCore
import Foundation
@testable import IOSDriver
import ProcessRunner
import XCTest

/// The simulator hinge-log read that decides an iOS simulator's posture: the line parser, the
/// widening to the whole boot, the settle re-read, and every case that must stay unknown.
final class IOSHingeLogTests: XCTestCase {
    // MARK: - Parser

    func testEachHingeStateMapsToItsPosture() {
        let cases: [(String, DevicePosture)] = [
            ("Closed", .closed), ("PartiallyOpen", .halfOpened), ("OpenFlat", .opened)
        ]
        for (state, posture) in cases {
            let line = IOSHingeLog.lastLine(in: Self.log([Self.line(state)]), timeZone: Self.utc)
            guard case let .entry(entry) = line else {
                XCTFail("\(state): \(line)")
                continue
            }
            XCTAssertEqual(entry.hingeState, state)
            XCTAssertEqual(entry.posture, posture, state)
            XCTAssertEqual(entry.timestamp, "2026-12-18 23:47:17.511")
            XCTAssertEqual(entry.time, Self.time("2026-12-18 23:47:17.511"))
        }
    }

    func testTheLastLineWins() {
        let output = Self.log([
            Self.line("OpenFlat", at: "2026-12-18 23:40:00.000"),
            Self.line("PartiallyOpen", at: "2026-12-18 23:45:00.000"),
            Self.line("Closed", at: "2026-12-18 23:47:17.511")
        ])
        guard case let .entry(entry) = IOSHingeLog.lastLine(in: output, timeZone: Self.utc) else {
            return XCTFail("expected an entry")
        }
        XCTAssertEqual(entry.posture, .closed)
    }

    func testHeaderOnlyOrEmptyOutputHasNoLine() {
        XCTAssertEqual(IOSHingeLog.lastLine(in: Self.log([]), timeZone: Self.utc), .missing)
        XCTAssertEqual(IOSHingeLog.lastLine(in: "", timeZone: Self.utc), .missing)
    }

    func testMalformedLinesAreNotGuessed() {
        let lines = [
            "garbage Sending MagicPose event to client: CMMagicPoseEvent hingeState:Closed",
            "2026-12-18 23:47:17.511 Df SpringBoard[1:2] Sending MagicPose event to client: CMMagicPoseEvent",
            "2026-12-18 23:47:17.511 Df SpringBoard[1:2] Sending MagicPose event to client: hingeState: tabletop"
        ]
        for text in lines {
            let line = IOSHingeLog.lastLine(in: Self.log([text]), timeZone: Self.utc)
            guard case .malformed = line else {
                XCTFail("\(text): \(line)")
                continue
            }
        }
    }

    // MARK: - Read

    func testAReadSettledLongAgoIsKnownFromTheRecentWindow() async throws {
        let simctl = MockSimctlRunner()
        await simctl.setLogAnswers([.success(Self.log([Self.line("PartiallyOpen")]))])

        let observation = try await IOSHingeLog.read(device: "SIM-A", simctl: simctl, clock: Self.clock())

        XCTAssertEqual(observation.known, .halfOpened)
        XCTAssertEqual(observation.source, "simulator_hinge_log")
        XCTAssertEqual(observation.evidence["hinge_state"], "PartiallyOpen")
        XCTAssertEqual(observation.evidence["hinge_read_window"], "2m")
        XCTAssertEqual(observation.evidence["hinge_reads"], "1")
        let reads = await simctl.logReads()
        XCTAssertEqual(reads.map(\.last), ["2m"])
        XCTAssertEqual(reads.map(\.timeoutSeconds), [10])
        XCTAssertEqual(reads.map(\.device), ["SIM-A"])
    }

    func testAnEmptyRecentWindowWidensToTheBoot() async throws {
        let simctl = MockSimctlRunner()
        await simctl.setLogAnswers([.success(Self.log([])), .success(Self.log([Self.line("Closed")]))])

        let observation = try await IOSHingeLog.read(device: "SIM-A", simctl: simctl, clock: Self.clock())

        XCTAssertEqual(observation.known, .closed)
        XCTAssertEqual(observation.evidence["hinge_read_window"], "boot")
        let reads = await simctl.logReads()
        XCTAssertEqual(reads.map(\.last), ["2m", "boot"])
        XCTAssertEqual(reads.map(\.timeoutSeconds), [10, 30])
    }

    func testNoLineSinceBootIsUnknown() async throws {
        let simctl = MockSimctlRunner()
        await simctl.setLogAnswers([.success(Self.log([])), .success(Self.log([]))])

        let observation = try await IOSHingeLog.read(device: "SIM-A", simctl: simctl, clock: Self.clock())

        XCTAssertNil(observation.known)
        XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases))
        XCTAssertEqual(observation.indeterminacy, .readFailed)
        XCTAssertEqual(observation.evidence["hinge_line"], "missing")
    }

    func testAMalformedLineIsUnknownAndKeepsTheLine() async throws {
        let simctl = MockSimctlRunner()
        let text = "2026-12-18 23:47:17.511 Df SpringBoard[1:2] Sending MagicPose event to client: CMMagicPoseEvent"
        await simctl.setLogAnswers([.success(Self.log([text]))])

        let observation = try await IOSHingeLog.read(device: "SIM-A", simctl: simctl, clock: Self.clock())

        XCTAssertNil(observation.known)
        XCTAssertEqual(observation.indeterminacy, .readFailed)
        XCTAssertTrue(observation.evidence["hinge_line"]?.contains("MagicPose") == true)
    }

    func testAnUnknownHingeValueIsUnrecognized() async throws {
        let simctl = MockSimctlRunner()
        await simctl.setLogAnswers([.success(Self.log([Self.line("Ambiguous")]))])

        let observation = try await IOSHingeLog.read(device: "SIM-A", simctl: simctl, clock: Self.clock())

        XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases))
        XCTAssertEqual(observation.indeterminacy, .unrecognizedState)
        XCTAssertEqual(observation.evidence["hinge_state"], "Ambiguous")
    }

    func testATimedOutReadIsUnknownNotAnError() async throws {
        let simctl = MockSimctlRunner()
        await simctl.setLogAnswers([
            .failure(ProcessRunnerError.deviceUnresponsive(operation: "simctl spawn log show", seconds: 10))
        ])

        let observation = try await IOSHingeLog.read(device: "SIM-A", simctl: simctl, clock: Self.clock())

        XCTAssertNil(observation.known)
        XCTAssertEqual(observation.indeterminacy, .readFailed)
        XCTAssertTrue(observation.evidence["error"]?.contains("did not respond") == true, "\(observation.evidence)")
    }

    func testCancellationPropagates() async {
        let simctl = MockSimctlRunner()
        await simctl.setLogAnswers([.failure(CancellationError())])
        do {
            _ = try await IOSHingeLog.read(device: "SIM-A", simctl: simctl, clock: Self.clock())
            XCTFail("Cancellation must propagate")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testAFreshLineIsReadOnceMoreAndKeptWhenItHolds() async throws {
        let simctl = MockSimctlRunner()
        let fresh = Self.line("OpenFlat", at: "2026-12-18 23:47:19.700")
        await simctl.setLogAnswers([.success(Self.log([fresh])), .success(Self.log([fresh]))])
        let sleeps = SleepLog()

        let observation = try await IOSHingeLog.read(
            device: "SIM-A", simctl: simctl, clock: Self.clock(now: "2026-12-18 23:47:20.000", sleeps: sleeps)
        )

        XCTAssertEqual(observation.known, .opened)
        XCTAssertEqual(observation.evidence["hinge_reads"], "2")
        let waited = await sleeps.durations
        XCTAssertEqual(waited.count, 1)
        XCTAssertEqual(try XCTUnwrap(waited.first), 0.7, accuracy: 0.001)
    }

    func testTwoFreshReadsThatDisagreeAreTransitional() async throws {
        let simctl = MockSimctlRunner()
        await simctl.setLogAnswers([
            .success(Self.log([Self.line("PartiallyOpen", at: "2026-12-18 23:47:19.800")])),
            .success(Self.log([Self.line("Closed", at: "2026-12-18 23:47:19.950")]))
        ])

        let observation = try await IOSHingeLog.read(
            device: "SIM-A", simctl: simctl, clock: Self.clock(now: "2026-12-18 23:47:20.000")
        )

        XCTAssertNil(observation.known)
        XCTAssertEqual(observation.indeterminacy, .transitional)
        XCTAssertEqual(observation.evidence["hinge_state_before"], "PartiallyOpen")
        XCTAssertEqual(observation.evidence["hinge_state"], "Closed")
    }

    func testAFreshTransientStateThatSettledIsTheSettledPosture() async throws {
        let simctl = MockSimctlRunner()
        await simctl.setLogAnswers([
            .success(Self.log([Self.line("PartiallyOpen", at: "2026-12-18 23:47:19.800")])),
            .success(Self.log([Self.line("Closed", at: "2026-12-18 23:47:18.000")]))
        ])

        let observation = try await IOSHingeLog.read(
            device: "SIM-A", simctl: simctl, clock: Self.clock(now: "2026-12-18 23:47:20.000")
        )

        XCTAssertEqual(observation.known, .closed)
    }

    // MARK: - Fixtures

    static let utc = TimeZone(identifier: "UTC") ?? .current

    static func time(_ text: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = utc
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter.date(from: text) ?? Date(timeIntervalSince1970: 0)
    }

    /// A hinge line as `log show --style compact` writes it.
    static func line(_ state: String, at timestamp: String = "2026-12-18 23:47:17.511") -> String {
        "\(timestamp) Df SpringBoard[81538:1352d8d] [com.apple.locationd.Motion:DeviceState]"
            + " [defaultInit_SpringBoard:4C3] Sending MagicPose event to client: CMMagicPoseEvent"
            + " deviceOrientation:Portrait outerDisplayOrientation:Portrait innerDisplayOrientation:Ambiguous"
            + " hingeState:\(state) tabletopPose:Ambiguous"
    }

    /// `log show` output: its header, then `lines`.
    static func log(_ lines: [String]) -> String {
        (["Timestamp               Ty Process[PID:TID]"] + lines).joined(separator: "\n") + "\n"
    }

    /// A clock fixed at `now` (UTC) that records each wait instead of sleeping.
    static func clock(now: String = "2026-12-18 23:50:00.000", sleeps: SleepLog = SleepLog()) -> IOSHingeLog.Clock {
        let date = time(now)
        return IOSHingeLog.Clock(now: { date }, sleep: { await sleeps.append($0) }, timeZone: utc)
    }
}

/// The waits a test clock was asked for.
actor SleepLog {
    private(set) var durations: [TimeInterval] = []

    func append(_ seconds: TimeInterval) {
        durations.append(seconds)
    }
}
