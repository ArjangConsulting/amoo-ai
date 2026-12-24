import AmooCore
import AmooTools
@testable import CLI
import Foundation
import TestCommons
import XCTest

/// A signal used to kill `amoo flow` where it stood: no `flow_end`, no `terminate_app_at_end`, no
/// `report.json`. These interrupt a run in this process; ``FlowSignalProcessTests`` signals a real one.
final class FlowInterruptionTests: XCTestCase {
    /// Interrupts the run when it is called with `verb`, then answers.
    private actor Invoker: FlowExtensionInvoking {
        private(set) var calls: [(verb: String, request: [String: Value])] = []
        private let interruptingAt: String?
        private let interruption: FlowInterruption

        init(interruptingAt verb: String? = nil, _ interruption: FlowInterruption) {
            interruptingAt = verb
            self.interruption = interruption
        }

        func invoke(prefix _: String, verb: String, request: Value, timeout _: Swift.Duration) async throws -> Value {
            calls.append((verb, request.objectValue ?? [:]))
            if verb == interruptingAt {
                interruption.interrupt(by: .terminate)
                try await Task.sleep(for: .milliseconds(100))
            }
            return .object([
                "protocol": .int(1), "ok": .bool(true), "description": .string("A stub."),
                "steps": describedSteps(["check"])
            ])
        }
    }

    /// Interrupts the run during `tool`, which then works until it is cancelled.
    private actor Executor: ToolExecutor {
        private(set) var tools: [String] = []
        private let interruptingAt: String?
        private let interruption: FlowInterruption

        init(interruptingAt tool: String? = nil, _ interruption: FlowInterruption) {
            interruptingAt = tool
            self.interruption = interruption
        }

        func execute(toolName: String, arguments _: [String: String]) async -> ToolResult {
            tools.append(toolName)
            guard toolName == interruptingAt else {
                return toolName == "assert_visible" ? .error("not there") : .success("ok")
            }
            interruption.interrupt(by: .interrupt)
            do {
                try await Task.sleep(for: .seconds(60))
                return .success("ran to its end")
            } catch {
                return .error("cancelled")
            }
        }
    }

    private func run(
        _ json: String,
        executor: Executor,
        invoker: Invoker,
        interruption: FlowInterruption
    ) async throws -> FlowRunResult {
        var context = FlowRunContext(environment: [:])
        context.interruption = interruption
        context.screenshotCapture = .off
        context.extensions = FlowExtensionSession(invoker: invoker, run: FlowExtensionRun(id: "run-1", platform: "ios"))
        return try await runFlowSteps(
            JSONDecoder().decode(TestFlow.self, from: Data(json.utf8)), executor: executor, context: context
        )
    }

    func testAnInterruptedLaunchStillEndsTheAppAndTheExtension() async throws {
        let interruption = FlowInterruption()
        let executor = Executor(interruptingAt: "device_launch_app", interruption)
        let invoker = Invoker(interruption)

        let flow = """
        { "platform": "ios", "extensions": ["mock"], "terminate_app_at_end": true, "steps": [
          { "tool": "press_back" },
          { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" }, "optional": true },
          { "tool": "press_back", "repeat": 3 } ] }
        """

        let result = try await run(flow, executor: executor, invoker: invoker, interruption: interruption)

        let tools = await executor.tools
        XCTAssertEqual(tools, ["press_back", "device_launch_app", "device_terminate_app"])
        XCTAssertEqual(result.steps.map(\.status), ["passed", "unknown"])
        XCTAssertEqual(result.verdict, .unknown)
        XCTAssertEqual(result.verdictReason, "interrupted")
        XCTAssertEqual(result.notRun, 3)
        XCTAssertTrue(result.stopped)
        let end = await invoker.calls.last
        XCTAssertEqual(end?.verb, "flow_end")
        XCTAssertEqual(end?.request["verdict"], .string("unknown"))
        XCTAssertEqual(end?.request["app_terminated"], .bool(true))
    }

    func testAnEarlierFailureStillDecidesTheVerdict() async throws {
        let interruption = FlowInterruption()

        let result = try await run(
            """
            { "platform": "ios", "extensions": ["mock"], "on_error": "continue", "steps": [
              { "tool": "assert_visible", "arguments": { "id": "a" } }, { "tool": "press_back" }, { "tool": "tap" } ] }
            """,
            executor: Executor(interruptingAt: "press_back", interruption),
            invoker: Invoker(interruption),
            interruption: interruption
        )

        XCTAssertEqual(result.verdict, .fail)
        XCTAssertNotEqual(result.verdictReason, "interrupted")
        XCTAssertEqual(result.failed, 1)
        XCTAssertEqual(result.notRun, 1)
    }

