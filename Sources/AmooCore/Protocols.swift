// MARK: - Action Protocols

public protocol TouchActions: Sendable {
    func tap(at point: Point) async throws
    func doubleTap(at point: Point) async throws
    func longPress(at point: Point, duration: Duration) async throws
    func tapElement(_ selector: ElementSelector) async throws
    /// Taps an element resolved in a specific process; `nil` keeps the default resolution.
    func tapElement(_ selector: ElementSelector, appID: String?) async throws
    /// Taps `point` and returns the foreground app's bundle ID the device read right after the tap,
    /// or `nil` when the backend does not report it (the caller then asks with `currentApp()`).
    func tapReportingForeground(at point: Point) async throws -> String?
}

public protocol GestureActions: Sendable {
    func swipe(from: Point, to: Point, duration: Duration) async throws
    func swipe(direction: Direction, distance: Double, duration: Duration) async throws
    func swipe(direction: Direction, distance: Double, duration: Duration, element: ElementSelector?) async throws
    func scroll(direction: Direction, distance: Double) async throws
    func scrollToElement(_ selector: ElementSelector, direction: Direction, maxScrolls: Int) async throws
    /// Two-finger pinch around `center`; `scale` above 1 zooms in. The fingers stay inside `bounds`
    /// (normally the pinched element's frame), or inside the screen when it is nil.
    func pinch(center: Point, scale: Double, velocity: Double, bounds: Rect?) async throws
    func drag(from: Point, to: Point, duration: Duration, holdDuration: Duration) async throws
}

public protocol TextActions: Sendable {
    func typeText(_ text: String) async throws
    func clearText(characterCount: Int?) async throws
    func setText(_ selector: ElementSelector, text: String) async throws
    func setText(_ selector: ElementSelector, text: String, appID: String?) async throws
    /// Presses one hardware-keyboard key, holding `modifiers`, in the frontmost app.
    func pressKey(_ key: KeyboardKey, modifiers: Set<KeyModifier>) async throws
}

public protocol NavigationActions: Sendable {
    func pressBack() async throws
    /// Presses Back and returns the foreground app's bundle ID the device read right after, or
    /// `nil` when the backend does not report it (the caller then asks with `currentApp()`).
    func pressBackReportingForeground() async throws -> String?
    func pressHome() async throws
    func openURL(_ url: String) async throws
}

public protocol Actions: TouchActions, GestureActions, TextActions, NavigationActions, Sendable {}

// MARK: - Device Lifecycle

public protocol DeviceDriver: Sendable {
    func boot() async throws
    func shutdown() async throws
    /// Wakes the display without bypassing the lock screen, returning its observed power/lock state.
    func wake() async throws -> ScreenPowerState
    /// Dismisses a keyguard that needs no credential (swipe or none), returning the observed state.
    /// A PIN, pattern or passphrase is never entered: the state stays `locked` for the caller to hand
    /// back to the person holding the device.
    func dismissKeyguard() async throws -> ScreenPowerState
    func deviceInfo() async throws -> DeviceInfo
}

// MARK: - App Management

public protocol AppManagement: AppLaunchReporting, AppFileTransfer, Sendable {
    func installApp(path: String) async throws
    func launchApp(appID: String, arguments: [String], environment: [String: String]) async throws
    /// Brings a running app back to the foreground, keeping its process and state, unlike ``launchApp``.
    func activateApp(appID: String) async throws
    func terminateApp(appID: String) async throws
    func uninstallApp(appID: String) async throws
    func listApps() async throws -> [AppInfo]
    func appState(appID: String) async throws -> AppState
}

// MARK: - Screen Capture

public protocol ScreenCapture: Sendable {
    /// Captures a screenshot of the current screen.
    ///
    /// `format` is a request, not a guarantee — drivers may ignore it and capture
    /// in a different encoding (e.g. Android always produces PNG). Callers must
    /// consult `ScreenshotData.format` for the encoding actually returned.
    func takeScreenshot(format: ImageFormat) async throws -> ScreenshotData
    /// Captures sized at the source when the driver can; the default captures native pixels.
    func takeScreenshot(_ options: ScreenshotRequestOptions) async throws -> ScreenshotData
    func startRecording() async throws -> RecordingSession
    func stopRecording(sessionID: String) async throws -> String
    /// Best-effort screen power/lock state, or `nil` when a driver can't determine it.
    /// A screenshot of a locked/off screen is otherwise silently indistinguishable from
    /// the app under test actually rendering black.
    func screenState() async throws -> ScreenPowerState?
    /// Whether this driver has a way to read ``screenState()`` at all. When it has none, a `nil` state
    /// says nothing about the device; when it has one, `nil` is a read that failed.
    var canReadScreenState: Bool { get }
}

