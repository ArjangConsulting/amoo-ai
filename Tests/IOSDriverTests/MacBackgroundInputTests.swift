import AmooCore
import CompanionProtocol
import Foundation
import IOSDriver
import XCTest

final class MacBackgroundInputTests: XCTestCase {
    private let appID = "com.example.notes"

    /// A step the background can do never reaches the companion, so the cursor and the frontmost
    /// app are left alone and nothing is said about it.
    func testABackgroundTapPressesTheLaunchedAppWithoutTheCompanion() async throws {
        let input = FakeBackgroundInput()
        let driver = try await launchedDriver(input: input)

        let notes = try await collectingNotes { try await driver.tap(at: Point(x: 10, y: 20)) }

        XCTAssertEqual(input.presses, ["\(appID)@10,20"])
        XCTAssertEqual(notes, [])
        XCTAssertEqual(input.cursorMoves, [])
    }

    /// A step the background cannot do runs through the companion, then puts the cursor back where
    /// the user left it and says why it ran in the foreground.
    func testAStepTheBackgroundCannotDoRunsInTheForegroundAndPutsTheCursorBack() async throws {
        let input =
            FakeBackgroundInput(result: .needsForeground(reason: "nothing in com.example.notes has keyboard focus"))
        let companion = MockCompanionClient()
        let driver = try await launchedDriver(input: input, companion: companion)

        let notes = try await collectingNotes { try await driver.typeText("hello") }

        let typed = await companion.actionCalls().typedTexts
        XCTAssertEqual(typed, ["hello"])
        XCTAssertEqual(input.typed, ["\(appID):hello"])
        XCTAssertEqual(notes, [
            "type_text ran in the foreground, moving the cursor and bringing the app to the front:"
                + " nothing in com.example.notes has keyboard focus."
        ])
        XCTAssertEqual(input.cursorMoves, [FakeBackgroundInput.userCursor])
    }

    /// A background step that throws may have partly reached the app (a press with no answer) or
    /// was cancelled: it stops there, and the companion never repeats it.
    func testABackgroundStepThatThrowsIsNotRepeatedInTheForeground() async throws {
        let input = FakeBackgroundInput(stepError: CancellationError())
        let companion = MockCompanionClient()
        let driver = try await launchedDriver(input: input, companion: companion)

        var thrown: (any Error)?
        let notes = try await collectingNotes {
            do {
                try await driver.typeText("hello")
            } catch {
                thrown = error
            }
        }

        XCTAssertTrue(thrown is CancellationError, "\(String(describing: thrown))")
        XCTAssertEqual(input.typed, ["\(appID):hello"])
        let typed = await companion.actionCalls().typedTexts
        XCTAssertEqual(typed, [])
        XCTAssertEqual(notes, [])
        XCTAssertEqual(input.cursorMoves, [])
    }

