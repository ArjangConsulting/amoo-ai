import AmooCore
import AmooTools
@testable import CLI
import Foundation
import TestCommons
import XCTest

/// A signal must not cost a run its video: neither an extension that hangs at `flow_end` nor a recorder
/// that was still starting may leave one unsaved.
final class FlowRecordingInterruptionTests: XCTestCase {
    /// A device whose recorder takes a second to start, whatever its caller does, and two to finalize.
    private actor RecordingDriver: PlatformDriver {
        private(set) var recorders = 0
        private let interruptingAtStart: Bool
        private let interruption: FlowInterruption

        init(interruptingAtStart: Bool = false, _ interruption: FlowInterruption) {
            self.interruptingAtStart = interruptingAtStart
            self.interruption = interruption
        }

        func deviceInfo() async throws -> DeviceInfo {
            DeviceInfo(id: "phone", name: "Phone", platform: .ios, osVersion: "test", state: .booted)
        }

        func pressBack() async throws {
            interruption.interrupt(by: .terminate)
            try await Task.sleep(for: .seconds(60))
        }

        func startRecording() async throws -> RecordingSession {
            if interruptingAtStart {
                interruption.interrupt(by: .terminate)
                await uncancellableWork(seconds: 1)
            }
            recorders += 1
            return RecordingSession(id: "rec", deviceID: "phone")
        }

        func stopRecording(sessionID _: String) async throws -> String {
            await uncancellableWork(seconds: 2)
            recorders -= 1
            let path = NSTemporaryDirectory() + "flow-recording-\(UUID().uuidString).mov"
            try Data("video".utf8).write(to: URL(fileURLWithPath: path))
            return path
        }

        private func uncancellableWork(seconds: Double) async {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { continuation.resume() }
            }
        }
    }

    /// Answers every verb but `flow_end`, which hangs.
    private struct HangingInvoker: FlowExtensionInvoking {
        func invoke(prefix _: String, verb: String, request _: Value, timeout _: Swift.Duration) async throws -> Value {
            if verb == "flow_end" {
                try await Task.sleep(for: .seconds(60))
            }
            return .object([
                "protocol": .int(1), "ok": .bool(true), "description": .string("A stub."),
                "steps": describedSteps(["check"])
            ])
        }
    }

    private func run(
        steps: String,
        driver: RecordingDriver,
        interruption: FlowInterruption,
        recordVideo: Bool,
        directory: URL
    ) async throws -> FlowRunResult {
        let overrides = FlowOverrides(outputDirectory: directory.path, recordVideo: recordVideo)
        let flow = try JSONDecoder().decode(
            TestFlow.self, from: Data(#"{ "platform": "ios", "steps": [ \#(steps) ] }"#.utf8)
        )
        var context = FlowRunContext(flow: flow, overrides: overrides)
        context.interruption = interruption
        context.screenshotCapture = .off
        if !flow.extensionPrefixes.isEmpty {
            context.extensions = FlowExtensionSession(
                invoker: HangingInvoker(), run: FlowExtensionRun(id: "run-1", platform: "ios")
            )
        }
        return await runRecordedFlowSteps(
            flow, executor: DriverToolExecutor(driver: driver), overrides: overrides, context: context
        )
    }

    private func assertSaved(
        _ name: String,
        in directory: URL,
        _ result: FlowRunResult,
        _ driver: RecordingDriver
    ) async {
        let video = directory.appending(path: name).path
        XCTAssertEqual(result.recordings, [video], "\(result.lines)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: video))
        let recorders = await driver.recorders
        XCTAssertEqual(recorders, 0, "A recorder is still running.")
    }

    func testAFlowEndThatHangsLeavesTheVideoItsTime() async throws {
        let directory = try makeScratchDirectory().url
        let interruption = FlowInterruption()
        let driver = RecordingDriver(interruption)

        let result = try await run(
            steps: #"{ "tool": "mock.check" }, { "tool": "press_back" }"#,
            driver: driver,
            interruption: interruption,
            recordVideo: true,
            directory: directory
        )

        XCTAssertEqual(result.teardown.map(\.ok), [false], "flow_end did not hang")
        await assertSaved("recording.mp4", in: directory, result, driver)
    }

    func testARecordingStillStartingIsSavedToo() async throws {
        let recordStep = #"{ "tool": "start_recording", "arguments": { "output": "${output_dir}/recording.mp4" } }"#
        for (recordVideo, steps) in [(true, #"{ "tool": "press_home" }"#), (false, recordStep)] {
            let directory = try makeScratchDirectory().url
            let interruption = FlowInterruption()
            let driver = RecordingDriver(interruptingAtStart: true, interruption)

            let result = try await run(
                steps: steps,
                driver: driver,
                interruption: interruption,
                recordVideo: recordVideo,
                directory: directory
            )

            XCTAssertEqual(result.verdict, .unknown)
            XCTAssertEqual(result.failed, 0)
            await assertSaved("recording.mp4", in: directory, result, driver)
        }
    }

    func testAnUninterruptedRunSavesItsVideoOnce() async throws {
        let directory = try makeScratchDirectory().url
        let interruption = FlowInterruption()
        let driver = RecordingDriver(interruption)

        let result = try await run(
            steps: #"{ "tool": "wait", "arguments": { "duration_ms": 1 } }"#,
            driver: driver,
            interruption: interruption,
            recordVideo: true,
            directory: directory
        )

        XCTAssertEqual(result.verdict, .pass)
        await assertSaved("recording.mp4", in: directory, result, driver)
    }
}
