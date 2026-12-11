import AmooCore
@testable import AmooTools
import Foundation
import TestCommons
import TestSession
import XCTest

final class LockedDataBuffer: Sendable {
    private let storage = TestValueBox(Data())

    func append(_ data: Data) {
        storage.withValue { $0.append(data) }
    }

    func data() -> Data {
        storage.get()
    }
}

func waitForStdout(
    _ buffer: LockedDataBuffer,
    timeoutNanoseconds: UInt64 = 5_000_000_000,
    condition: @escaping @Sendable (String) -> Bool
) async throws -> Data {
    do {
        return try await waitUntil(
            timeout: .seconds(Double(timeoutNanoseconds) / 1e9),
            pollInterval: .milliseconds(50),
            operation: { buffer.data() },
            matching: { condition(String(data: $0, encoding: .utf8) ?? "<invalid UTF-8>") }
        )
    } catch let timeout as ObservationTimeout<Data> {
        throw StdoutWaitTimeout(capturedOutput: timeout.lastObservation)
    }
}

private struct StdoutWaitTimeout: Error, CustomStringConvertible {
    let capturedOutput: Data
    var description: String {
        let output = String(data: capturedOutput, encoding: .utf8) ?? "<invalid UTF-8>"
        return "Timed out waiting for MCP stdio response. Captured stdout: \(output)"
    }
}

func waitForProcessExit(_ process: Process, timeoutNanoseconds: UInt64) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(Double(timeoutNanoseconds) / 1e9))
    while process.isRunning {
        if Task.isCancelled || ContinuousClock.now >= deadline {
            return false
        }
        do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
    }
    return true
}

