import StudioProtocol

/// The import and launch fragments of a generated Espresso test, in standalone and shared modes.
extension EspressoEmitter {
    /// The body-driven, truly optional import fragments, accumulated in `generate`.
    struct ImportFragments {
        var scroll: String
        var ancestor: String
        var nativeState: String
        var allOf: String
        var gesture: String
        var systemDialog: String
        var context: String
        var keyboard: String
    }

    /// The standalone imports the system-dialog helpers and the app-switching steps need beyond the
    /// fixed ones, which already hold `InstrumentationRegistry`.
    static func deviceImports(_ dialogs: KotlinSystemDialog.Finished) -> String {
        let imports = dialogs.imports
            + AppSwitching.kotlinImports(body: dialogs.body, existing: dialogs.imports)
        return imports.filter { !$0.contains("InstrumentationRegistry") }.map { "\n\($0)" }.joined()
    }

    static func standaloneImports(_ fragments: ImportFragments) -> String {
        """
        import android.app.Activity
        import android.content.Intent
        import android.os.SystemClock
        import android.view.View\(fragments.gesture)
        import androidx.test.core.app.ActivityScenario
        import androidx.test.espresso.Espresso.onView
        import androidx.test.espresso.Espresso.pressBack\(fragments.keyboard)
        import androidx.test.espresso.PerformException
        import androidx.test.espresso.UiController
        import androidx.test.espresso.ViewAction
        import androidx.test.espresso.action.ViewActions.click
        import androidx.test.espresso.action.ViewActions.replaceText\(fragments.scroll)
        import androidx.test.espresso.action.ViewActions.swipeDown
        import androidx.test.espresso.action.ViewActions.swipeLeft
        import androidx.test.espresso.action.ViewActions.swipeRight
        import androidx.test.espresso.action.ViewActions.swipeUp
        import androidx.test.espresso.assertion.ViewAssertions.matches
        import androidx.test.espresso.matcher.ViewMatchers.hasFocus
        import androidx.test.espresso.matcher.ViewMatchers.isDisplayed
        import androidx.test.espresso.matcher.ViewMatchers.isEnabled
        import androidx.test.espresso.matcher.ViewMatchers.isRoot\(fragments.ancestor)\(fragments.nativeState)
        import androidx.test.espresso.matcher.ViewMatchers.withContentDescription
        import androidx.test.espresso.matcher.ViewMatchers.withText
        import androidx.test.ext.junit.runners.AndroidJUnit4
        import androidx.test.platform.app.InstrumentationRegistry
        import androidx.test.espresso.util.HumanReadables
        import androidx.test.espresso.util.TreeIterables\(fragments.systemDialog)
        import org.hamcrest.Description
        import org.hamcrest.Matcher
        import org.hamcrest.Matchers.containsString
        import org.hamcrest.Matchers.anyOf\(fragments.allOf)
        import org.hamcrest.TypeSafeMatcher
        import org.junit.Test
        import org.junit.runner.RunWith
        import java.util.concurrent.TimeoutException\(fragments.context.isEmpty ? "" : "\n\(fragments.context)")
        """
    }

    /// The types the pasted native stateDescription matcher uses; pruned from a test without it.
    private static let stateMatcherImports = [
        "import android.view.View",
        "import org.hamcrest.Description",
        "import org.hamcrest.Matcher",
        "import org.hamcrest.TypeSafeMatcher"
    ]

