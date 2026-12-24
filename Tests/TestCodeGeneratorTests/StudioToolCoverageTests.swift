import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// Guards the single-vocabulary invariant that `StudioTool` exists to enforce.
///
/// The exhaustive switches in each emitter already make a missing tool a *compile* error. These
/// tests cover what the compiler cannot: that every tool is also reachable at run time with a
/// plausible argument set, and that the allow-list and prompt cannot drift from the enum.
final class StudioToolCoverageTests: XCTestCase {
    /// Minimal arguments that should satisfy every emitter for the given tool.
    private func arguments(for tool: StudioTool) -> [String: String] {
        switch tool {
        case .tapElement, .assertVisible, .assertNotVisible, .assertEnabled, .waitForElement, .scrollToElement:
            ["id": "submit"]
        case .setText:
            ["id": "field", "value": "hello"]
        case .typeText:
            ["text": "hello"]
        case .swipeInDirection, .scroll:
            ["direction": "down"]
        case .drag:
            ["id": "card", "to_id": "done-column"]
        case .pinch:
            ["id": "map", "scale": "2"]
        case .assertText, .assertValue, .assertStateDescription:
            ["id": "greeting", "value": "hi"]
        case .assertSelected, .assertChecked:
            ["id": "day", "expected": "true"]
        case .assertSelectedCount:
            // Zero, the one count every emitter, Espresso Views included, can express.
            ["parent_id": "calendar.grid", "expected": "0"]
        case .takeScreenshot, .pressBack, .relaunchApplication, .terminateApplication, .dismissKeyboard,
             .pressHome, .activateApplication:
            [:]
        }
    }

    private func makeTest(_ tool: StudioTool, platform: Platform) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Coverage",
            description: "",
            platform: platform,
            steps: [],
            testContext: StudioTestContext(relaunchHelper: "relaunchApplication()"),
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: [.init(id: "op-1", tool: tool.rawValue, arguments: arguments(for: tool))]
            )
        )
    }

    func testEveryEmitterHandlesEveryStudioTool() throws {
        for tool in StudioTool.allCases {
            if [.assertChecked, .assertStateDescription].contains(tool) {
                XCTAssertThrowsError(try XCUITestEmitter().generate(makeTest(tool, platform: .ios)))
            } else {
                XCTAssertNoThrow(
                    try XCUITestEmitter().generate(makeTest(tool, platform: .ios)),
                    "XCUITestEmitter cannot emit \(tool.rawValue)"
                )
            }
            // An instrumentation test runs inside the app's process and cannot stop it.
            if tool == .terminateApplication {
                XCTAssertThrowsError(try EspressoEmitter().generate(makeTest(tool, platform: .android)))
                XCTAssertThrowsError(try ComposeEspressoEmitter().generate(makeTest(tool, platform: .android)))
                continue
            }
            XCTAssertNoThrow(
                try EspressoEmitter().generate(makeTest(tool, platform: .android)),
                "EspressoEmitter cannot emit \(tool.rawValue)"
            )
            XCTAssertNoThrow(
                try ComposeEspressoEmitter().generate(makeTest(tool, platform: .android)),
                "ComposeEspressoEmitter cannot emit \(tool.rawValue)"
            )
        }
    }

    /// Views pass selection on to their children, so a count above zero is refused rather than weakened.
    func testEspressoViewsRefuseASelectedCountAboveZero() throws {
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Coverage",
            description: "",
            platform: .android,
            steps: [],
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: [.init(
                    id: "op-1", tool: "assert_selected_count", arguments: [
                        "parent_id": "calendar.grid",
                        "expected": "1"
                    ]
                )]
            )
        )
        XCTAssertThrowsError(try EspressoEmitter().generate(test)) {
            XCTAssertEqual(
                $0 as? TestCodeGeneratorError,
                .unsupportedAssertion(
                    tool: "assert_selected_count",
                    emitter: "Espresso",
                    reason: EspressoEmitter.selectedCountAboveZeroReason
                )
            )
        }
        XCTAssertNoThrow(try ComposeEspressoEmitter().generate(test))
    }

    /// A terminate kept in place by the compiler is the ordinary XCUITest call.
    func testATerminateIsTheOrdinaryXCUITestCall() throws {
        let source = try XCUITestEmitter().generate(makeTest(.terminateApplication, platform: .ios)).source
        XCTAssertTrue(source.contains("        app.terminate()"), source)
    }

    func testAndroidEmittersPreserveSelectedAssertions() throws {
        let test = makeTest(.assertSelected, platform: .android)
        let espresso = try EspressoEmitter().generate(test).source
        let compose = try ComposeEspressoEmitter().generate(test).source
        XCTAssertTrue(espresso.contains("isSelected()"))
        XCTAssertTrue(compose.contains("SemanticsProperties.Selected, true"))
    }

    func testUnknownToolIsRejectedRatherThanEmittedBlank() {
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Unknown",
            description: "",
            platform: .ios,
            steps: [],
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: [.init(id: "op-1", tool: "teleport", arguments: [:])]
            )
        )

        XCTAssertThrowsError(try XCUITestEmitter().generate(test)) {
            XCTAssertEqual($0 as? TestCodeGeneratorError, .unsupportedTool("teleport"))
        }
    }

    func testAllNamesMatchTheRawValues() {
        XCTAssertEqual(Set(StudioTool.allNames), Set(StudioTool.allCases.map(\.rawValue)))
        // Spot-check the two that shipped missing from a site and caused real bugs.
        XCTAssertTrue(StudioTool.allNames.contains("assert_enabled"))
        XCTAssertTrue(StudioTool.allNames.contains("scroll"))
    }
}
