import AmooCore
import AndroidDriver
import CompanionProtocol
import Foundation
import MobileDevices
import ProcessRunner
import XCTest

actor MockEmulatorRunner: EmulatorRunning {
    private(set) var launches: [String] = []
    /// When set, `launchProcess` hands this back so boot waits can watch the "process".
    var handle: EmulatorInstance?
    private var registrations: [[AndroidEmulatorRegistration]] = [[]]

    func stubRegistrations(_ snapshots: [[AndroidEmulatorRegistration]]) {
        registrations = snapshots
    }

    func runningEmulators() async throws -> [AndroidEmulatorRegistration] {
        if registrations.count > 1 {
            return registrations.removeFirst()
        }
        return registrations.first ?? []
    }

    func setHandle(_ handle: EmulatorInstance?) {
        self.handle = handle
    }

    func launchProcess(avdName: String, port: Int) async throws -> EmulatorInstance? {
        launches.append("\(avdName):\(port)")
        return handle
    }

    func launch(avdName: String, port: Int) async throws {
        launches.append("\(avdName):\(port)")
    }
}

actor MockAndroidCLIRunner: AndroidCLIRunning {
    private var elements: [AndroidLayoutSnapshotElement]
    private var error: Error?
    private var layoutCalls: [String?] = []

    init(elements: [AndroidLayoutSnapshotElement] = [], error: Error? = nil) {
        self.elements = elements
        self.error = error
    }

    func version() async throws -> String {
        "1.1.16919734"
    }

    func layout(device: String?) async throws -> [AndroidLayoutSnapshotElement] {
        layoutCalls.append(device)
        if let error {
            throw error
        }
        return elements
    }

    func captureScreen(device _: String?, output _: String, annotated _: Bool) async throws {}

    func resolveScreen(screenshot _: String, instruction: String) async throws -> String {
        instruction
    }

    func calls() -> [String?] {
        layoutCalls
    }
}

struct SwipeCall {
    let from: Point
    let to: Point
    let duration: Duration
}

struct SwipeDirectionCall {
    let direction: Direction
    let distance: Double
    let duration: Duration
    let element: ElementSelector?
}

struct ActionCallsSummary {
    let doubleTapPoints: [Point]
    let longPresses: [(point: Point, duration: Duration)]
    let tappedElements: [ElementSelector]
    let swipes: [SwipeCall]
    let scrolls: [(direction: Direction, distance: Double)]
    let typedTexts: [String]
    let clearTextRequests: [Int?]
    let pressBackCount: Int
}

