import StudioProtocol

/// `press_home` and `activate_application` on Android: the app under test leaves the screen and comes
/// back with its process and Activity kept, unlike a relaunch.
///
/// Home is a system action, so it goes through UiAutomator, which the test then needs as
/// `androidTestImplementation("androidx.test.uiautomator:uiautomator:<version>")`. Activating sends
/// the launcher's own intent, which brings the existing task forward. The shared library has no
/// equivalent of either, so their helpers are pasted in that mode too.
enum AppSwitching {
    static let kotlinPressHome = "pressHome()"
    static let kotlinActivate = "activateApplication()"

    /// The imports a generated Kotlin file needs for the calls in `body`, leaving out any `existing`
    /// already holds.
    static func kotlinImports(body: String, existing: [String] = []) -> [String] {
        let pressesHome = calls(kotlinPressHome, in: body)
        let registry = pressesHome || calls(kotlinActivate, in: body) ? [registryImport] : []
        return (registry + (pressesHome ? homeImports : [])).filter { !existing.contains($0) }
    }

    /// The pasted helpers `body` calls, at member indentation, each followed by a blank line.
    static func kotlinHelpers(body: String) -> String {
        (calls(kotlinPressHome, in: body) ? pressHomeHelper + "\n" : "")
            + (calls(kotlinActivate, in: body) ? activateHelper + "\n" : "")
    }

    /// Whether a statement of `body` is `call` itself, not a call of the same name on another receiver.
    private static func calls(_ call: String, in body: String) -> Bool {
        body.split(separator: "\n").contains { $0.drop { $0 == " " } == call }
    }

    private static let registryImport = "import androidx.test.platform.app.InstrumentationRegistry"

    private static let homeImports = [
        "import android.os.SystemClock",
        "import androidx.test.uiautomator.By",
        "import androidx.test.uiautomator.UiDevice",
        "import androidx.test.uiautomator.Until"
    ]

    /// UiAutomator's `pressHome()` returns while the app is only paused, so a step right after it can
    /// bring the app back before `onStop`. The window going is not the end of it:
    /// `ProcessLifecycleOwner` reports the app in the background only 700 ms after the last pause.
    private static let pressHomeHelper = """
        // Presses Home and waits for the app's window to go, so the app really reaches the background.
        private fun pressHome() {
            val instrumentation = InstrumentationRegistry.getInstrumentation()
            val device = UiDevice.getInstance(instrumentation)
            val app = By.pkg(instrumentation.targetContext.packageName).depth(0)
            device.pressHome()
            check(device.wait(Until.gone(app), 5_000L) == true) { "The app was still on screen after pressing Home" }
            // ProcessLifecycleOwner reports the background 700 ms after the last pause.
            SystemClock.sleep(1_000L)
        }

    """

    /// `getLaunchIntentForPackage` names the package on the intent and the launcher does not, so it is
    /// cleared: Android resumes the running task only for an intent it takes as the same one.
    private static let activateHelper = """
        // Brings the app back to the foreground as its launcher icon does, without relaunching it.
        private fun activateApplication() {
            val context = InstrumentationRegistry.getInstrumentation().targetContext
            val intent = checkNotNull(context.packageManager.getLaunchIntentForPackage(context.packageName))
            context.startActivity(intent.setPackage(null))
        }

    """
}
