import AmooCore
import Foundation
import StudioProtocol
@testable import TestCodeGenerator
import TestCommons
import XCTest

/// The live `assert_visible` reads geometry, not hittability, so a generated XCUITest passes on a plain
/// container nothing taps and still fails on an element that is missing, zero-sized or off screen.
final class VisibilityAssertionCodegenTests: XCTestCase {
    private func generated(
        _ operations: [StudioToolOperation],
        context: StudioTestContext? = nil,
        target: XCUITestEmitter.Target = .ios,
        shared: Bool = false,
        answeringPrompts: Bool = false
    ) throws -> String {
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Dashboard",
            description: "",
            platform: target == .macos ? .macos : .ios,
            steps: [.init(id: "s", instruction: "Open", expected: "Dashboard")],
            testContext: context,
            compiledPlan: .init(compiler: "t", compilerVersion: "1", toolOperations: operations)
        )
        return try XCUITestEmitter(useTestCommons: shared, target: target)
            .generate(test.answeringSystemDialogs(answeringPrompts)).source
    }

    private let visible = StudioToolOperation(
        id: "op-1", tool: "assert_visible", arguments: ["id": "dashboard.card", "timeout_ms": "8000"]
    )
    private let tap = StudioToolOperation(id: "op-2", tool: "tap_element", arguments: ["id": "dashboard.card"])

    func testAssertVisibleDoesNotNeedAHittableElement() throws {
        for shared in [false, true] {
            let source = try generated([visible], shared: shared)
            XCTAssertTrue(
                source.contains(#"waitForVisibility(dashboardCard, named: "dashboardCard", timeout: 8.0)"#), source
            )
            XCTAssertFalse(source.contains("waitForHittability("), source)
        }
    }

    func testATapStillWaitsForHittabilityAfterAVisibleCheck() throws {
        let source = try generated([visible, tap])
        XCTAssertTrue(source.contains("waitForVisibility(dashboardCard, "), source)
        XCTAssertTrue(source.contains("waitForHittability(dashboardCard, "), source)
        XCTAssertFalse(try generated([tap]).contains("waitForVisibility"))
    }

    func testABoundHittabilityWaitKeepsServingAssertVisible() throws {
        let context = StudioTestContext(waitBindings: ["waitForHittability": "waitUntilShown({{element}})"])
        let source = try generated([visible], context: context)
        XCTAssertTrue(source.contains("waitUntilShown(dashboardCard)"), source)
        XCTAssertFalse(source.contains("waitForVisibility"), source)
    }

    func testABoundVisibilityWaitWinsOverABoundHittabilityWait() throws {
        let context = StudioTestContext(waitBindings: [
            "waitForHittability": "waitUntilShown({{element}})",
            "waitForVisibility": "waitUntilOnScreen({{element}})",
        ])
        let source = try generated([visible], context: context)
        XCTAssertTrue(source.contains("waitUntilOnScreen(dashboardCard)"), source)
        XCTAssertFalse(source.contains("waitUntilShown"), source)
    }

    func testAVisibilityWaitAnswersASystemPrompt() throws {
        for shared in [false, true] {
            let source = try generated([visible], shared: shared, answeringPrompts: true)
            XCTAssertTrue(source.contains("isOnScreen(element, timeout: $0)"), source)
        }
    }

    func testTheHelperCompilesUnderSwift6() throws {
        try CompileVerification.verifySwiftCompiles(generated([visible, tap]), swiftVersion: 6)
        try CompileVerification.verifySwiftCompiles(generated([visible], answeringPrompts: true), swiftVersion: 6)
        try CompileVerification.verifySwiftCompiles(
            generated([visible, tap], target: .macos), swiftVersion: 6, sdk: .macOS
        )
    }

    /// `firstMatch` can be the app's menu-bar extra, on another display than its window.
    func testTheMacHelperReadsTheDisplayOfTheLargestWindow() throws {
        let source = try generated([visible], target: .macos)
        XCTAssertFalse(source.contains("app.windows.firstMatch"), source)
        XCTAssertTrue(source.contains(".filter { !$0.isEmpty && $0.height > 60 }"), source)
        XCTAssertTrue(source.contains(".max(by: { $0.width * $0.height < $1.width * $1.height })"), source)
    }

    #if os(macOS)
    /// Runs the pasted iOS helper against stand-ins for XCTest's snapshot types.
    func testTheHelperReadsVisibilityAsTheLiveToolDoes() throws {
        let source = try generated([visible])
        // Both overloads of `isOnScreen` and the failure message's reason.
        let helpers = try [
            "isOnScreen(_ element: XCUIElement) ",
            "isOnScreen(_ element: XCUIElement, ",
            "snapshotError("
        ]
        .map { signature in
            let start = try XCTUnwrap(source.range(of: "    @MainActor func " + signature), source)
            let end = try XCTUnwrap(source.range(of: "\n    }\n", range: start.upperBound ..< source.endIndex))
            return source[start.lowerBound ..< end.upperBound]
        }
        let script = Self.standIns + helpers.joined(separator: "\n") + Self.cases
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let file = try scratch.write(Data(script.utf8), named: "main.swift")
        let result = CompileVerification.run("/usr/bin/xcrun", ["swift", "-swift-version", "6", file.path])
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertEqual(
            result.output.split(separator: "\n").map(String.init),
            [
                "container true", "covered true", "partly scrolled true", "scrolled out false",
                "off screen false", "zero-sized false", "missing false", "second window true",
                "moved true", "outside the app's tree true", "missing, waited for false 0 snapshots",
                "ambiguous false Multiple matching elements found", "readable true"
            ],
            result.output
        )
    }
    #endif

    private static let standIns = """
    import CoreGraphics
    import Foundation

    enum ElementType { case application, window, scrollView, other, button, pickerWheel }

    @MainActor protocol XCUIElementSnapshot {
        var elementType: ElementType { get }
        var identifier: String { get }
        var label: String { get }
        var frame: CGRect { get }
        var children: [any XCUIElementSnapshot] { get }
    }

    struct Node: XCUIElementSnapshot {
        var elementType: ElementType
        var identifier = ""
        var label = ""
        var frame: CGRect
        var children: [any XCUIElementSnapshot] = []
    }

    struct Missing: Error {}
    struct Ambiguous: LocalizedError {
        var errorDescription: String? { "Multiple matching elements found" }
    }

    @MainActor final class XCUIElement {
        let node: Node?
        let isHittable: Bool
        let isAmbiguous: Bool
        var snapshots = 0
        init(_ node: Node?, isHittable: Bool = false, isAmbiguous: Bool = false) {
            self.node = node
            self.isHittable = isHittable
            self.isAmbiguous = isAmbiguous
        }
        func wait(for _: KeyPath<XCUIElement, Bool>, toEqual value: Bool, timeout _: TimeInterval) -> Bool {
            exists == value
        }
        var exists: Bool { node != nil }
        func snapshot() throws -> any XCUIElementSnapshot {
            snapshots += 1
            if isAmbiguous { throw Ambiguous() }
            guard let node else { throw Missing() }
            return node
        }
    }

    var app = XCUIElement(nil)


    """

    private static let cases = """

    func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    let screen = rect(0, 0, 400, 800)
    let card = Node(elementType: .other, identifier: "card", frame: rect(20, 100, 360, 200))
    let covered = Node(elementType: .button, identifier: "covered", frame: rect(20, 400, 360, 40))
    let cover = Node(elementType: .other, identifier: "cover", frame: rect(0, 380, 400, 80))
    let partly = Node(elementType: .button, identifier: "partly", frame: rect(20, 580, 360, 40))
    let scrolled = Node(elementType: .button, identifier: "scrolled", frame: rect(20, 700, 360, 40))
    let list = Node(elementType: .scrollView, frame: rect(0, 500, 400, 100), children: [partly, scrolled])
    let below = Node(elementType: .button, identifier: "below", frame: rect(20, 900, 360, 40))
    let empty = Node(elementType: .other, identifier: "empty", frame: rect(20, 100, 0, 0))
    let key = Node(elementType: .button, identifier: "key", frame: rect(0, 760, 40, 40))
    let keyboard = Node(elementType: .window, frame: screen, children: [key])
    let holder = Node(elementType: .other, frame: rect(0, 0, 400, 10), children: [keyboard])
    let window = Node(
        elementType: .window, frame: screen, children: [card, covered, cover, list, below, empty, holder]
    )
    app = XCUIElement(Node(elementType: .application, frame: screen, children: [window]))

    var moved = card
    moved.frame.origin.y += 3
    let wheel = Node(elementType: .pickerWheel, identifier: "wheel", frame: rect(0, 0, 40, 40))

    print("container", isOnScreen(XCUIElement(card)))
    print("covered", isOnScreen(XCUIElement(covered)))
    print("partly scrolled", isOnScreen(XCUIElement(partly)))
    print("scrolled out", isOnScreen(XCUIElement(scrolled)))
    print("off screen", isOnScreen(XCUIElement(below)))
    print("zero-sized", isOnScreen(XCUIElement(empty)))
    print("missing", isOnScreen(XCUIElement(nil)))
    print("second window", isOnScreen(XCUIElement(key)))
    print("moved", isOnScreen(XCUIElement(moved)))
    print("outside the app's tree", isOnScreen(XCUIElement(wheel, isHittable: true)))
    let absent = XCUIElement(nil)
    print("missing, waited for", isOnScreen(absent, timeout: 0.3), absent.snapshots, "snapshots")
    let twice = XCUIElement(card, isAmbiguous: true)
    print("ambiguous", isOnScreen(twice, timeout: 0.3), snapshotError(for: twice).dropFirst())
    print("readable", snapshotError(for: XCUIElement(card)).isEmpty)
    """
}