    static func sharedImports(
        body: String,
        nativeStateImports: String,
        gestureImports: String,
        systemDialogImports: [String] = [],
        contextImports: String,
        launch: String = sharedLaunch
    ) -> String {
        let sharedFunctions = ["waitUntilDisplayed", "waitUntilNotDisplayed", "hasResourceEntryName", "withIndex"]
            .filter { body.contains("\($0)(") }
            .map { "import io.github.maniramezan.testcommons.device.\($0)" }
        let optional = [
            ("scrollTo()", "import androidx.test.espresso.action.ViewActions.scrollTo"),
            ("isDescendantOfA(", "import androidx.test.espresso.matcher.ViewMatchers.isDescendantOfA"),
            ("allOf(", "import org.hamcrest.Matchers.allOf"),
            // KotlinTestCommons takes its wait budgets as a Duration.
            (".milliseconds", "import kotlin.time.Duration.Companion.milliseconds")
        ]
        .filter { body.contains($0.0) }
        .map(\.1) + KeyboardDismissal.kotlinImports(body: body) + KotlinTextInput.espressoImports(
            body: body,
            shared: true
        )
        let fixed = [
            "import androidx.test.espresso.Espresso.onView",
            "import androidx.test.espresso.Espresso.pressBack",
            "import androidx.test.espresso.action.ViewActions.click",
            "import androidx.test.espresso.action.ViewActions.replaceText",
            "import androidx.test.espresso.action.ViewActions.swipeDown",
            "import androidx.test.espresso.action.ViewActions.swipeLeft",
            "import androidx.test.espresso.action.ViewActions.swipeRight",
            "import androidx.test.espresso.action.ViewActions.swipeUp",
            "import androidx.test.espresso.assertion.ViewAssertions.matches",
            "import androidx.test.espresso.matcher.ViewMatchers.hasFocus",
            "import androidx.test.espresso.matcher.ViewMatchers.isDisplayed",
            "import androidx.test.espresso.matcher.ViewMatchers.isEnabled",
            "import androidx.test.espresso.matcher.ViewMatchers.isRoot",
            "import androidx.test.espresso.matcher.ViewMatchers.withContentDescription",
            "import androidx.test.espresso.matcher.ViewMatchers.withText",
            "import androidx.test.ext.junit.runners.AndroidJUnit4",
            "import org.hamcrest.Matchers.anyOf",
            "import org.hamcrest.Matchers.containsString",
            "import org.junit.Test",
            "import org.junit.runner.RunWith"
        ]
        // The library covers the wait and identity helpers only; shared drag-and-drop and native
        // state assertions still paste their helpers and need their imports like standalone does.
        let helperImports = (nativeStateImports + gestureImports)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        // The pasted gesture helpers reference Espresso types the shared body does not.
        let gestureHelperImports = gestureImports.isEmpty ? [] : [
            "import android.os.SystemClock",
            "import android.view.View",
            "import androidx.test.espresso.PerformException",
            "import androidx.test.espresso.UiController",
            "import androidx.test.espresso.ViewAction",
            "import androidx.test.espresso.util.HumanReadables",
            "import androidx.test.espresso.util.TreeIterables",
            "import org.hamcrest.Description",
            "import org.hamcrest.Matcher"
        ]
        let sorted =
            Set(
                fixed + sharedFunctions + optional + helperImports + gestureHelperImports + systemDialogImports
                    + stateMatcherImports + launchImports(launch)
            )
            .sorted()
        return (sorted + (contextImports.isEmpty ? [] : [contextImports])).joined(separator: "\n")
    }

    /// The launch with the recording's launch environment as string extras, the way `device_launch_app`
    /// delivered it, so the test runs against the configuration the flow was recorded with.
    static func standaloneLaunch(environment: [String: String]) -> String {
        let extras = environment.sorted { $0.key < $1.key }
            .map { "        launchIntent.putExtra(\(literal($0.key)), \(literal($0.value)))\n" }
            .joined()
        return """
                val targetContext = InstrumentationRegistry.getInstrumentation().targetContext
                val launchIntent = requireNotNull(
                    targetContext.packageManager.getLaunchIntentForPackage(targetContext.packageName)
                ) { "No launcher activity found for ${targetContext.packageName}" }
                launchIntent.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TASK)
        \(extras)
                ActivityScenario.launch<Activity>(launchIntent).use {
        """
    }

    static let sharedLaunch = "        launchTargetApp().use {"

    /// The line(s) that launch the app around the test body. The harness's wrapper launches when the
    /// context names one. The shared library's `launchTargetApp()` takes no extras, so a recorded
    /// environment needs the standalone intent.
    static func launchOpening(for test: StudioAuthoredTest, shared: Bool) -> String {
        let environment = LaunchPlacement.environment(for: test)
        if let wrapper = test.testContext?.launchWrapper {
            return LaunchPlacement.kotlinWrapperOpening(wrapper, environment: environment, literal: literal)
        }
        return shared && environment.isEmpty ? sharedLaunch : standaloneLaunch(environment: environment)
    }

    /// The imports shared mode needs for its launch: the library's, none for a wrapper, or the
    /// standalone intent's.
    private static func launchImports(_ launch: String) -> [String] {
        if launch == sharedLaunch {
            return ["import io.github.maniramezan.testcommons.device.launchTargetApp"]
        }
        guard launch.contains("launchIntent") else { return [] }
        return [
            "import android.app.Activity",
            "import android.content.Intent",
            "import androidx.test.core.app.ActivityScenario",
            "import androidx.test.platform.app.InstrumentationRegistry"
        ]
    }
}