    func testAStepWithNoBackgroundFormRunsInTheForegroundEveryTime() async throws {
        let input = FakeBackgroundInput()
        let companion = MockCompanionClient()
        let driver = try await launchedDriver(input: input, companion: companion)

        let notes = try await collectingNotes { try await driver.doubleTap(at: Point(x: 1, y: 2)) }

        let doubleTaps = await companion.actionCalls().doubleTapPoints
        XCTAssertEqual(doubleTaps, [Point(x: 1, y: 2)])
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].contains("double_tap has no background form on a Mac"), notes[0])
        XCTAssertEqual(input.cursorMoves, [FakeBackgroundInput.userCursor])
    }

    /// With no app to address, the background never falls back to the frontmost app, which is
    /// the user's.
    func testWithoutABoundAppTheStepRunsInTheForeground() async throws {
        let input = FakeBackgroundInput()
        let driver = IOSDriver(
            companion: MockCompanionClient(),
            backend: MacHostBackend(workspace: FakeMacWorkspace(), activatesOnLaunch: false),
            deviceID: MacHostBackend.deviceID,
            macBackground: input
        )

        let notes = try await collectingNotes { try await driver.tap(at: Point(x: 3, y: 4)) }

        XCTAssertEqual(input.presses, [])
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].contains("no app is bound to the session"), notes[0])
    }

    func testAForegroundDriverNeverUsesBackgroundInput() async throws {
        let companion = MockCompanionClient()
        let driver = IOSDriver.mac(companion: companion, input: .foreground)

        let notes = try await collectingNotes { try await driver.typeText("hi") }

        let typed = await companion.actionCalls().typedTexts
        XCTAssertEqual(typed, ["hi"])
        XCTAssertEqual(notes, [])
    }

    /// `set_text` replaces the field where a click on it would land, and leaves a selector that
    /// matches several fields to the companion, which reports the ambiguity as in the foreground.
    func testSetTextReplacesTheOneMatchingFieldAtItsHitPoint() async throws {
        let input = FakeBackgroundInput()
        let companion = MockCompanionClient()
        let driver = try await launchedDriver(input: input, companion: companion)
        let field = ElementInfo(
            id: "title",
            label: "Title",
            frame: Rect(x: 0, y: 0, width: 100, height: 20),
            hitPoint: Point(x: 5, y: 6)
        )
        await companion.setFindElementsResponses([[field], [field, field]])

        try await driver.setText(ElementSelector(id: "title"), text: "hello", appID: appID)
        let notes = try await collectingNotes {
            try await driver.setText(ElementSelector(id: "title"), text: "again", appID: appID)
        }

        XCTAssertEqual(input.replaced, ["\(appID)@5,6:hello"])
        let fallback = await companion.lastSetTextContext
        XCTAssertEqual(fallback?.text, "again")
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].contains("the selector does not match exactly one field"), notes[0])
    }

    /// Screenshots come from the host so they show the app, not the windows covering it; a failed
    /// host capture falls back to the companion's whole-display capture and says so.
    func testScreenshotsAreTheAppsOwnWindowsAndAFailureFallsBackWithAWarning() async throws {
        let input = FakeBackgroundInput()
        let driver = try await launchedDriver(input: input)

        let captured = try await driver.takeScreenshot(ScreenshotRequestOptions(format: .png))
        XCTAssertEqual(captured.bytes, FakeBackgroundInput.screenshotBytes)

        input.screenshotError = AmooError.commandFailed(command: "screenshot", output: "no permission")
        var fallback: ScreenshotData?
        let notes = try await collectingNotes {
            fallback = try await driver.takeScreenshot(ScreenshotRequestOptions(format: .png))
        }
        XCTAssertEqual(fallback?.bytes, [0xFF])
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].hasPrefix("take_screenshot captured the whole display"), notes[0])
    }

    /// A selector is pressed where a click on its element lands: its hit point, else its centre. One that
    /// matches nothing goes to the companion, which says why.
    func testTapElementPressesTheOneMatchAtItsCentre() async throws {
        let input = FakeBackgroundInput()
        let companion = MockCompanionClient()
        let driver = try await launchedDriver(input: input, companion: companion)
        let button = ElementInfo(id: "save", label: "Save", frame: Rect(x: 10, y: 20, width: 100, height: 40))
        await companion.setFindElementsResponses([[button], []])

        try await driver.tapElement(ElementSelector(id: "save"))
        let notes = try await collectingNotes { try await driver.tapElement(ElementSelector(id: "missing")) }

        XCTAssertEqual(input.presses, ["\(appID)@60,40"])
        let fallback = await companion.lastTapElementContext
        XCTAssertEqual(fallback?.selector.id, "missing")
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].contains("the selector does not match exactly one element"), notes[0])
    }

    func testKeysAndClearingStayInTheBackground() async throws {
        let input = FakeBackgroundInput()
        let companion = MockCompanionClient()
        let driver = try await launchedDriver(input: input, companion: companion)

        let notes = try await collectingNotes {
            try await driver.pressKey(.returnKey, modifiers: [])
            try await driver.clearText(characterCount: 3)
        }

        XCTAssertEqual(input.keys, ["\(appID):return"])
        XCTAssertEqual(input.cleared, ["\(appID):3"])
        let clearRequests = await companion.actionCalls().clearTextRequests
        XCTAssertEqual(clearRequests, [])
        XCTAssertEqual(notes, [])
    }

    /// A foreground step that fails has still moved the cursor, so it is put back all the same.
    func testAFailedForegroundStepAlsoPutsTheCursorBack() async throws {
        let input = FakeBackgroundInput(result: .needsForeground(reason: "it is a shortcut"))
        let failure = AmooError.commandFailed(command: "pressKey", output: "no keyboard")
        let companion = RecordingCompanionClient(
            app: CurrentAppInfo(bundleID: "com.example.front", targetBundleID: appID),
            failure: failure
        )
        let driver = IOSDriver(
            companion: companion,
            backend: MacHostBackend(workspace: FakeMacWorkspace(), activatesOnLaunch: false),
            deviceID: MacHostBackend.deviceID,
            macBackground: input
        )

        do {
            try await driver.pressKey(.character("s"), modifiers: [.command])
            XCTFail("The companion's failure should be reported")
        } catch {
            XCTAssertEqual(error as? AmooError, failure)
        }

        XCTAssertEqual(input.keys, ["\(appID):s"], "the bound app is addressed, not the frontmost one")
        let calls = await companion.calls
        XCTAssertEqual(calls, ["pressKey command+s"])
        XCTAssertEqual(input.cursorMoves, [FakeBackgroundInput.userCursor])
    }

    func testDriverNotesKeepEachNoteOnce() {
        let notes = DriverNotes()
        notes.append("a")
        notes.append("b")
        notes.append("a")

        XCTAssertEqual(notes.all, ["a", "b"])
    }

    // MARK: Helpers

    private func launchedDriver(
        input: FakeBackgroundInput,
        companion: MockCompanionClient = MockCompanionClient()
    ) async throws -> IOSDriver {
        let workspace = FakeMacWorkspace(resolved: [appID: URL(fileURLWithPath: "/Applications/Notes.app")])
        let driver = IOSDriver(
            companion: companion,
            backend: MacHostBackend(workspace: workspace, activatesOnLaunch: false),
            deviceID: MacHostBackend.deviceID,
            macBackground: input
        )
        try await driver.launchApp(appID: appID)
        return driver
    }

    private func collectingNotes(_ body: () async throws -> Void) async throws -> [String] {
        let notes = DriverNotes()
        try await DriverNotes.$current.withValue(notes) {
            try await body()
        }
        return notes.all
    }
}

