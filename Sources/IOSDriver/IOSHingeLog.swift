import AmooCore
import AmooLogging
import Foundation
import ProcessRunner

/// Reads an iOS simulator's hinge state from SpringBoard's unified log, the deciding source for a
/// simulator's posture.
///
/// SpringBoard writes one Default-level `Sending MagicPose event to client` line, carrying
/// `hingeState:Closed|PartiallyOpen|OpenFlat`, at boot and on every hinge change, and the simulator
/// keeps it since boot. The last line wins. The recent window is read first because it is fast; with
/// no line there, the read widens to the whole boot. A line younger than ``settleWindow`` is read once
/// more, since closing or opening passes through `PartiallyOpen` for a fraction of a second.
///
/// Anything this build cannot read with certainty is an observation that rules nothing out: no line,
/// a line in an unknown format, a failed or timed-out read, or two reads inside the settle window
/// that disagree.
enum IOSHingeLog {
    static let source = "simulator_hinge_log"

    /// Text every hinge line carries; the predicate also pins the process, because without it the
    /// `log` tool's own command line matches.
    static let marker = "Sending MagicPose event to client"
    static let predicate = #"process == "SpringBoard" AND eventMessage CONTAINS "Sending MagicPose event to client""#

    /// The first window read, and its process deadline.
    static let recentWindow = "2m"
    static let recentTimeoutSeconds: TimeInterval = 10
    /// The widened window, from the simulator's boot, and its process deadline.
    static let bootWindow = "boot"
    static let bootTimeoutSeconds: TimeInterval = 30
    /// A line younger than this may be a transient `PartiallyOpen`, so it is read once more.
    static let settleWindow: TimeInterval = 1
    /// Longest log text kept as evidence.
    static let maxEvidenceLength = 200

    /// The time source and the wait between reads, replaceable in tests.
    struct Clock: Sendable {
        let now: @Sendable () -> Date
        let sleep: @Sendable (TimeInterval) async throws -> Void
        /// Log timestamps are written in this zone.
        let timeZone: TimeZone

        static let system = Self(
            now: { Date() },
            sleep: { seconds in try await Task.sleep(for: .seconds(seconds)) },
            timeZone: .current
        )
    }

    /// One parsed hinge line.
    struct Entry: Equatable {
        let time: Date
        /// The timestamp as the log wrote it.
        let timestamp: String
        /// The raw `hingeState:` value.
        let hingeState: String

        /// The posture `hingeState` names, or `nil` for a value outside the three.
        var posture: DevicePosture? {
            switch hingeState {
            case "Closed": .closed
            case "PartiallyOpen": .halfOpened
            case "OpenFlat": .opened
            default: nil
            }
        }
    }

    /// What one log read's last hinge line was.
    enum Line: Equatable {
        case entry(Entry)
        /// No hinge line in the window.
        case missing
        /// A hinge line this build cannot parse, as written (truncated).
        case malformed(String)
    }

