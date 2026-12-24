import AmooCore
import Foundation
import StudioProtocol

/// Code that only a Compose test writes, as it shows up in a test context's templates.
let composeContextMarkers = [
    "composeTestRule", "ComposeTestRule", "createComposeRule", "createAndroidComposeRule", "createEmptyComposeRule",
    "androidx.compose", "testcommons.compose", "onNodeWithTag", "onNodeWithText", "SemanticsNodeInteraction",
    "hasTestTag("
]

/// A warning when an Android test comes out as Espresso (Views) only by default, while the test
/// context's templates are Compose code, or `nil`. Nothing names the toolkit in that case (no
/// `--ui-toolkit`, none in the plan), so the context and the output disagree, and the test fails to
/// compile or finds nothing. The context is evidence, not a setting, so the output does not change.
func composeContextWarning(for test: StudioAuthoredTest, toolkitFlag: UIToolkit?) -> String? {
    guard test.platform == .android, toolkitFlag == nil, test.requirements?.uiToolkit == nil,
          let context = test.testContext,
          let data = try? JSONEncoder().encode(context),
          let text = String(bytes: data, encoding: .utf8),
          let marker = composeContextMarkers.first(where: text.contains)
    else { return nil }
    return "warning: the test context's templates are Compose code (\(marker)), but this is an Espresso (View)"
        + " test, because neither --ui-toolkit nor the plan names a toolkit. Pass --ui-toolkit compose for a"
        + " Compose app."
}