/// Every plausible location for the built `amoo` executable, most likely first.
///
/// Multiple candidates exist because the build layout varies with `--build-path`,
/// architecture-specific subdirectories, and Xcode's own output location — and because a
/// contributor testing both a native macOS build and a `--build-path .build-linux` container
/// build from the same checkout can end up with a stale, wrong-format binary at an earlier
/// candidate path. Callers should attempt each in order and fall through past a launch failure
/// rather than trusting the first executable-bit match.
func amooExecutableCandidates() -> [URL] {
    let sourceURL = URL(fileURLWithPath: #filePath)
    let packageRoot =
        sourceURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    let candidates = [
        packageRoot.appendingPathComponent(".build/debug/amoo"),
        packageRoot.appendingPathComponent(".build/out/Products/Debug/amoo"),
        packageRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/amoo"),
        packageRoot.appendingPathComponent(".build-linux/debug/amoo"),
        packageRoot.appendingPathComponent(".build-linux/x86_64-unknown-linux-gnu/debug/amoo"),
        packageRoot.appendingPathComponent(".build-linux/aarch64-unknown-linux-gnu/debug/amoo")
    ]
    return candidates.filter { FileManager.default.isExecutableFile(atPath: $0.path) }
}

/// Mock driver that returns elements triggering audit rules.
actor AuditMockDriver: PlatformDriver {
    private let platform: Platform
    private let geometry: ElementGeometry?
    private let hierarchy: ViewNode?

    init(platform: Platform = .ios, geometry: ElementGeometry? = nil, hierarchy: ViewNode? = nil) {
        self.platform = platform
        self.geometry = geometry
        self.hierarchy = hierarchy
    }

    func currentApp() async throws -> CurrentApp {
        CurrentApp(bundleID: "com.test", targetBundleID: "com.test")
    }

    func elementGeometry() async throws -> ElementGeometry? {
        geometry
    }

    func boot() async throws {}
    func shutdown() async throws {}
    func deviceInfo() async throws -> DeviceInfo {
        DeviceInfo(id: "mock", name: "Mock", platform: platform, osVersion: "17.0", state: .booted)
    }

    func installApp(path _: String) async throws {}
    func launchApp(
        appID _: String,
        arguments _: [String],
        environment _: [String: String]
    ) async throws {}
    func terminateApp(appID _: String) async throws {}
    func uninstallApp(appID _: String) async throws {}

    func tap(at _: Point) async throws {}
    func doubleTap(at _: Point) async throws {}
    func longPress(at _: Point, duration _: Duration) async throws {}
    func tapElement(_: ElementSelector) async throws {}

    func swipe(from _: Point, to _: Point, duration _: Duration) async throws {}
    func swipe(direction _: Direction, distance _: Double, duration _: Duration) async throws {}
    func swipe(
        direction _: Direction,
        distance _: Double,
        duration _: Duration,
        element _: ElementSelector?
    ) async throws {}
    func scroll(direction _: Direction, distance _: Double) async throws {}
    func scrollToElement(_: ElementSelector, direction _: Direction, maxScrolls _: Int) async throws {}

    func pinch(center _: Point, scale _: Double, velocity _: Double, bounds _: Rect?) async throws {}
    func drag(
        from _: Point,
        to _: Point,
        duration _: Duration,
        holdDuration _: Duration
    ) async throws {}

    func typeText(_: String) async throws {}
    func clearText(characterCount _: Int?) async throws {}
    func setText(_: ElementSelector, text _: String) async throws {}

    func pressBack() async throws {}
    func pressHome() async throws {}
    func openURL(_: String) async throws {}

    func findElements(_: ElementSelector) async throws -> [ElementInfo] {
        [
            // Element with empty label and empty id — triggers missing accessibility label
            ElementInfo(id: "", label: "", type: .button, frame: Rect(x: 0, y: 0, width: 30, height: 30)),
            // Small tap target
            ElementInfo(
                id: "tiny", label: "Tiny", type: .button, frame: Rect(x: 10, y: 10, width: 20, height: 20)
            ),
            // Sensitive text field — triggers insecure text field rule
            ElementInfo(id: "password_field", label: "Password", type: .textField),
            // Normal button
            ElementInfo(
                id: "submit_btn",
                label: "Submit",
                type: .button,
                frame: Rect(x: 0, y: 0, width: 100, height: 44)
            )
        ]
    }

    func getViewHierarchy() async throws -> ViewNode {
        hierarchy ?? ViewNode(
            id: "root",
            children: [
                ViewNode(id: "title", label: "Test screen", type: .staticText),
                ViewNode(id: "submit_btn", label: "Submit", type: .button),
                ViewNode(id: "cancel_btn", label: "Cancel", type: .button)
            ]
        )
    }

    func elementExists(_: ElementSelector) async throws -> Bool {
        true
    }

    func waitForElement(_: ElementSelector, timeout _: Duration) async throws {}
    func waitForElementToDisappear(_: ElementSelector, timeout _: Duration) async throws {}
    func isKeyboardVisible() async throws -> Bool {
        false
    }

    func takeScreenshot(format _: ImageFormat) async throws -> ScreenshotData {
        ScreenshotData(bytes: [0xFF])
    }

    func startRecording() async throws -> RecordingSession {
        RecordingSession(id: "rec", deviceID: "mock")
    }

    func stopRecording(_: RecordingSession) async throws {}

    func setPermission(_: PermissionChange) async throws {}
    func setLocation(latitude _: Double, longitude _: Double) async throws {}
    func clearLocation() async throws {}
    func setAppearance(_: Appearance) async throws {}

    func getScreenContext() async throws -> ScreenContext {
        ScreenContext(summary: "Debug mode enabled - Test screen", interactableCount: 4)
    }

    func getInteractableElements() async throws -> [ElementInfo] {
        [
            ElementInfo(id: "submit_btn", label: "Submit", type: .button),
            ElementInfo(id: "cancel_btn", label: "Cancel", type: .button)
        ]
    }

    func findByDescription(_: String) async throws -> [ElementInfo] {
        []
    }

    func listApps() async throws -> [AppInfo] {
        []
    }

    func appState(appID _: String) async throws -> AppState {
        .running
    }
}

actor MockDriver: PlatformDriver {
    var inspectionResponse: AccessibilityInspection?
    var calls: [String] = []
    /// Each directional swipe's distance and duration as sent, `distance/milliseconds`.
    var swipeTravel: [String] = []
    /// Element frame units per point, as a platform reports them; `nil` reports none.
    var geometry: ElementGeometry?

    func setGeometry(_ geometry: ElementGeometry) {
        self.geometry = geometry
    }

    func elementGeometry() async throws -> ElementGeometry? {
        geometry
    }

    /// Frames reported for elements found by id, so gestures that resolve an element have a point.
    var elementFrames: [String: Rect] = [:]

    func setElementFrames(_ frames: [String: Rect]) {
        elementFrames = frames
    }

    /// Types reported for elements found by id; an id not listed reports none.
    var elementTypes: [String: ElementType] = [:]

    func setElementTypes(_ types: [String: ElementType]) {
        elementTypes = types
    }

    /// Exact toolkit types (`XCUIElement.ElementType` names) reported for elements found by id.
    var elementToolkitTypes: [String: String] = [:]
    func setElementToolkitTypes(_ types: [String: String]) { elementToolkitTypes = types }

    /// The text last set on each element by id, reported back as its value.
    var elementValues: [String: String] = [:]

    /// Reported by `screenGeometry`; nil keeps the protocol default, which throws.
    var screenSize: ScreenSize?

    func setScreenSize(_ size: ScreenSize) {
        screenSize = size
    }

    func screenGeometry() async throws -> ScreenSize {
        guard let screenSize else { throw AmooError.notImplemented("screenGeometry") }
        return screenSize
    }

    var launchedAppID: String?

    func boot() async throws {
        calls.append("boot")
    }

    func shutdown() async throws {
        calls.append("shutdown")
    }

    func deviceInfo() async throws -> DeviceInfo {
        DeviceInfo(id: "mock", name: "Mock", platform: .ios, osVersion: "17.0", state: .booted)
    }

    func installApp(path: String) async throws {
        calls.append("install:\(path)")
    }

    func launchApp(appID: String, arguments _: [String], environment _: [String: String]) async throws {
        calls.append("launch:\(appID)")
        launchedAppID = appID
    }

    func terminateApp(appID: String) async throws {
        calls.append("terminate:\(appID)")
    }

    func uninstallApp(appID: String) async throws {
        calls.append("uninstall:\(appID)")
    }

    func tap(at point: Point) async throws {
        calls.append("tap:\(point.x),\(point.y)")
    }

    func doubleTap(at point: Point) async throws {
        calls.append("doubleTap:\(point.x),\(point.y)")
    }

    func longPress(at _: Point, duration _: Duration) async throws {
        calls.append("longPress")
    }

    func tapElement(_: ElementSelector) async throws {
        calls.append("tapElement")
    }

    func swipe(from _: Point, to _: Point, duration _: Duration) async throws {
        calls.append("swipe")
    }

    func swipe(direction: Direction, distance: Double, duration _: Duration) async throws {
        calls.append("swipeInDirection:\(direction):\(distance)")
    }

    func swipe(
        direction: Direction, distance: Double, duration: Duration, element: ElementSelector?
    ) async throws {
        swipeTravel.append("\(distance)/\(duration.milliseconds)")
        let suffix = element.flatMap(\.id).map { ":\($0)" } ?? ""
        calls.append("swipeInDirection:\(direction):\(distance)\(suffix)")
    }

    func scroll(direction: Direction, distance: Double) async throws {
        calls.append("scroll:\(direction):\(distance)")
    }

    func scrollToElement(_: ElementSelector, direction _: Direction, maxScrolls _: Int) async throws {}

    func pinch(center: Point, scale: Double, velocity: Double, bounds: Rect?) async throws {
        let frame = bounds.map { ":\($0.x),\($0.y),\($0.width)x\($0.height)" } ?? ""
        calls.append("pinch:\(center.x),\(center.y):\(scale):\(velocity)\(frame)")
    }

    func drag(from: Point, to: Point, duration: Duration, holdDuration: Duration) async throws {
        calls.append(
            "drag:\(from.x),\(from.y)->\(to.x),\(to.y):\(holdDuration.milliseconds):\(duration.milliseconds)"
        )
    }

    func typeText(_ text: String) async throws {
        calls.append("typeText:\(text)")
    }

    func clearText(characterCount _: Int?) async throws {
        calls.append("clearText")
    }

    func setText(_ selector: ElementSelector, text: String) async throws {
        if let id = selector.id {
            elementValues[id] = text
        }
    }

    func pressBack() async throws {
        calls.append("pressBack")
    }

    func pressHome() async throws {
        calls.append("pressHome")
    }

    func openURL(_ url: String) async throws {
        calls.append("openURL:\(url)")
    }

    func findElements(_ selector: ElementSelector) async throws -> [ElementInfo] {
        let id = selector.id ?? "el"
        return [ElementInfo(
            id: id,
            label: selector.label ?? "label",
            value: elementValues[id],
            type: elementTypes[id],
            frame: elementFrames[id],
            toolkitType: elementToolkitTypes[id]
        )]
    }

    func getViewHierarchy() async throws -> ViewNode {
        ViewNode(id: "root")
    }

    func elementExists(_: ElementSelector) async throws -> Bool {
        true
    }

    func waitForElement(_: ElementSelector, timeout _: Duration) async throws {}
    func waitForElementToDisappear(_: ElementSelector, timeout _: Duration) async throws {}
    func isKeyboardVisible() async throws -> Bool {
        false
    }

    /// Frames returned by successive screenshots before falling back to a constant `[0xFF]`.
    var screenshotFrames: [[UInt8]] = []
    private(set) var screenshotCount = 0

    func setScreenshotFrames(_ frames: [[UInt8]]) {
        screenshotFrames = frames
    }

    func takeScreenshot(format: ImageFormat) async throws -> ScreenshotData {
        screenshotCount += 1
        let bytes = screenshotFrames.isEmpty ? [0xFF] : screenshotFrames.removeFirst()
        return ScreenshotData(bytes: bytes, format: format)
    }

    func startRecording() async throws -> RecordingSession {
        calls.append("recording:start")
        return RecordingSession(id: "rec", deviceID: "mock")
    }

    func stopRecording(_: RecordingSession) async throws {}

    /// Writes a five-second MP4 header, as a recorder's temporary file would hold.
    func stopRecording(sessionID: String) async throws -> String {
        calls.append("recording:stop:\(sessionID)")
        let path = NSTemporaryDirectory() + "mock-recording-\(UUID().uuidString).mp4"
        try VideoFixture.mp4(seconds: 5).write(to: URL(fileURLWithPath: path))
        return path
    }

    func setPermission(_ change: PermissionChange) async throws {
        calls.append("permission:\(change.appID):\(change.permission)")
    }

    func setLocation(latitude: Double, longitude: Double) async throws {
        calls.append("location:\(latitude),\(longitude)")
    }

    func clearLocation() async throws {
        calls.append("clearLocation")
    }

    func setAppearance(_ appearance: Appearance) async throws {
        calls.append("appearance:\(appearance.rawValue)")
    }

    /// What the device reports after a rotation; `nil` means it honoured the request.
    var reportedOrientation: DeviceOrientation?

    func setOrientation(_ orientation: DeviceOrientation) async throws -> DeviceOrientation {
        calls.append("orientation:\(orientation.rawValue)")
        return reportedOrientation ?? orientation
    }

    func pressKey(_ key: KeyboardKey, modifiers: Set<KeyModifier>) async throws {
        calls.append("key:" + (modifiers.sorted().map(\.rawValue) + [key.name]).joined(separator: "+"))
    }

    func stubReportedOrientation(_ orientation: DeviceOrientation?) {
        reportedOrientation = orientation
    }

    func getScreenContext() async throws -> ScreenContext {
        ScreenContext(summary: "Mock screen")
    }

    func getInteractableElements() async throws -> [ElementInfo] {
        []
    }

    func findByDescription(_: String) async throws -> [ElementInfo] {
        []
    }

    func listApps() async throws -> [AppInfo] {
        []
    }

    func appState(appID _: String) async throws -> AppState {
        .running
    }

    func currentApp() async throws -> CurrentApp {
        CurrentApp(
            bundleID: launchedAppID ?? "com.example.frontmost",
            targetBundleID: "com.example.target"
        )
    }
}

// MARK: - Additional test doubles for session, intent, and launch_args tests
