import StudioProtocol

/// `press_home` and `activate_application` on Android: the app under test leaves the screen and comes
/// back with its process and Activity kept, unlike a relaunch.
///
/// Neither uses UiAutomator, so a generated test also runs while another instrumentation, such as a
/// companion, holds the device's one UiAutomation connection. Home is opened as the launcher's own
/// activity, activating sends the launcher icon's intent, and both wait on the lifecycle monitor. The
/// shared library has no equivalent of either, so their helpers are pasted in that mode too.
enum AppSwitching {
    static let kotlinPressHome = "pressHome()"
    static let kotlinActivate = "activateApplication()"

    /// The imports a generated Kotlin file needs for the calls in `body`, leaving out any `existing`
    /// already holds.
    static func kotlinImports(body: String, existing: [String] = []) -> [String] {
        let pressesHome = calls(kotlinPressHome, in: body)
        guard pressesHome || calls(kotlinActivate, in: body) else { return [] }
        let imports = sharedImports + (pressesHome ? homeImports : [])
        return imports.filter { !existing.contains($0) }
    }

    /// The pasted helpers `body` calls, at member indentation, each followed by a blank line.
    static func kotlinHelpers(body: String) -> String {
        let pressesHome = calls(kotlinPressHome, in: body)
        let activates = calls(kotlinActivate, in: body)
        return (pressesHome ? pressHomeHelper + "\n" : "")
            + (activates ? activateHelper + "\n" : "")
            + (pressesHome || activates ? awaitHelper + "\n" : "")
    }

    /// Whether a statement of `body` is `call` itself, not a call of the same name on another receiver.
    private static func calls(_ call: String, in body: String) -> Bool {
        body.split(separator: "\n").contains { $0.drop { $0 == " " } == call }
    }

    private static let sharedImports = [
        "import android.os.SystemClock",
        "import androidx.test.platform.app.InstrumentationRegistry",
        "import androidx.test.runner.lifecycle.ActivityLifecycleMonitor",
        "import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry",
        "import androidx.test.runner.lifecycle.Stage"
    ]

    private static let homeImports = ["import android.content.Intent"]

    /// The app has left once no Activity of it is resumed, paused or started. `ProcessLifecycleOwner`
    /// reports the background only 700 ms after the last pause, so the helper outlasts that.
    private static let pressHomeHelper = """
        // Goes to the home screen and waits until the app has stopped, so it really is in the background.
        private fun pressHome() {
            val context = InstrumentationRegistry.getInstrumentation().targetContext
            val home =
                Intent(Intent.ACTION_MAIN)
                    .addCategory(Intent.CATEGORY_HOME)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(home)
            awaitActivities("The app was still on screen after going home") {
                listOf(Stage.RESUMED, Stage.PAUSED, Stage.STARTED).all { getActivitiesInStage(it).isEmpty() }
            }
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
            awaitActivities("The app did not come back to the foreground") {
                getActivitiesInStage(Stage.RESUMED).isNotEmpty()
            }
        }

    """

    private static let awaitHelper = """
        // Polls the lifecycle monitor on the main thread, where it has to be read.
        private fun awaitActivities(failure: String, reached: ActivityLifecycleMonitor.() -> Boolean) {
            val instrumentation = InstrumentationRegistry.getInstrumentation()
            val deadline = SystemClock.uptimeMillis() + 5_000L
            var done = false
            while (!done && SystemClock.uptimeMillis() < deadline) {
                instrumentation.runOnMainSync { done = ActivityLifecycleMonitorRegistry.getInstance().reached() }
                if (!done) SystemClock.sleep(50L)
            }
            check(done) { failure }
        }

    """
}
