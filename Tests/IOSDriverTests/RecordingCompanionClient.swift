import AmooCore
import CompanionProtocol

/// A companion that writes down each call it gets, with the app it was scoped to.
actor RecordingCompanionClient: CompanionClient {
    private(set) var calls: [String] = []
    private let app: CurrentAppInfo
    private let failure: (any Error)?

    /// `failure` is thrown by the capability read and by every key press.
    init(
        app: CurrentAppInfo = CurrentAppInfo(bundleID: "", targetBundleID: ""),
        failure: (any Error)? = nil
    ) {
        self.app = app
        self.failure = failure
    }

    func startSession() async throws {}
    func endSession() async throws {}

    func getCapabilities() async throws -> [CapabilityDescriptor] {
        if let failure {
            throw failure
        }
        return []
    }

    func tap(at point: Point) async throws {
        calls.append("tap \(point.x),\(point.y)")
    }

    func swipe(from _: Point, to _: Point, duration _: Duration) async throws {}
    func typeText(_: String) async throws {}
    func pressBack() async throws {}

    func getScreenContext() async throws -> ScreenContext {
        ScreenContext(summary: "")
    }

    func tapElement(_ selector: ElementSelector, appID: String?, candidateBundleIDs _: [String]) async throws {
        calls.append("tapElement \(selector.id ?? "-") in \(appID ?? "any")")
    }

    func hitTest(
        _ element: ElementInfo,
        appID: String?,
        candidateBundleIDs _: [String]
    ) async throws -> HitTestVerdict {
        calls.append("hitTest \(element.id) in \(appID ?? "any")")
        return .notHittable
    }

    func drag(from: Point, to: Point, duration: Duration, holdDuration: Duration) async throws {
        calls.append("drag \(from.x)>\(to.x) \(duration.milliseconds)ms hold \(holdDuration.milliseconds)ms")
    }

    func pinch(center: Point, scale: Double, velocity: Double, bounds: Rect?) async throws {
        calls.append("pinch \(center.x) x\(scale) v\(velocity) in \(bounds?.width ?? 0)")
    }

    func findElements(
        _ selector: ElementSelector,
        appID: String?,
        candidateBundleIDs _: [String]
    ) async throws -> [ElementInfo] {
        calls.append("findElements \(selector.id ?? "-") in \(appID ?? "any")")
        return []
    }

    func getViewHierarchy(appID: String?, candidateBundleIDs _: [String]) async throws -> ViewNode {
        calls.append("getViewHierarchy in \(appID ?? "any")")
        return ViewNode(id: "root")
    }

    func currentApp() async throws -> CurrentAppInfo {
        app
    }

    func setTargetApp(bundleID: String?) async throws {
        calls.append("setTargetApp \(bundleID ?? "none")")
    }

    func setOrientation(_ orientation: DeviceOrientation) async throws -> DeviceOrientation {
        calls.append("setOrientation \(orientation.rawValue)")
        return orientation
    }

    func pressKey(_ key: KeyboardKey, modifiers: Set<KeyModifier>) async throws {
        calls.append("pressKey \((modifiers.sorted().map(\.rawValue) + [key.name]).joined(separator: "+"))")
        if let failure {
            throw failure
        }
    }

    func screenInfo() async throws -> ScreenGeometry {
        ScreenGeometry(widthPoints: 100, heightPoints: 200, widthPixels: 300, heightPixels: 600, scale: 3)
    }

    func inspectVoiceOver(appID: String, phases: [VoiceOverPhase]) async throws -> AccessibilityInspection {
        calls.append("inspectVoiceOver \(appID) phases \(phases.count)")
        return AccessibilityInspection(status: "pass", provider: "test")
    }

    func inspectAccessibilityJourney(
        appID: String,
        journey: AccessibilityJourney
    ) async throws -> AccessibilityInspection {
        calls.append("inspectAccessibilityJourney \(appID) \(journey.id)")
        return AccessibilityInspection(status: "observed", provider: "test")
    }

    func inspectAccessibility(
        appID: String,
        operation: String,
        categories _: [String],
        steps: Int,
        direction: String
    ) async throws -> AccessibilityInspection {
        calls.append("inspectAccessibility \(appID) \(operation) \(steps) \(direction)")
        return AccessibilityInspection(status: "pass", provider: "test")
    }
}