    /// One cut off mid-reply would leave what it opened with nobody to end it.
    func testAFlowStartInFlightIsLetFinishAndThenEnded() async throws {
        let interruption = FlowInterruption()
        let executor = Executor(interruption)
        let invoker = Invoker(interruptingAt: "flow_start", interruption)

        let flow = """
        { "platform": "ios", "extensions": ["mock", "flags"], "steps": [ { "tool": "press_back", "repeat": 2 } ] }
        """

        let result = try await run(flow, executor: executor, invoker: invoker, interruption: interruption)

        let verbs = await invoker.calls.map(\.verb)
        XCTAssertEqual(verbs, ["describe", "flow_start", "flow_end"])
        let tools = await executor.tools
        XCTAssertEqual(tools, [])
        XCTAssertEqual(result.verdict, .unknown)
        XCTAssertEqual(result.verdictReason, "interrupted")
        XCTAssertEqual(result.notRun, 2)
        XCTAssertEqual(result.failed, 0)
    }

    func testASignalAfterTheLastStepKeepsTheVerdict() async throws {
        let interruption = FlowInterruption()

        var result = try await run(
            #"{ "platform": "ios", "extensions": ["mock"], "steps": [ { "tool": "press_back" } ] }"#,
            executor: Executor(interruption),
            invoker: Invoker(interruptingAt: "flow_end", interruption),
            interruption: interruption
        )
        result.note(interruption.signal)

        XCTAssertEqual(result.verdict, .pass)
        XCTAssertEqual(result.teardown, [])
        XCTAssertEqual(result.message, "Interrupted by SIGTERM.")
    }

    func testARunInterruptedBeforeStepOneIsReportedAsUnknown() throws {
        let scratch = try makeScratchDirectory()
        let attempt = FlowRunAttempt(path: "a.amoo.json", overrides: FlowOverrides(outputDirectory: scratch.url.path))

        let outcome = attempt.failed(FlowInterrupted(), interruptedBy: .terminate)

        XCTAssertTrue(outcome.output.hasSuffix("Verdict: UNKNOWN (interrupted): no step ran"), outcome.output)
        let report = try flowReport(in: scratch.url)
        XCTAssertEqual(report["verdict"] as? String, "unknown")
        XCTAssertEqual(report["verdict_reason"] as? String, "interrupted")
        XCTAssertEqual(report["message"] as? String, "Interrupted by SIGTERM.")
        XCTAssertEqual(report["failed"] as? Int, 0)
        XCTAssertEqual(report["stopped"] as? Bool, true)
    }

    func testWorkThatIgnoresCancellationIsLeftBehind() async throws {
        let interruption = FlowInterruption()
        interruption.interrupt(by: .terminate)
        let started = ContinuousClock.now

        do {
            try await interruption.limited(to: .milliseconds(200)) {
                await withCheckedContinuation { continuation in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 5) { continuation.resume() }
                }
            }
            XCTFail("It was waited for.")
        } catch {
            XCTAssertTrue(error is FlowInterrupted, "\(error)")
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(4))
    }

    func testCallsShareTheTimeThatIsLeft() {
        let interruption = FlowInterruption()

        XCTAssertEqual(interruption.share(of: .seconds(6), among: 2), .seconds(3))
        XCTAssertEqual(interruption.share(of: .seconds(6), among: 1), .seconds(6))
    }
}

/// Signals a real `amoo flow` process. The flow needs no device: its platform is macOS and its steps
/// belong to an extension.
final class FlowSignalProcessTests: XCTestCase {
    private struct Run {
        var process: Process
        var directory: URL

        var stderr: String {
            (try? String(contentsOf: directory.appending(path: "stderr"), encoding: .utf8)) ?? ""
        }

        /// How often the process a hanging extension left working has reported in.
        var beats: Int {
            (try? Data(contentsOf: directory.appending(path: "beats")).count) ?? 0
        }

        /// The verbs the extension was called with so far.
        var verbs: [String] {
            let log = try? String(contentsOf: directory.appending(path: "verbs"), encoding: .utf8)
            return log?.split(separator: "\n").map(String.init) ?? []
        }

        func send(_ signal: Int32) {
            kill(process.processIdentifier, signal)
        }
    }

