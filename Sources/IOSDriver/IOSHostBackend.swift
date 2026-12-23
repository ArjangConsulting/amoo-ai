import AmooCore
import Foundation

/// Host-side operations that differ between an iOS *simulator* and a *physical device*.
///
/// Everything the companion handles (taps, gestures, accessibility) is identical on both,
/// because it runs inside the app under XCUITest. What differs is what the *host* can do
/// from outside: simulators are driven by `simctl`, devices by `devicectl`, and the two
/// tools do not cover the same ground.
///
/// The one genuine capability gap is ``setPermission(device:change:)`` — `simctl privacy`
/// has no `devicectl` counterpart, so the physical-device backend rejects it rather than
/// silently doing nothing.
public protocol IOSHostBackend: Sendable {
    // Device lifecycle
    func boot(device: String) async throws
    func shutdown(device: String) async throws
    func deviceInfo(device: String) async throws -> DeviceInfo

    // App management
    func installApp(device: String, path: String) async throws
    func launchApp(
        device: String,
        appID: String,
        arguments: [String],
        environment: [String: String]
    ) async throws
    /// Brings a running app to the foreground without terminating it.
    func activateApp(device: String, appID: String) async throws
    func terminateApp(device: String, appID: String) async throws
    func uninstallApp(device: String, appID: String) async throws
    func listApps(device: String) async throws -> [AppInfo]
    /// Copies a file out of an installed app's storage to the host.
    func pullAppFile(device: String, request: AppFileRequest) async throws -> PulledAppFile

    // Capture
    func screenshot(device: String, format: ImageFormat) async throws -> ScreenshotData
    func startRecording(device: String, outputPath: String) async throws -> Int32
    func stopRecording(pid: Int32) async throws

    /// File extension the backend's recorder writes. `simctl` produces QuickTime `.mov`;
    /// `devicectl` requires the destination to be `.mp4` and errors otherwise.
    var recordingFileExtension: String { get }

    // Configuration
    func setPermission(device: String, change: PermissionChange) async throws
    func setLocation(device: String, latitude: Double, longitude: Double) async throws
    func clearLocation(device: String) async throws
    func setAppearance(device: String, appearance: Appearance) async throws
    func openURL(device: String, url: String) async throws
    /// The device's current value for `setting`. Only a backend that can read a setting may change it
    /// on behalf of a check, because the check has to put the original back.
    func displaySetting(device: String, setting: DisplaySetting) async throws -> String
    /// Changes `setting` and returns the value the device reports afterwards.
    func setDisplaySetting(device: String, setting: DisplaySetting, value: String) async throws -> String
    /// The device's hinge posture, read from the host. Throws only when the device has no posture.
    func posture(device: String) async throws -> PostureObservation
    /// Folds the device into `posture` and verifies it with a read. `timeout` bounds the whole change;
    /// `nil` uses the backend's default. Throws ``PostureChangeFailure`` when it does not end there.
    func setPosture(device: String, posture: DevicePosture, timeout: Duration?) async throws -> PostureChange
}

public extension IOSHostBackend {
    func activateApp(device _: String, appID _: String) async throws {
        throw AmooError.unsupportedCapability(
            key: "app.activate",
            reason: "This device cannot bring a running app back to the foreground."
        )
    }

    func pullAppFile(device _: String, request _: AppFileRequest) async throws -> PulledAppFile {
        throw AmooError.unsupportedCapability(
            key: "app.files",
            reason: "This device cannot copy files out of an app's storage."
        )
    }

    func displaySetting(device _: String, setting: DisplaySetting) async throws -> String {
        throw AmooError.unsupportedCapability(
            key: "config.\(setting.rawValue)",
            reason: "This device cannot report its \(setting.rawValue) setting."
        )
    }

    func setDisplaySetting(device _: String, setting: DisplaySetting, value _: String) async throws -> String {
        throw AmooError.unsupportedCapability(
            key: "config.\(setting.rawValue)",
            reason: "This device cannot change its \(setting.rawValue) setting."
        )
    }

    func posture(device _: String) async throws -> PostureObservation {
        throw AmooError.unsupportedCapability(key: "device.posture", reason: "This device has no hinge posture.")
    }

    func setPosture(device _: String, posture _: DevicePosture, timeout _: Duration?) async throws -> PostureChange {
        throw AmooError.unsupportedCapability(
            key: "device.posture.set", reason: "This device's posture cannot be changed from the host."
        )
    }
}