actor MockCompanionClient: CompanionClient {
    private var _doubleTapPoints: [Point] = []
    private var _longPresses: [(point: Point, duration: Duration)] = []
    private var _tappedElements: [ElementSelector] = []
    private var _swipes: [SwipeCall] = []
    private var _scrolls: [(direction: Direction, distance: Double)] = []
    private var _typedTexts: [String] = []
    private var _clearTextRequests: [Int?] = []
    private var _pressBackCount = 0
    private var _findElementsResponses: [[ElementInfo]] = []
    private var _waitForElementCalls: [(selector: ElementSelector, timeout: Duration)] = []
    private var _waitsForAbsenceOnDevice = false
    private var _keyboardVisible = false
    private var _interactableElements: [ElementInfo] = []
    private var _findByDescriptionResults: [ElementInfo] = []
    private var _hierarchy = ViewNode(id: "root")
    private var _hierarchyCallCount = 0
    private var inspectionError: ProcessRunnerError?

    func startSession() async throws {}
    func getCapabilities() async throws -> [CapabilityDescriptor] {
        []
    }

    func endSession() async throws {}

    func tap(at _: Point) async throws {}
    func doubleTap(at point: Point) async throws {
        _doubleTapPoints.append(point)
    }

    func longPress(at point: Point, duration: Duration) async throws {
        _longPresses.append((point, duration))
    }

    func tapElement(_ selector: ElementSelector, appID _: String?, candidateBundleIDs _: [String]) async throws {
        _tappedElements.append(selector)
    }

    func swipe(from: Point, to: Point, duration: Duration) async throws {
        _swipes.append(SwipeCall(from: from, to: to, duration: duration))
    }

    private var _swipeDirections: [SwipeDirectionCall] = []

    var swipeDirections: [SwipeDirectionCall] {
        _swipeDirections
    }

    func swipeInDirection(
        _ direction: Direction,
        distance: Double,
        duration: Duration,
        element: ElementSelector?
    ) async throws {
        _swipeDirections.append(
            SwipeDirectionCall(direction: direction, distance: distance, duration: duration, element: element)
        )
    }

    func scroll(direction: Direction, distance: Double) async throws {
        _scrolls.append((direction, distance))
    }

    func typeText(_ text: String) async throws {
        _typedTexts.append(text)
    }

    func clearText(characterCount: Int?) async throws {
        _clearTextRequests.append(characterCount)
    }

    func pressBack() async throws {
        _pressBackCount += 1
    }

    func pressHome() async throws {}

    func findElements(
        _ selector: ElementSelector,
        appID _: String?,
        candidateBundleIDs _: [String]
    ) async throws -> [ElementInfo] {
        if let inspectionError {
            throw inspectionError
        }
        if !_findElementsResponses.isEmpty {
            return _findElementsResponses.removeFirst()
        }
        return []
    }

    func getViewHierarchy(appID _: String?, candidateBundleIDs _: [String]) async throws -> ViewNode {
        _hierarchyCallCount += 1
        if let inspectionError {
            throw inspectionError
        }
        return _hierarchy
    }

    func waitForElement(
        _ selector: ElementSelector,
        timeout: Duration,
        appID _: String?,
        candidateBundleIDs _: [String]
    ) async throws {
        _waitForElementCalls.append((selector, timeout))
    }

    func waitForElementToDisappear(
        _ selector: ElementSelector,
        timeout: Duration,
        appID _: String?,
        candidateBundleIDs _: [String]
    ) async throws {
        guard _waitsForAbsenceOnDevice else { throw AmooError.notImplemented("waitForElementToDisappear") }
        _waitForElementCalls.append((selector, timeout))
    }

    func isKeyboardVisible() async throws -> Bool {
        _keyboardVisible
    }

    func takeScreenshot() async throws -> ScreenshotData {
        ScreenshotData(bytes: [0xAB])
    }

    func getScreenContext() async throws -> ScreenContext {
        ScreenContext(summary: "Empty screen context")
    }

    func getInteractableElements() async throws -> [ElementInfo] {
        _interactableElements
    }

    func findByDescription(_: String) async throws -> [ElementInfo] {
        _findByDescriptionResults
    }

    func actionCalls() -> ActionCallsSummary {
        ActionCallsSummary(
            doubleTapPoints: _doubleTapPoints,
            longPresses: _longPresses,
            tappedElements: _tappedElements,
            swipes: _swipes,
            scrolls: _scrolls,
            typedTexts: _typedTexts,
            clearTextRequests: _clearTextRequests,
            pressBackCount: _pressBackCount
        )
    }

    func setFindElementsResponses(_ responses: [[ElementInfo]]) {
        _findElementsResponses = responses
    }

    func setWaitsForAbsenceOnDevice(_ enabled: Bool) {
        _waitsForAbsenceOnDevice = enabled
    }

    func waitForElementCalls() -> [(selector: ElementSelector, timeout: Duration)] {
        _waitForElementCalls
    }

    func setKeyboardVisible(_ visible: Bool) {
        _keyboardVisible = visible
    }

    func setInteractableElements(_ elements: [ElementInfo]) {
        _interactableElements = elements
    }

    func setFindByDescriptionResults(_ elements: [ElementInfo]) {
        _findByDescriptionResults = elements
    }

    func setHierarchy(_ hierarchy: ViewNode) {
        _hierarchy = hierarchy
    }

    func setInspectionError(_ error: ProcessRunnerError?) {
        inspectionError = error
    }

    func hierarchyCallCount() -> Int {
        _hierarchyCallCount
    }
}