public extension ScreenCapture {
    var canReadScreenState: Bool {
        false
    }

    func screenState() async throws -> ScreenPowerState? {
        nil
    }
}

// MARK: - Accessibility

public protocol AccessibilityProvider: Sendable {
    /// Runs authored checkpoints and transitions within one bounded service lifetime.
    func inspectAccessibilityJourney(
        appID: String,
        journey: AccessibilityJourney
    ) async throws -> AccessibilityInspection
    /// Executes bounded phases within one service lifetime; never simulates phases with separate calls.
    /// Observes actual TalkBack focus and synthesis requests within one restorable service lifetime.
    func inspectTalkBack(
        appID: String,
        steps: Int,
        direction: String,
        activate: Bool,
        speechExpectations: [AccessibilitySpeechExpectation]
    ) async throws
        -> AccessibilityInspection
    func inspectVoiceOver(appID: String, phases: [VoiceOverPhase]) async throws -> AccessibilityInspection
    func inspectAccessibility(
        appID: String, operation: String, categories: [String], steps: Int, direction: String
    ) async throws -> AccessibilityInspection
    func findElements(_ selector: ElementSelector) async throws -> [ElementInfo]
    func getViewHierarchy() async throws -> ViewNode
    func elementExists(_ selector: ElementSelector) async throws -> Bool
    func waitForElement(_ selector: ElementSelector, timeout: Duration) async throws
    func waitForElementToDisappear(_ selector: ElementSelector, timeout: Duration) async throws
    func isKeyboardVisible() async throws -> Bool
    /// Queries scoped to a specific process. Passing `nil` keeps the default resolution.
    ///
    /// System UI — permission alerts, Sign in with Apple — lives outside the app under test, so a
    /// query that always resolves to the app can never see it.
    func findElements(_ selector: ElementSelector, appID: String?) async throws -> [ElementInfo]
    func getViewHierarchy(appID: String?) async throws -> ViewNode
    /// Bundle/package id hosting system UI on this platform, or `nil` when there is none.
    var systemUIAppID: String? { get }
    /// Where a gesture would land right now, and the bound app under test.
    func currentApp() async throws -> CurrentApp
    /// Rebinds the app under test; `nil` falls back to whatever is frontmost.
    func setTargetApp(bundleID: String?) async throws
    /// Point and pixel geometry of the screen, for converting a position read off a screenshot
    /// into the points that gestures take.
    func screenGeometry() async throws -> ScreenSize
    /// How `ElementInfo.frame` coordinates relate to density-independent units, or `nil` when
    /// the driver cannot establish it. Size heuristics must not guess a unit.
    func elementGeometry() async throws -> ElementGeometry?
    /// Whether the platform's own hit test sends a tap on `element` to it, or `.unsupported` when
    /// the driver cannot ask. Frame overlap in a hierarchy snapshot cannot establish paint order,
    /// so this is the evidence a suspected occlusion is confirmed or dismissed with.
    func hitTest(_ element: ElementInfo, appID: String?) async throws -> HitTestVerdict
}

public extension AccessibilityProvider {
    func elementGeometry() async throws -> ElementGeometry? {
        nil
    }
}

/// Element-frame units per density-independent unit: iOS points, or Android dp (density / 160).
public struct ElementGeometry: Sendable, Equatable {
    /// The density-independent unit frames normalize to: `points` or `dp`.
    public let unit: String
    /// Frame units in one density-independent unit; divide frames by it to normalize.
    public let framesPerUnit: Double

    public init(unit: String, framesPerUnit: Double) {
        self.unit = unit
        self.framesPerUnit = framesPerUnit
    }

    /// The frame expressed in `unit`.
    public func normalized(_ frame: Rect) -> Rect {
        Rect(
            x: frame.x / framesPerUnit,
            y: frame.y / framesPerUnit,
            width: frame.width / framesPerUnit,
            height: frame.height / framesPerUnit
        )
    }
}

/// Frontmost application, plus the app the session bound as the target.
public struct CurrentApp: Sendable, Equatable {
    public let bundleID: String
    public let targetBundleID: String

    public init(bundleID: String, targetBundleID: String) {
        self.bundleID = bundleID
        self.targetBundleID = targetBundleID
    }
}

// MARK: - Configuration

