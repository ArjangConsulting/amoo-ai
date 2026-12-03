import AmooCore
@testable import AmooTools
import XCTest

/// On Android, a read taken while text streams in can fail with "Accessibility hierarchy changed
/// during capture". `tap_element` ended at once on it and reported `dispatch_status: unknown`, so a
/// caller could not tell whether the tap had landed.
final class TapCaptureRaceTests: XCTestCase {
    private let arguments = ["label": "Send", "check_hittable": "false", "check_effect": "false"]

    func testAReadThatRacedAChangingTreeIsRetriedAndTheTapIsSentOnce() async {
        let driver = RacingDriver(races: 2)
        let result = await DriverToolExecutor(driver: driver).execute(toolName: "tap_element", arguments: arguments)
        XCTAssertFalse(result.isError, result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, 1)
    }

    func testARaceThatOutlastsTheTimeoutIsReportedAsNotDispatched() async {
        let driver = RacingDriver(races: .max)
        var arguments = arguments
        arguments["timeout_ms"] = "600"
        let result = await DriverToolExecutor(driver: driver).execute(toolName: "tap_element", arguments: arguments)
        let fields = result.structuredContent?.objectValue
        XCTAssertTrue(result.isError)
        XCTAssertEqual(fields?["dispatch_status"], .string("not_dispatched"), result.content)
        XCTAssertEqual(fields?["last_successful_stage"], .string("request_received"))
        XCTAssertFalse(result.content.contains("dispatch/application is unknown"), result.content)
        XCTAssertTrue(result.content.contains("hierarchy changed during capture"), result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, 0)
        let reads = await driver.reads
        XCTAssertGreaterThan(reads, 1, "retried until the timeout")
    }

    /// A raced read partway through the look retries it within the same `timeout_ms`, rather than
    /// starting a fresh one: an absent target took 7.5 seconds on a 5-second budget. The budget leaves
    /// the race well inside the look on a slow machine; at 800 ms CI's coverage build reached it only
    /// after the deadline, so the race itself was the last word.
    func testARaceDuringTheLookKeepsTheOriginalTimeout() async {
        let driver = RacingDriver(races: 1, missesBeforeRace: 2, matches: false)
        var arguments = arguments
        arguments["timeout_ms"] = "2000"
        let clock = ContinuousClock()
        let started = clock.now
        let result = await DriverToolExecutor(driver: driver).execute(toolName: "tap_element", arguments: arguments)
        let elapsed = started.duration(to: clock.now)
        XCTAssertTrue(result.isError)
        // Usually a miss; on a starved runner the race can be the read that meets the deadline, and is
        // then rightly the last word. Either way the time bound below is what this test is for.
        let missed = result.structuredContent?.objectValue?["code"] == .string("element_not_found")
        XCTAssertTrue(missed || result.content.contains("hierarchy changed during capture"), result.content)
        let taps = await driver.taps
        XCTAssertEqual(taps, 0)
        let run = result.structuredContent?.objectValue?["stage_ms"]?.objectValue?["run"]?.intValue ?? .max
        XCTAssertLessThan(run, 2400, "the look ends near timeout_ms, not timeout_ms after the race")
        XCTAssertLessThan(elapsed, .milliseconds(6000))
    }

    /// A read that outlasts the deadline (an Android tree during video playback never goes idle) says
    /// so: the look, the read still in flight and how many reads completed, not only `run`.
    func testADeadlineThatCutsOffAReadSaysWhereTheTimeWent() async {
        let driver = RacingDriver(races: 0, missesBeforeRace: 1, matches: false, hangAfterReads: 1)
        var arguments = arguments
        arguments["timeout_ms"] = "600"
        let result = await DriverToolExecutor(driver: driver).execute(toolName: "tap_element", arguments: arguments)
        let fields = result.structuredContent?.objectValue ?? [:]
        XCTAssertEqual(fields["code"], .string("deadline_exceeded"), result.content)
        XCTAssertEqual(fields["dispatch_status"], .string("not_dispatched"))
        XCTAssertEqual(fields["resolve_reads"], .int(1))
        XCTAssertEqual(fields["deadline_stage"], .string("resolve"))
        let stages = fields["stage_ms"]?.objectValue ?? [:]
        XCTAssertNotNil(stages["resolve"], "\(stages)")
        XCTAssertGreaterThan(stages["read_in_flight"]?.intValue ?? 0, 100, "\(stages)")
        XCTAssertNotNil(stages["run"], "\(stages)")
    }
}

private actor RacingDriver: PlatformDriver {
    private var races: Int
    /// Reads that find nothing before the first race.
    private var missesBeforeRace: Int
    /// Whether the target is there once the races are over.
    private let matches: Bool
    private(set) var reads = 0
    private(set) var taps = 0

    /// Reads after which every read hangs, as one waiting for a tree that never goes idle does.
    private let hangAfterReads: Int

    init(races: Int, missesBeforeRace: Int = 0, matches: Bool = true, hangAfterReads: Int = .max) {
        self.races = races
        self.missesBeforeRace = missesBeforeRace
        self.matches = matches
        self.hangAfterReads = hangAfterReads
    }

    func findElements(_ selector: ElementSelector) async throws -> [ElementInfo] {
        try await findElements(selector, appID: nil)
    }

    func findElements(_: ElementSelector, appID _: String?) async throws -> [ElementInfo] {
        reads += 1
        if reads > hangAfterReads {
            try await Task.sleep(for: .seconds(5))
        }
        if missesBeforeRace > 0 {
            missesBeforeRace -= 1
            return []
        }
        if races > 0 {
            races -= 1
            throw AmooError.commandFailed(
                command: "findElements", output: "unknown: \"Accessibility hierarchy changed during capture\""
            )
        }
        guard matches else { return [] }
        return [ElementInfo(id: "", label: "Send", type: .button, frame: Rect(x: 0, y: 0, width: 100, height: 40))]
    }

    func tap(at _: Point) async throws {
        taps += 1
    }

    func currentApp() async throws -> CurrentApp {
        CurrentApp(bundleID: "com.example.app", targetBundleID: "com.example.app")
    }
}