    /// The last hinge line in `output` (`log show --style compact`), whose timestamps are in `timeZone`.
    static func lastLine(in output: String, timeZone: TimeZone) -> Line {
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.contains(marker) }) else {
            return .missing
        }
        let text = String(line)
        let timestamp = String(text.prefix(23))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        guard let time = formatter.date(from: timestamp),
              let range = text.range(of: "hingeState:")
        else { return .malformed(truncated(text)) }
        let state = String(text[range.upperBound...].prefix { !$0.isWhitespace })
        guard !state.isEmpty else { return .malformed(truncated(text)) }
        return .entry(Entry(time: time, timestamp: timestamp, hingeState: state))
    }

    /// The simulator's posture from its hinge log. Throws only on cancellation.
    static func read(device: String, simctl: any SimctlRunning, clock: Clock) async throws -> PostureObservation {
        let logger = AmooLogger.forType(Self.self)
        let context = "action=posture device=\(device) source=\(source)"
        logger.debug("Reading hinge log", context: context)
        let first: (line: Line, window: String)
        do {
            first = try await readLine(device: device, simctl: simctl, clock: clock)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.error("Hinge log read failed", error: error, context: context)
            return failed(["error": truncated(describe(error)), "hinge_reads": "1"])
        }
        guard case let .entry(entry) = first.line else {
            return observation(first.line, window: first.window, reads: 1)
        }
        let age = clock.now().timeIntervalSince(entry.time)
        guard age < settleWindow else {
            logger.debug("Hinge log read", context: context + " hinge_state=\(entry.hingeState)")
            return observation(first.line, window: first.window, reads: 1)
        }
        logger.debug("Hinge line inside the settle window; reading again", context: context)
        try await clock.sleep(settleWindow - max(age, 0))
        let second: (line: Line, window: String)
        do {
            second = try await readLine(device: device, simctl: simctl, clock: clock)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.error("Hinge log re-read failed", error: error, context: context)
            return failed(["error": truncated(describe(error)), "hinge_reads": "2"])
        }
        guard case let .entry(settled) = second.line else {
            return observation(second.line, window: second.window, reads: 2)
        }
        if settled.hingeState != entry.hingeState, clock.now().timeIntervalSince(settled.time) < settleWindow {
            logger.info("Hinge state still changing", context: context + " before=\(entry.hingeState)")
            return .undetermined(.transitional, source: source, evidence: evidence(
                for: settled, window: second.window, reads: 2
            ).merging(["hinge_state_before": entry.hingeState]) { _, new in new })
        }
        logger.debug("Hinge log read", context: context + " hinge_state=\(settled.hingeState)")
        return observation(second.line, window: second.window, reads: 2)
    }

    /// The simulator's posture: `hinge` decides, and `displays` (a ``IOSDisplayPosture`` read) is
    /// kept as evidence. ``PostureObservation/activeDisplayStale`` says whether the two disagree; it
    /// is `nil` when either side named no posture.
    static func combining(hinge: PostureObservation, displays: PostureObservation) -> PostureObservation {
        var evidence = hinge.evidence
        for (key, value) in displays.evidence {
            evidence[key == "error" ? "displays_error" : key] = value
        }
        let stale: Bool? = switch (hinge.known, IOSDisplayPosture.activeDisplay(in: displays)) {
        case (nil, _), (_, nil): nil
        case (.closed, .inner), (.halfOpened, .cover), (.opened, .cover): true
        default: false
        }
        return PostureObservation(
            candidates: hinge.candidates,
            indeterminacy: hinge.indeterminacy,
            source: source,
            evidence: evidence,
            activeDisplayStale: stale
        )
    }

    /// The recent window, then the whole boot when the recent one has no hinge line.
    private static func readLine(
        device: String,
        simctl: any SimctlRunning,
        clock: Clock
    ) async throws -> (line: Line, window: String) {
        let recent = try await simctl.showLog(
            device: device, predicate: predicate, last: recentWindow, timeoutSeconds: recentTimeoutSeconds
        )
        let line = lastLine(in: recent, timeZone: clock.timeZone)
        guard line == .missing else { return (line, recentWindow) }
        let sinceBoot = try await simctl.showLog(
            device: device, predicate: predicate, last: bootWindow, timeoutSeconds: bootTimeoutSeconds
        )
        return (lastLine(in: sinceBoot, timeZone: clock.timeZone), bootWindow)
    }

    private static func observation(_ line: Line, window: String, reads: Int) -> PostureObservation {
        switch line {
        case let .entry(entry):
            let evidence = evidence(for: entry, window: window, reads: reads)
            guard let posture = entry.posture else {
                return .undetermined(.unrecognizedState, source: source, evidence: evidence)
            }
            return .determined(posture, source: source, evidence: evidence)
        case .missing:
            return failed([
                "error": "SpringBoard logged no hinge state since the simulator booted",
                "hinge_line": "missing",
                "hinge_read_window": window,
                "hinge_reads": String(reads)
            ])
        case let .malformed(text):
            return failed([
                "error": "The hinge line is not in a format this build reads",
                "hinge_line": text,
                "hinge_read_window": window,
                "hinge_reads": String(reads)
            ])
        }
    }

    private static func evidence(for entry: Entry, window: String, reads: Int) -> [String: String] {
        [
            "hinge_state": entry.hingeState,
            "hinge_line_time": entry.timestamp,
            "hinge_read_window": window,
            "hinge_reads": String(reads)
        ]
    }

    private static func failed(_ evidence: [String: String]) -> PostureObservation {
        .undetermined(.readFailed, source: source, evidence: evidence)
    }

    private static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }

    private static func truncated(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return flat.count > maxEvidenceLength ? String(flat.prefix(maxEvidenceLength - 1)) + "…" : flat
    }
}