    /// The executable SwiftPM builds next to the test bundle.
    private func amooExecutable() throws -> URL {
        let bundle = Bundle(for: Self.self).bundleURL
        let candidates = [bundle, bundle.deletingLastPathComponent()].map { $0.appending(path: "amoo") }
        guard let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw XCTSkip("No amoo executable next to \(bundle.path).")
        }
        return found
    }

    /// Starts a flow whose first step hangs, and whose `flow_end` does too with `hangingEnd`. Whatever hangs
    /// reports in ten times a second from a process of its own, for 30 seconds at most.
    private func start(hangingEnd: Bool = false, output: FileHandle = .nullDevice) throws -> Run {
        let directory = try makeScratchDirectory().url
        let program = directory.appending(path: "amoo-ext-mock")
        try """
        #!/bin/sh
        hang() {
          sh -c 'for i in $(seq 300); do printf . >> "$0"; sleep 0.1; done' "\(directory.path)/beats"
        }
        cat > /dev/null
        echo "$1" >> "\(directory.path)/verbs"
        case "$1" in
          describe) echo '{"protocol":1,"description":"A stub.","steps":[{"name":"check","description":"Checks."}]}' ;;
          step) hang ;;
          flow_end) \(hangingEnd ? "hang" : #"echo '{"protocol":1,"ok":true,"message":"released"}'"#) ;;
          *) echo '{"protocol":1,"ok":true}' ;;
        esac
        """.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let flow = directory.appending(path: "flow.amoo.json")
        try #"{ "platform": "macos", "steps": [ { "tool": "mock.check" }, { "tool": "mock.check" } ] }"#
            .write(to: flow, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = try amooExecutable()
        process.arguments = ["flow", flow.path, "--output-dir", directory.path]
        var environment = ProcessInfo.processInfo.environment
        environment["AMOO_EXTENSION_PATH"] = directory.path
        environment["AMOO_RUNTIME_DIR"] = directory.appending(path: "runtimes").path
        environment["AMOO_SESSIONS_DIR"] = directory.appending(path: "sessions").path
        environment["AMOO_RUNTIME_ID"] = nil
        process.environment = environment
        process.standardOutput = output
        let errors = directory.appending(path: "stderr")
        try Data().write(to: errors)
        process.standardError = try FileHandle(forWritingTo: errors)
        try process.run()
        addTeardownBlock {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        return Run(process: process, directory: directory)
    }

    private func wait(for verb: String, in run: Run) async throws {
        _ = try await waitUntil(timeout: .seconds(30)) { run.verbs.contains(verb) } matching: { $0 }
    }

    /// Waits for the exit and returns how long it took.
    private func exit(of run: Run) async throws -> Swift.Duration {
        let started = ContinuousClock.now
        _ = try await waitUntil(timeout: .seconds(20)) { run.process.isRunning } matching: { !$0 }
        return ContinuousClock.now - started
    }

    /// Fails when anything the run started still works after it.
    private func assertNothingLeftRunning(_ run: Run) async throws {
        let beats = run.beats
        XCTAssertGreaterThan(beats, 0, "Nothing hung.")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(run.beats, beats, "A process outlived the run.")
    }

    private func assertInterrupted(_ run: Run, by signal: String) throws {
        let report = try flowReport(in: run.directory)
        XCTAssertEqual(report["verdict"] as? String, "unknown")
        XCTAssertEqual(report["verdict_reason"] as? String, "interrupted")
        XCTAssertEqual(report["message"] as? String, "Interrupted by \(signal).")
        XCTAssertEqual(report["unknown"] as? Int, 1)
        XCTAssertEqual(report["not_run"] as? Int, 1)
        XCTAssertEqual(run.verbs, ["describe", "flow_start", "step", "flow_end"])
    }

    func testSIGTERMEndsTheExtensionAndWritesTheReport() async throws {
        let run = try start()
        try await wait(for: "step", in: run)

        run.send(SIGTERM)
        _ = try await exit(of: run)

        XCTAssertEqual(run.process.terminationReason, .exit)
        XCTAssertEqual(run.process.terminationStatus, 143)
        try assertInterrupted(run, by: "SIGTERM")
    }

    /// `timeout` and wrappers that forward Ctrl-C deliver one request twice.
    func testASignalDeliveredTwiceAtOnceIsOneSignal() async throws {
        let run = try start()
        try await wait(for: "step", in: run)

        run.send(SIGINT)
        run.send(SIGINT)
        _ = try await exit(of: run)

        XCTAssertEqual(run.process.terminationReason, .exit)
        XCTAssertEqual(run.process.terminationStatus, 130)
        try assertInterrupted(run, by: "SIGINT")
    }

    func testAHungExtensionDoesNotKeepTheProcessAlive() async throws {
        let run = try start(hangingEnd: true)
        try await wait(for: "step", in: run)

        run.send(SIGTERM)
        let took = try await exit(of: run)

        XCTAssertEqual(run.process.terminationStatus, 143)
        XCTAssertLessThan(took, .seconds(12))
        try assertInterrupted(run, by: "SIGTERM")
        let teardown = try XCTUnwrap(flowReport(in: run.directory)["teardown"] as? [[String: Any]])
        XCTAssertEqual(teardown.first?["ok"] as? Bool, false)
        XCTAssertFalse(run.stderr.contains("before its report was written"), run.stderr)
        try await assertNothingLeftRunning(run)
    }

    /// Starts a run whose `flow_end` hangs and sends it `signals`, each far enough apart to count.
    private func interruptedRun(by signals: [Int32]) async throws -> Run {
        let run = try start(hangingEnd: true)
        try await wait(for: "step", in: run)
        for (index, signal) in signals.enumerated() {
            if index > 0 {
                try await wait(for: "flow_end", in: run)
                try await Task.sleep(for: FlowInterruption.repeatWindow + .milliseconds(200))
            }
            run.send(signal)
        }
        return run
    }

    func testTheSameSignalAgainExitsAtOnce() async throws {
        for (signals, name, status) in [
            ([SIGINT, SIGINT], "SIGINT", Int32(130)),
            ([SIGTERM, SIGTERM], "SIGTERM", 143),
            ([SIGINT, SIGTERM, SIGINT], "SIGINT", 130)
        ] {
            let run = try await interruptedRun(by: signals)
            let took = try await exit(of: run)

            XCTAssertEqual(run.process.terminationReason, .exit)
            XCTAssertEqual(run.process.terminationStatus, status)
            XCTAssertLessThan(took, .seconds(3))
            XCTAssertThrowsError(try flowReport(in: run.directory))
            XCTAssertEqual(
                run.stderr.split(separator: "\n").filter { $0.hasPrefix("amoo: ") },
                ["amoo: \(name) ended the flow at once, before its report was written."]
            )
            try await assertNothingLeftRunning(run)
        }
    }

    /// The hung `flow_end` is given up on at its own limit, and the first signal names the run's end.
    func testADifferentSignalLetsTheCleanupFinish() async throws {
        for (signals, name, status) in [
            ([SIGINT, SIGTERM], "SIGINT", Int32(130)), ([SIGTERM, SIGINT], "SIGTERM", 143)
        ] {
            let run = try await interruptedRun(by: signals)
            let took = try await exit(of: run)

            XCTAssertEqual(run.process.terminationReason, .exit)
            XCTAssertEqual(run.process.terminationStatus, status)
            XCTAssertGreaterThan(took, .seconds(3))
            XCTAssertLessThan(took, .seconds(12))
            try assertInterrupted(run, by: name)
            XCTAssertFalse(run.stderr.contains("before its report was written"), run.stderr)
            try await assertNothingLeftRunning(run)
        }
    }

    /// A caller that stopped reading stdout blocks the last print, which no cancellation reaches.
    func testAStuckProcessExitsOnItsOwnAndDoesNotDisownItsReport() async throws {
        let unread = Pipe()
        let output = unread.fileHandleForWriting
        let flags = fcntl(output.fileDescriptor, F_GETFL)
        _ = fcntl(output.fileDescriptor, F_SETFL, flags | O_NONBLOCK)
        while write(output.fileDescriptor, "x", 1) == 1 {}
        _ = fcntl(output.fileDescriptor, F_SETFL, flags)
        let run = try start(output: output)
        try await wait(for: "step", in: run)

        run.send(SIGTERM)
        let took = try await exit(of: run)

        XCTAssertEqual(run.process.terminationStatus, 143)
        XCTAssertGreaterThan(took, .seconds(8))
        XCTAssertLessThan(took, .seconds(12))
        try assertInterrupted(run, by: "SIGTERM")
        XCTAssertFalse(run.stderr.contains("before its report was written"), run.stderr)
        withExtendedLifetime(unread) {}
    }
}

private func flowReport(in directory: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: directory.appending(path: "report.json"))
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
}
