import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

final class TapPositionCodegenTests: XCTestCase {
    private func test(_ platform: Platform) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Row",
            description: "",
            platform: platform,
            steps: [.init(id: "s", instruction: "Tap", expected: "Tapped")],
            compiledPlan: .init(compiler: "t", compilerVersion: "1", toolOperations: [
                .init(id: "op", tool: "tap_element", arguments: [
                    "id": "row", "position_x": "0.1", "position_y": "0.5"
                ])
            ])
        )
    }

    func testXCUITestTapsThePosition() throws {
        let source = try XCUITestEmitter().generate(test(.ios)).source
        XCTAssertTrue(source.contains("row.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()"), source)
        try CompileVerification.verifySwiftCompiles(source, swiftVersion: 6)
    }

    func testAndroidGenerationRefusesRatherThanTapTheCentre() {
        XCTAssertThrowsError(try EspressoEmitter().generate(test(.android)))
        XCTAssertThrowsError(try ComposeEspressoEmitter().generate(test(.android)))
    }
}