public protocol DeviceConfigurator: Sendable {
    func setPermission(_ change: PermissionChange) async throws
    func setLocation(latitude: Double, longitude: Double) async throws
    func clearLocation() async throws
    func setAppearance(_ appearance: Appearance) async throws
    /// Rotates the device, returning the orientation it reports afterwards — read back, not
    /// echoed, so a request the device ignored is visible to the caller.
    func setOrientation(_ orientation: DeviceOrientation) async throws -> DeviceOrientation
    /// Changes a foldable emulator's or simulator's hinge posture and verifies it with a read; a device
    /// already in `posture` is not touched. `timeout` bounds the change; `nil` uses the driver's default.
    ///
    /// Throws ``PostureChangeFailure`` for every change that does not end in `posture`, a spent budget
    /// included; its `acted` says whether anything was sent to the device. A cancelled change throws
    /// `CancellationError`, and a device with no posture, or none that can be changed,
    /// ``AmooError/unsupportedCapability(key:reason:)``.
    func setPosture(_ posture: DevicePosture, timeout: Duration?) async throws -> PostureChange
    /// Reads a foldable device's hinge posture. Throws only when the device has no posture at all;
    /// a read that cannot settle on one posture returns the candidates it could not separate.
    func posture() async throws -> PostureObservation
    /// Changes a resizable emulator's display preset and reads back its dimensions and density.
    func setDisplayPreset(_ preset: DisplayPreset) async throws -> DeviceDisplayConfiguration
}

// MARK: - AI Context

public protocol AIContextProvider: Sendable {
    func getScreenContext() async throws -> ScreenContext
    func getInteractableElements() async throws -> [ElementInfo]
    func findByDescription(_ description: String) async throws -> [ElementInfo]
}

// MARK: - Composed Driver

public protocol PlatformDriver:
    DeviceDriver,
    AppManagement,
    Actions,
    ScreenCapture,
    AccessibilityProvider,
    DeviceConfigurator,
    DisplaySettingConfigurator,
    AIContextProvider,
    InspectionCapabilityProviding,
    Sendable {
    /// Probes device transport and companion connectivity separately without mutating app state.
    func connectivityHealth() async -> ConnectivityHealth
}

// MARK: - Default Implementations (throw notImplemented)

public extension TouchActions {
    func tap(at _: Point) async throws {
        throw AmooError.notImplemented("tap")
    }

    func doubleTap(at _: Point) async throws {
        throw AmooError.notImplemented("doubleTap")
    }

    func longPress(at _: Point, duration _: Duration) async throws {
        throw AmooError.notImplemented("longPress")
    }

    func tapElement(_ selector: ElementSelector, appID _: String?) async throws {
        try await tapElement(selector)
    }

    func tapElement(_: ElementSelector) async throws {
        throw AmooError.notImplemented("tapElement")
    }

    func tapReportingForeground(at point: Point) async throws -> String? {
        try await tap(at: point)
        return nil
    }
}

public extension GestureActions {
    func swipe(from _: Point, to _: Point, duration _: Duration) async throws {
        throw AmooError.notImplemented("swipe")
    }

    func swipe(direction: Direction, distance: Double, duration: Duration) async throws {
        try await swipe(direction: direction, distance: distance, duration: duration, element: nil)
    }

    func swipe(
        direction _: Direction,
        distance _: Double,
        duration _: Duration,
        element _: ElementSelector?
    ) async throws {
        throw AmooError.notImplemented("swipe(direction:element:)")
    }

    func scroll(direction _: Direction, distance _: Double) async throws {
        throw AmooError.notImplemented("scroll")
    }

    func scrollToElement(_: ElementSelector, direction _: Direction, maxScrolls _: Int) async throws {
        throw AmooError.notImplemented("scrollToElement")
    }

    func pinch(center _: Point, scale _: Double, velocity _: Double, bounds _: Rect?) async throws {
        throw AmooError.notImplemented("pinch")
    }

    func drag(from _: Point, to _: Point, duration _: Duration, holdDuration _: Duration) async throws {
        throw AmooError.notImplemented("drag")
    }
}

public extension TextActions {
    func typeText(_: String) async throws {
        throw AmooError.notImplemented("typeText")
    }

    func clearText(characterCount _: Int?) async throws {
        throw AmooError.notImplemented("clearText")
    }

    /// Scope-aware text entry. Backends must explicitly support non-default app targets.
    func setText(_ selector: ElementSelector, text: String, appID: String?) async throws {
        guard appID == nil else { throw AmooError.notImplemented("scoped setText") }
        try await setText(selector, text: text)
    }

    func setText(_: ElementSelector, text _: String) async throws {
        throw AmooError.notImplemented("setText")
    }

    func pressKey(_: KeyboardKey, modifiers _: Set<KeyModifier>) async throws {
        throw AmooError.notImplemented("pressKey")
    }
}

