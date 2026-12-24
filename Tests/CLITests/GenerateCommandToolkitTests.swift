import AmooCore
@testable import CLI
import Foundation
import StudioProtocol
import TestCodeGenerator
import TestCommons
import XCTest

/// Android `generate test` emits Espresso (Views) unless `--ui-toolkit` or the plan names Compose. A
/// test context whose templates are Compose code then disagrees with the output, which it says.
final class GenerateCommandToolkitTests: XCTestCase {
    private let composeContext = StudioTestContext(launchWrapper: "composeTestRule.launchApp {{extras}}")

    private func plan(context: StudioTestContext?) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Languages",
            description: "",
            platform: .android,
            steps: [],
            testContext: context,
            compiledPlan: .init(
                compiler: "session-compiler",
                compilerVersion: "1",
                toolOperations: [.init(id: "step-0", tool: "tap_element", arguments: ["id": "submit"])]
            )
        )
    }

    private func generate(_ test: StudioAuthoredTest, toolkit: UIToolkit?) throws -> CLIResult {
        let url = try makeScratchDirectory().url.appendingPathComponent("plan.json")
        try JSONEncoder().encode(test).write(to: url)
        var emitters = StudioCodeEmitters(ios: XCUITestEmitter(), android: EspressoEmitter())
        emitters.register(ComposeEspressoEmitter(), for: .init(platform: .android, toolkit: .compose))
        let out = try makeScratchDirectory().url.path
        return try runGenerateTestCommand(
            options: GenerateTestOptions(planPath: url.path, outputDirectory: out, uiToolkit: toolkit),
            emitters: emitters
        )
    }

    func testAComposeContextWithoutAToolkitWarnsThatTheTestIsEspresso() throws {
        let result = try generate(plan(context: composeContext), toolkit: nil)
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(result.output.contains("--ui-toolkit compose"), result.output)
        XCTAssertTrue(result.output.contains("composeTestRule"), result.output)
    }

    func testNoWarningWhenTheToolkitIsNamedOrTheContextIsNotCompose() throws {
        for (context, toolkit) in [(composeContext, UIToolkit.compose), (composeContext, .view)] {
            let result = try generate(plan(context: context), toolkit: toolkit)
            XCTAssertFalse(result.output.contains("--ui-toolkit"), result.output)
        }
        let views = try generate(plan(context: StudioTestContext(launchWrapper: "launchActivity()")), toolkit: nil)
        XCTAssertFalse(views.output.contains("--ui-toolkit"), views.output)
    }
}
