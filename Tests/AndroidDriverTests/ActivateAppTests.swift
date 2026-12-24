import AmooCore
@testable import AndroidDriver
@testable import ProcessRunner
import XCTest

/// `activateApp` resumes the task an app has: Android does that only for the intent that started it.
final class ActivateAppTests: XCTestCase {
    private let appID = "com.example.app"
    private let component = "com.example.app/com.example.app.MainActivity"
    private let recents = ["shell", "dumpsys", "activity", "recents"]
    private let broughtToFront = "Warning: Activity not started, its current task has been brought to the front\n"

    private func activation(
        rootIntent: String,
        startOutput: String
    ) async throws -> (commands: [[String]], notes: [String]) {
        let adb = MockADBRunner()
        let driver = AndroidDriver(companion: MockCompanionClient(), adb: adb)
        await adb.stubRawCommand(recents, outputs: [rootIntent])
        await adb.stubDefault(prefix: ["shell", "cmd", "package", "resolve-activity"], output: component + "\n")
        await adb.stubDefault(prefix: ["shell", "am", "start"], output: startOutput)
        let notes = DriverNotes()
        try await DriverNotes.$current.withValue(notes) {
            try await driver.activateApp(appID: appID)
        }
        return await (adb.rawCommands(), notes.all)
    }

    func testATaskStartedByAmooIsResumedWithTheComponentAlone() async throws {
        let result = try await activation(
            rootIntent: "    intent={flg=0x14000000 cmp=com.example.app/.MainActivity}\n",
            startOutput: broughtToFront
        )
        let start = try XCTUnwrap(result.commands.last)
        XCTAssertTrue(start.contains(component), "\(start)")
        XCTAssertFalse(start.contains("android.intent.action.MAIN"), "\(start)")
        XCTAssertEqual(result.notes, [])
    }

    func testATaskStartedFromTheLauncherIsResumedWithTheLaunchersIntent() async throws {
        let result = try await activation(
            rootIntent: """
                intent={act=android.intent.action.VIEW cmp=com.example.other/.MainActivity}
                intent={act=android.intent.action.MAIN cat=[android.intent.category.LAUNCHER] flg=0x10200000 \
            cmp=com.example.app/.MainActivity}
            """,
            startOutput: broughtToFront
        )
        let start = try XCTUnwrap(result.commands.last)
        XCTAssertTrue(start.contains("android.intent.action.MAIN"), "\(start)")
        XCTAssertTrue(start.contains("android.intent.category.LAUNCHER"), "\(start)")
        XCTAssertEqual(result.notes, [])
    }

    func testNothingStopsTheAppOrClearsItsTask() async throws {
        let result = try await activation(rootIntent: "", startOutput: broughtToFront)
        for command in result.commands {
            for stopping in ["force-stop", "-S", "--activity-clear-top", "--activity-clear-task", "kill"] {
                XCTAssertFalse(command.contains(stopping), "\(command)")
            }
        }
        let start = try XCTUnwrap(result.commands.last)
        let flag = try XCTUnwrap(start.firstIndex(of: "-f").map { start[$0 + 1] })
        let value = flag.hasPrefix("0x") ? Int(flag.dropFirst(2), radix: 16) : Int(flag)
        XCTAssertEqual(value, 0x1020_0000, "\(start)")
    }

    func testAnActivityStartedInsteadIsNoted() async throws {
        let result = try await activation(rootIntent: "", startOutput: "Starting: Intent { cmp=\(component) }\n")
        XCTAssertEqual(result.notes.count, 1)
        XCTAssertTrue(result.notes.first?.contains(appID) == true, "\(result.notes)")
    }

    func testAnAppWithoutALauncherActivityFails() async {
        let adb = MockADBRunner()
        await adb.stubDefault(prefix: ["shell", "cmd", "package", "resolve-activity"], output: "No activity found\n")
        do {
            try await AndroidDriver(companion: MockCompanionClient(), adb: adb).activateApp(appID: appID)
            XCTFail("Expected an app without a launcher activity to be refused")
        } catch {
            XCTAssertTrue("\(error)".contains("no launcher activity"), "\(error)")
        }
    }

    func testBothWaysAndroidReportsAResumedTaskCount() {
        XCTAssertTrue(AndroidTaskIntent.resumedTask(broughtToFront))
        XCTAssertTrue(AndroidTaskIntent.resumedTask(
            "Warning: Activity not started, intent has been delivered to currently running top-most instance."
        ))
        XCTAssertFalse(AndroidTaskIntent.resumedTask("Starting: Intent { }"))
    }
}
