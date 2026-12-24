import Foundation
import MobileDeviceHub

/// How amoo uses Xcode's Device Hub: which copy, and what to tell a person when it cannot be used.
public enum DeviceHubSupport {
    /// Names the Device Hub app bundle to use instead of the automatic pick.
    public static let applicationEnvironmentKey = "AMOO_DEVICE_HUB_PATH"

    /// The Device Hub controller for this host, using the copy `AMOO_DEVICE_HUB_PATH` names, if any.
    public static func controller(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> any DeviceHubControlling {
        DeviceHubController.system(application: chosenApplication(environment: environment))
    }

    static func chosenApplication(environment: [String: String]) -> String? {
        environment[applicationEnvironmentKey].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// What a person can do about `error`; `udid` names the simulator when one is involved.
    public static func recovery(for error: DeviceHubError, udid: String? = nil) -> String {
        switch error {
        case let .unavailable(availability):
            recovery(for: availability)
        case .launchFailed:
            "Open Device Hub once by hand (Xcode > Open Developer Tool > Device Hub), then run this step again."
        case .busy:
            "Another process is using Device Hub. Run this step again in a moment."
        case .deviceNotShown:
            "In Device Hub, show the main window's sidebar and clear its search and filter so"
                + " \(udid ?? "the simulator") is listed, or open that device in a compact window. If Device Hub has"
                + " no main window, open one with File > New Window: amoo could not."
        case .nameAmbiguous:
            "Rename one of the two simulators (`xcrun simctl rename <udid> <new name>`) or shut one down."
        case .controlsMissing:
            "Fold the device by hand. If Device Hub does show Closed, Partially Open and Open buttons for it, this"
                + " Xcode's Device Hub has a layout amoo does not know."
        case .selectionChanged:
            "Leave Device Hub's selected device alone for a few seconds and run this step again."
        case .timedOut:
            "Run this step again without timeout_ms, or with a longer one: the first fold of a new simulator can"
                + " take a minute and a half. If it times out again, bring Device Hub to the front once so it"
                + " finishes loading the device."
        case .accessibility:
            "Bring Device Hub to the front once so it finishes loading the device, then run this step again."
        }
    }

    private static func recovery(for availability: DeviceHubAvailability) -> String {
        switch availability {
        case .running, .launchable:
            "Run this step again."
        case .unsupportedHost:
            "Run amoo on the Mac that hosts the simulator."
        case .noDesktopSession:
            "Run amoo from an app in the Mac's desktop session; Device Hub cannot be reached from here."
        case let .accessibilityNotGranted(hostApp):
            "Grant Accessibility to "
                + (hostApp.map { "\"\($0)\"" } ?? "the app amoo runs in (your terminal, or the app hosting your agent)")
                + " in System Settings > Privacy & Security > Accessibility, then quit and reopen that app. If amoo"
                + " was started another way (tmux, ssh, a background service), grant it to the app that started it."
        case .notInstalled:
            "Install Xcode 27 or later, which includes Device Hub."
        case .multipleCopies:
            "Set \(applicationEnvironmentKey) to the path of the copy to use, then run this step again."
        case .chosenCopyInvalid:
            "Set \(applicationEnvironmentKey) to a Device Hub app bundle, or unset it so amoo picks the copy."
        case .chosenCopyNotRunning:
            "Quit the running Device Hub, or set \(applicationEnvironmentKey) to the running copy's path."
        }
    }
}
