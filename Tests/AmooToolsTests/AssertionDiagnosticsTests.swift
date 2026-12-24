// swiftlint:disable multiline_arguments
import AmooCore
@testable import AmooTools
import XCTest

final class AssertionDiagnosticsTests: XCTestCase {
    func testUnimplementedHealthProbesRemainUnknownAndDoNotClaimRenderingReadiness() async {
        let result = await DriverToolExecutor(driver: MockDriver()).execute(
            toolName: "device_health", arguments: [:]
        )
        let fields = result.structuredContent?.objectValue
        XCTAssertFalse(result.isError)
        XCTAssertEqual(fields?["failure_scope"], .string("unknown"))
        XCTAssertEqual(fields?["render_readiness"], .string("unverified"))
        XCTAssertEqual(fields?["verdict"], .string("notAssessed"))
    }

    func testValueMismatchRetainsLastObservedStateAndExpectedValue() async {
        let driver = NavigationMockDriver(elements: [ElementInfo(id: "copy", label: "Copy", value: "Ready")])
        let result = await DriverToolExecutor(driver: driver).execute(
            toolName: "assert_value", arguments: ["id": "copy", "expected": "Copied", "timeout_ms": "10"]
        )
        let fields = result.structuredContent?.objectValue
        XCTAssertTrue(result.isError)
        XCTAssertEqual(fields?["failure_kind"], .string("assertion_mismatch"))
        XCTAssertEqual(fields?["expected"], .string("Copied"))
        XCTAssertEqual(fields?["last_observed"]?.objectValue?["value"], .string("Ready"))
        XCTAssertEqual(fields?["companion_health"], .string("responded"))
    }

    /// A setup check that fails says so, so a flow stops on it and a caller knows the app was never
    /// judged. A passing one, and an ordinary failed assertion, carry no class.
    func testAFailedPreconditionAssertionIsLabelledPrecondition() async {
        let driver = NavigationMockDriver(elements: [ElementInfo(id: "copy", label: "Copy", value: "Ready")])
        let executor = DriverToolExecutor(driver: driver)
        let failed = await executor.execute(
            toolName: "assert_value",
            arguments: ["id": "copy", "expected": "Copied", "timeout_ms": "10", "precondition": "true"]
        )
        XCTAssertEqual(failed.structuredContent?.objectValue?["failure_class"], .string("precondition"))
        XCTAssertEqual(failed.failureClass, ToolFailureClass.precondition)
        XCTAssertEqual(failed.verdict, .fail)

        let ordinary = await executor.execute(
            toolName: "assert_value", arguments: ["id": "copy", "expected": "Copied", "timeout_ms": "10"]
        )
        XCTAssertNil(ordinary.failureClass)

        let passed = await executor.execute(
            toolName: "assert_value",
            arguments: ["id": "copy", "expected": "Ready", "timeout_ms": "10", "precondition": "true"]
        )
        XCTAssertFalse(passed.isError, passed.content)
        XCTAssertNil(passed.structuredContent?.objectValue?["failure_class"])
    }

    func testAResultSaysUnknownOnlyWhenTheToolCouldNotTell() {
        let unknown = ToolResult.unknown("Could not tell.", structuredContent: ["failure_kind": .string("x_unknown")])
        XCTAssertTrue(unknown.isError, "every consumer that only reads isError stops on it")
        XCTAssertEqual(unknown.verdict, .unknown)
        XCTAssertEqual(unknown.verdictReason, "x_unknown")

        let thrown = ToolExecutionError(code: "x_unknown", message: "Could not tell.", verdict: .unknown).result
        XCTAssertEqual(thrown.verdict, .unknown)
        XCTAssertEqual(thrown.structuredContent?.objectValue?["verdict"], .string("unknown"))
        let plain = ToolExecutionError(code: "invalid_argument", message: "bad").result
        XCTAssertEqual(plain.verdict, .fail)
        XCTAssertNil(plain.structuredContent?.objectValue?["verdict"], "only an unknown verdict is written")
        XCTAssertEqual(plain.verdictReason, "invalid_argument")

        let assessed = ToolResult.success("ok", structuredContent: .object(["verdict": .string("notAssessed")]))
        XCTAssertEqual(assessed.verdict, .pass)
        XCTAssertNil(assessed.verdictReason)
        XCTAssertEqual(ToolResult.error("no").verdict, .fail)
    }

