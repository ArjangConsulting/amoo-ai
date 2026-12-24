import AmooCore
@testable import AmooTools
import Foundation
import XCTest

/// A note a driver adds while serving a call reaches the caller as one of the call's warnings.
final class DriverNotesTests: XCTestCase {
    private actor ForegroundFallbackDriver: PlatformDriver {
        static let note = "scroll ran in the foreground, moving the cursor and bringing the app to the front:"
            + " scroll has no background form on a Mac."

        func scroll(direction _: Direction, distance _: Double) async throws {
            DriverNotes.add(Self.note)
            DriverNotes.add(Self.note)
        }

        func getScreenContext() async throws -> ScreenContext {
            ScreenContext(summary: "list")
        }
    }

    func testADriverNoteIsAWarningOnTheCallItWasAddedIn() async {
        let executor = DriverToolExecutor(driver: ForegroundFallbackDriver())

        let result = await executor.execute(toolName: "scroll", arguments: ["direction": "down"])

        XCTAssertFalse(result.isError, result.content)
        XCTAssertEqual(
            result.structuredContent?.objectValue?["warnings"],
            .array([.string(ForegroundFallbackDriver.note)])
        )
        XCTAssertTrue(result.content.hasSuffix("\n⚠️ \(ForegroundFallbackDriver.note)"), result.content)

        let next = await executor.execute(toolName: "scroll", arguments: ["direction": "up"])
        XCTAssertEqual(
            next.structuredContent?.objectValue?["warnings"],
            .array([.string(ForegroundFallbackDriver.note)])
        )
    }

    func testANoteAlreadyAmongTheWarningsIsNotRepeated() {
        let result = ToolResult(
            content: "Done",
            structuredContent: .object(["warnings": .array([.string("already said")])])
        )

        let noted = DriverToolExecutor.notingDriverNotes(result, ["already said", "new"])

        XCTAssertEqual(
            noted.structuredContent?.objectValue?["warnings"],
            .array([.string("already said"), .string("new")])
        )
        XCTAssertEqual(noted.content, "Done\n⚠️ new")
        XCTAssertEqual(DriverToolExecutor.notingDriverNotes(result, []), result)
    }
}

/// `start_session` takes `mac_input` only as a known mode, and background only on the Mac.
final class MacInputArgumentTests: XCTestCase {
    func testMacInputIsAKnownModeAndBackgroundIsForTheMacOnly() {
        XCTAssertNil(DriverToolExecutor.macInputProblem(nil, platform: .ios))
        XCTAssertNil(DriverToolExecutor.macInputProblem("background", platform: .macos))
        XCTAssertNil(DriverToolExecutor.macInputProblem("foreground", platform: .android))
        XCTAssertEqual(
            DriverToolExecutor.macInputProblem("quiet", platform: .macos),
            "mac_input must be foreground or background."
        )
        XCTAssertEqual(
            DriverToolExecutor.macInputProblem("background", platform: .ios),
            "mac_input applies to platform macos only."
        )
    }
}
