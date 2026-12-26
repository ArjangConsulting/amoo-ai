import StudioProtocol
@testable import TestCodeGenerator
import XCTest

final class LibraryShadowWarningTests: XCTestCase {
    private func warning(useTestCommons: Bool, binding: String) -> String? {
        let context = StudioTestContext(waitBindings: ["waitForHittability": binding], useTestCommons: useTestCommons)
        return LibraryShadowWarning.warning(for: StudioAuthoredTest(
            formatVersion: 1, name: "T", description: "", platform: .ios, steps: [], testContext: context
        ))
    }

    func testWarnsOnlyForALibraryNameInATestThatImportsTheLibrary() {
        let shared = "{{element}}.waitToBeHittable(timeout: {{timeout}})"

        XCTAssertEqual(
            warning(useTestCommons: true, binding: shared)?.contains("waitBindings.waitForHittability"),
            true
        )
        XCTAssertNil(warning(useTestCommons: false, binding: shared))
        XCTAssertNil(warning(useTestCommons: true, binding: "waitUntilTappable({{element}})"))
    }
}