/// Records what background input was asked to do and answers with a set result.
private final class FakeBackgroundInput: MacBackgroundInputting, @unchecked Sendable {
    static let userCursor = Point(x: 900, y: 700)
    static let screenshotBytes: [UInt8] = [1, 2, 3]

    private let lock = NSLock()
    private let result: MacBackgroundResult
    private let stepError: (any Error)?
    private var log: [String: [String]] = [:]
    private var moves: [Point] = []
    private var failure: (any Error)?

    init(result: MacBackgroundResult = .done, stepError: (any Error)? = nil) {
        self.result = result
        self.stepError = stepError
    }

    var presses: [String] {
        entries("press")
    }

    var typed: [String] {
        entries("type")
    }

    var replaced: [String] {
        entries("replace")
    }

    var keys: [String] {
        entries("key")
    }

    var cleared: [String] {
        entries("clear")
    }

    var cursorMoves: [Point] {
        lock.withLock { moves }
    }

    var screenshotError: (any Error)? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }

    func missingPermissions() -> [String] {
        []
    }

    func press(at point: Point, appID: String) async throws -> MacBackgroundResult {
        try record("press", "\(appID)@\(Int(point.x)),\(Int(point.y))")
    }

    func typeText(_ text: String, appID: String) async throws -> MacBackgroundResult {
        try record("type", "\(appID):\(text)")
    }

    func replaceText(at point: Point, with text: String, appID: String) async throws -> MacBackgroundResult {
        try record("replace", "\(appID)@\(Int(point.x)),\(Int(point.y)):\(text)")
    }

    func clearText(characterCount: Int?, appID: String) async throws -> MacBackgroundResult {
        try record("clear", "\(appID):\(characterCount.map(String.init) ?? "all")")
    }

    func pressKey(
        _ key: KeyboardKey,
        modifiers _: Set<KeyModifier>,
        appID: String
    ) async throws -> MacBackgroundResult {
        try record("key", "\(appID):\(key.name)")
    }

    func screenshot(appID _: String, options: ScreenshotRequestOptions) async throws -> ScreenshotData {
        if let failure = screenshotError {
            throw failure
        }
        return ScreenshotData(bytes: Self.screenshotBytes, format: options.format)
    }

    func cursorLocation() -> Point? {
        Self.userCursor
    }

    func moveCursor(to point: Point) {
        lock.withLock { moves.append(point) }
    }

    private func record(_ kind: String, _ entry: String) throws -> MacBackgroundResult {
        lock.withLock { log[kind, default: []].append(entry) }
        if let stepError {
            throw stepError
        }
        return result
    }

    private func entries(_ kind: String) -> [String] {
        lock.withLock { log[kind] ?? [] }
    }
}
