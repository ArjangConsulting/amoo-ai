import StudioProtocol

/// `press_home` and `activate_application` on Android: the app under test leaves the screen and comes
/// back with its process and Activity kept, unlike a relaunch.
///
/// Neither uses UiAutomator, so a generated test also runs while another instrumentation, such as a
/// companion, holds the device's one UiAutomation connection. Home is opened as the launcher's own
/// activity, activating moves the app's own task to the front, and both wait on the lifecycle monitor. The
/// shared library has no equivalent of either, so their helpers are pasted in that mode too.
enum AppSwitching {
    static let kotlinPressHome = "pressHome()"
    static let kotlinActivate = "activateApplication()"

    /// The imports a generated Kotlin file needs for the calls in `body`, leaving out any `existing`
    /// already holds.
    static func kotlinImports(body: String, existing: [String] = []) -> [String] {
        let pressesHome = calls(kotlinPressHome, in: body)
        let activates = calls(kotlinActivate, in: body)
        guard pressesHome || activates else { return [] }
        let imports = sharedImports + (pressesHome ? homeImports : []) + (activates ? activateImports : [])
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

    private static let activateImports = [
        "import android.app.Activity",
        "import android.app.ActivityManager",
        "import androidx.test.runner.lifecycle.ActivityLifecycleCallback"
    ]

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

    /// Moves the app's most recent task to the front, which resumes the Activity on top of it whatever
    /// started the task. The launcher icon's intent, used when no task is left, resumes a task only when it
    /// equals the intent that started it, and otherwise opens a second Activity on top. It drops the
    /// package `getLaunchIntentForPackage` sets, which the launcher's own intent does not have.
    ///
    /// The first Activity to resume has to be one the test left on top. An app may open another right after
    /// (a lock screen), so the lifecycle callback records the first rather than the poll reading the last.
    /// Nothing is compared once the one left is finished or destroyed: the system recreates it, or the app
    /// chose to show something else.
    private static let activateHelper = """
        // Brings the app's running task back to the foreground, without relaunching the app.
        private fun activateApplication() {
            val instrumentation = InstrumentationRegistry.getInstrumentation()
            val context = instrumentation.targetContext
            val task = context.getSystemService(ActivityManager::class.java).appTasks.firstOrNull()
            val top = task?.taskInfo?.topActivity
            val monitor = ActivityLifecycleMonitorRegistry.getInstance()
            val left = mutableListOf<Activity>()
            val resumed = mutableListOf<Activity>()
            val recorder =
                ActivityLifecycleCallback { activity, stage ->
                    if (stage == Stage.RESUMED) resumed.add(activity)
                }
            instrumentation.runOnMainSync {
                resumed.addAll(monitor.getActivitiesInStage(Stage.RESUMED))
                listOf(Stage.RESUMED, Stage.PAUSED, Stage.STARTED, Stage.STOPPED)
                    .flatMap { monitor.getActivitiesInStage(it) }
                    .filterTo(left) { it.componentName == top }
                monitor.addLifecycleCallback(recorder)
            }
            if (task != null) {
                task.moveToFront()
            } else {
                val intent = checkNotNull(context.packageManager.getLaunchIntentForPackage(context.packageName))
                context.startActivity(intent.setPackage(null))
            }
            awaitActivities("The app did not come back to the foreground") {
                getActivitiesInStage(Stage.RESUMED).isNotEmpty()
            }
            monitor.removeLifecycleCallback(recorder)
            val returned = resumed.first()
            check(returned in left || left.all { it.isFinishing || it.isDestroyed }) {
                "The app came back on ${returned.componentName}, not on $top, which it was showing before"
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