public extension NavigationActions {
    func pressBack() async throws {
        throw AmooError.notImplemented("pressBack")
    }

    func pressBackReportingForeground() async throws -> String? {
        try await pressBack()
        return nil
    }

    func pressHome() async throws {
        throw AmooError.notImplemented("pressHome")
    }

    func openURL(_: String) async throws {
        throw AmooError.notImplemented("openURL")
    }
}

public extension DeviceDriver {
    func dismissKeyguard() async throws -> ScreenPowerState {
        throw AmooError.unsupportedCapability(
            key: "device.dismissKeyguard",
            reason: "Keyguard dismissal is not supported by this driver."
        )
    }

    func wake() async throws -> ScreenPowerState {
        throw AmooError.unsupportedCapability(
            key: "device.wake",
            reason: "Device wake is not supported by this driver."
        )
    }

    func boot() async throws {
        throw AmooError.notImplemented("boot")
    }

    func shutdown() async throws {
        throw AmooError.notImplemented("shutdown")
    }

    func deviceInfo() async throws -> DeviceInfo {
        throw AmooError.notImplemented("deviceInfo")
    }
}

public extension AppManagement {
    func installApp(path _: String) async throws {
        throw AmooError.notImplemented("installApp")
    }

    func launchApp(appID _: String, arguments _: [String], environment _: [String: String]) async throws {
        throw AmooError.notImplemented("launchApp")
    }

    func activateApp(appID _: String) async throws {
        throw AmooError.notImplemented("activateApp")
    }

    func terminateApp(appID _: String) async throws {
        throw AmooError.notImplemented("terminateApp")
    }

    func uninstallApp(appID _: String) async throws {
        throw AmooError.notImplemented("uninstallApp")
    }

    func listApps() async throws -> [AppInfo] {
        throw AmooError.notImplemented("listApps")
    }

    func appState(appID _: String) async throws -> AppState {
        throw AmooError.notImplemented("appState")
    }
}

public extension ScreenCapture {
    func takeScreenshot(format _: ImageFormat) async throws -> ScreenshotData {
        throw AmooError.notImplemented("takeScreenshot")
    }

    func startRecording() async throws -> RecordingSession {
        throw AmooError.notImplemented("startRecording")
    }

    func stopRecording(sessionID _: String) async throws -> String {
        throw AmooError.notImplemented("stopRecording")
    }
}

public extension AccessibilityProvider {
    func findElements(_: ElementSelector) async throws -> [ElementInfo] {
        throw AmooError.notImplemented("findElements")
    }

    func getViewHierarchy() async throws -> ViewNode {
        throw AmooError.notImplemented("getViewHierarchy")
    }

    func elementExists(_: ElementSelector) async throws -> Bool {
        throw AmooError.notImplemented("elementExists")
    }

    func waitForElement(_: ElementSelector, timeout _: Duration) async throws {
        throw AmooError.notImplemented("waitForElement")
    }

    func waitForElementToDisappear(_: ElementSelector, timeout _: Duration) async throws {
        throw AmooError.notImplemented("waitForElementToDisappear")
    }

    func isKeyboardVisible() async throws -> Bool {
        throw AmooError.notImplemented("isKeyboardVisible")
    }

    /// A driver without scoped queries answers only for the default resolution: reading the app under
    /// test instead of the process asked for would report the wrong screen.
    func findElements(_ selector: ElementSelector, appID: String?) async throws -> [ElementInfo] {
        guard appID == nil else { throw AmooError.notImplemented("findElements(appID:)") }
        return try await findElements(selector)
    }

    func getViewHierarchy(appID: String?) async throws -> ViewNode {
        guard appID == nil else { throw AmooError.notImplemented("getViewHierarchy(appID:)") }
        return try await getViewHierarchy()
    }

    var systemUIAppID: String? {
        nil
    }

    func currentApp() async throws -> CurrentApp {
        throw AmooError.notImplemented("currentApp")
    }

    func setTargetApp(bundleID _: String?) async throws {
        throw AmooError.notImplemented("setTargetApp")
    }

    func screenGeometry() async throws -> ScreenSize {
        throw AmooError.notImplemented("screenGeometry")
    }
}

public extension AIContextProvider {
    func getScreenContext() async throws -> ScreenContext {
        throw AmooError.notImplemented("getScreenContext")
    }

    func getInteractableElements() async throws -> [ElementInfo] {
        throw AmooError.notImplemented("getInteractableElements")
    }

    func findByDescription(_: String) async throws -> [ElementInfo] {
        throw AmooError.notImplemented("findByDescription")
    }
}