    func testObservationFailureDoesNotBecomeAnAssertionMismatch() async {
        let executor = DriverToolExecutor(driver: MockDriver())
        let result = await executor.assertionFailure(
            kind: .value, arguments: ["label": "Copy", "expected": "Copied"], lastMatch: nil, reads: 0,
            started: .now, observationError: "Provider timed out"
        )
        let fields = result.structuredContent?.objectValue
        XCTAssertEqual(fields?["failure_kind"], .string("observation_failed"))
        XCTAssertEqual(fields?["last_observed"], .string("unavailable"))
        XCTAssertEqual(fields?["device_health"], .string("unconfirmed"))
    }

    /// Answers its first `fastReads` queries at once with no match, then takes two seconds per query.
    private actor SlowingDriver: PlatformDriver {
        private let fastReads: Int
        private var reads = 0

        init(fastReads: Int) {
            self.fastReads = fastReads
        }

        func findElements(_ selector: ElementSelector) async throws -> [ElementInfo] {
            try await findElements(selector, appID: nil)
        }

        func findElements(_: ElementSelector, appID _: String?) async throws -> [ElementInfo] {
            reads += 1
            if reads > fastReads {
                try await Task.sleep(for: .seconds(2))
            }
            return []
        }

        func getScreenContext() async throws -> ScreenContext {
            ScreenContext(summary: "settings")
        }
    }

    func testATimeoutDuringALaterPollIsAMismatchNotADeviceProblem() async {
        let result = await DriverToolExecutor(driver: SlowingDriver(fastReads: 1)).execute(
            toolName: "assert_visible", arguments: ["id": "app.settings.data.import", "timeout_ms": "300"]
        )
        let fields = result.structuredContent?.objectValue
        XCTAssertTrue(result.isError)
        XCTAssertEqual(fields?["failure_kind"], .string("assertion_mismatch"), result.content)
        XCTAssertEqual(fields?["companion_health"], .string("responded"))
    }

    func testAFirstPollThatNeverAnswersIsStillAnObservationFailure() async {
        let result = await DriverToolExecutor(driver: SlowingDriver(fastReads: 0)).execute(
            toolName: "assert_visible", arguments: ["id": "app.settings.data.import", "timeout_ms": "300"]
        )
        XCTAssertEqual(result.structuredContent?.objectValue?["failure_kind"], .string("observation_failed"))
    }

    func testTimedOutGestureDoesNotClaimItWasNeverDispatched() async {
        let executor = DriverToolExecutor(driver: MockDriver())
        let result = await executor.executionFailureDiagnostics(
            .error("Transport timed out"), tool: "tap", started: .now, dispatchStarted: true
        )
        XCTAssertEqual(result.structuredContent?.objectValue?["dispatch_status"], .string("unknown"))
        XCTAssertTrue(result.content.contains("before retrying"))
    }

    func testSemanticFingerprintDetectsSelectionButIgnoresCaptureReferences() {
        var node = ViewNode(id: "option", isSelected: false)
        let before = DriverToolExecutor.hierarchyFingerprint(node)
        node.semantics = ElementSemantics(reference: "new-capture")
        XCTAssertEqual(before, DriverToolExecutor.hierarchyFingerprint(node))
        node.isSelected = true
        XCTAssertNotEqual(before, DriverToolExecutor.hierarchyFingerprint(node))
    }
}

// swiftlint:enable multiline_arguments
