import AdbKit
import AmooCore
import Foundation
import MobileDevices

public extension ADBRunning {
    /// Resumes `appID`'s task without stopping its process or clearing its activities, and returns whether
    /// `am` said it did. `false` means Android started an Activity instead, as it does when the app has no
    /// task left.
    ///
    /// Android resumes a task only for the intent it takes as the one that started it; another one puts
    /// a second copy of the launcher Activity on top. A tap on the launcher icon and amoo's own launch,
    /// which names the component alone, start a task with different intents, so this sends the one the
    /// task has.
    func activate(serial: String?, appID: String) async throws -> Bool {
        let device = serial.map { ["-s", $0] } ?? []
        let resolved = try await run(device + AndroidDeviceManager.resolveLauncherArguments(package: appID))
        guard let component = AndroidDeviceManager.parseLauncherComponent(resolved.stdout, package: appID) else {
            throw AmooError.commandFailed(
                command: "activate \(appID)", output: "\(appID) has no launcher activity to bring to the front."
            )
        }
        let recents = try? await run(device + ["shell", "dumpsys", "activity", "recents"])
        var intent = AdbIntent(component: component)
        if AndroidTaskIntent.hasAction(appID: appID, recents: recents?.stdout ?? "") {
            intent.action = "android.intent.action.MAIN"
            intent.categories = ["android.intent.category.LAUNCHER"]
        }
        // The launcher's own flags: FLAG_ACTIVITY_NEW_TASK and FLAG_ACTIVITY_RESET_TASK_IF_NEEDED.
        intent.flags = [.raw(0x1020_0000)]
        let started = try await run(device + Adb().amStartActivity(intent).command().arguments)
        return AndroidTaskIntent.resumedTask(started.stdout + started.stderr)
    }
}

/// Reads what `dumpsys activity recents` and `am start` say of an app's task.
enum AndroidTaskIntent {
    /// Whether the intent that started `appID`'s most recent task has an action, as a launcher icon's
    /// does. `false` for amoo's launch, which names only the component, and when no task was found.
    static func hasAction(appID: String, recents: String) -> Bool {
        recents.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("intent={") && $0.contains("cmp=\(appID)/") }?
            .contains("act=") ?? false
    }

    /// Whether `am start` said it brought a task to the front, or found it there, and started nothing.
    static func resumedTask(_ output: String) -> Bool {
        output.contains("brought to the front") || output.contains("delivered to currently running top-most instance")
    }
}
