import AmooCore
@testable import CLI
import Foundation
import IOSDriver
import TestCommons
import TestSession
import XCTest

/// `companion start --mac-input` chooses how a Mac companion's calls deliver input, and every later
/// `amoo device` / `amoo flow` call on that companion's port follows it.
final class MacInputCommandTests: XCTestCase {
    func testCompanionStartTakesTheMacInputMode() throws {
        let options = try parseCompanionCommandOptions(
            args: ["start", "--platform", "macos", "--mac-input", "background"]
        ).get()

        XCTAssertEqual(options.macInput, .background)
    }

    func testAnUnknownMacInputModeIsRefused() {
        let parsed = parseCompanionCommandOptions(args: ["start", "--platform", "macos", "--mac-input", "quiet"])

        guard case let .failure(error) = parsed else { return XCTFail("Expected a parse error") }
        XCTAssertEqual(error.description, "--mac-input expects 'foreground' or 'background', got 'quiet'.")
    }

    /// Only a Mac companion delivers input from the host, and only `start` runs one.
    func testMacInputIsRefusedOffTheMacAndOutsideStart() {
        for args in [
            ["start", "--mac-input", "background"],
            ["start", "--platform", "android", "--mac-input", "foreground"],
            ["warm", "--platform", "macos", "--mac-input", "background"]
        ] {
            guard case let .failure(error) = parseCompanionCommandOptions(args: args) else {
                XCTFail("Expected \(args) to be refused")
                continue
            }
            XCTAssertEqual(error.description, "--mac-input applies to 'companion start --platform macos' only.")
        }
    }

    /// A detached start re-runs `companion start` in another process, which must keep the mode.
    func testADetachedStartPassesTheMacInputModeOn() throws {
        let options = try parseCompanionCommandOptions(
            args: ["start", "--platform", "macos", "--mac-input", "background", "--detach"]
        ).get()

        let arguments = detachedCompanionStartArguments(
            options: options.forMac(), executable: "/usr/local/bin/amoo", port: 22086, readyTimeoutSeconds: 60
        )

        XCTAssertEqual(Array(arguments.suffix(2)), ["--mac-input", "background"])
    }

    /// Later calls find the mode in the companion's registration, by port; a companion with none
    /// (or none on that port) drives in the foreground.
    func testDeviceCallsFollowTheModeTheCompanionWasStartedWith() throws {
        let registry = try CompanionRegistry(directory: makeScratchDirectory().url)
        registry.register(CompanionRegistration(
            pid: getpid(),
            platform: "macos",
            deviceID: MacHostBackend.deviceID,
            port: 22186,
            appID: "com.example.notes",
            startedAt: Date(),
            macInput: MacInputMode.background.rawValue
        ))
        registry.register(CompanionRegistration(
            pid: getpid(),
            platform: "macos",
            deviceID: MacHostBackend.deviceID,
            port: 22187,
            appID: nil,
            startedAt: Date()
        ))

        XCTAssertEqual(registeredMacInput(port: 22186, registry: registry), .background)
        XCTAssertEqual(registeredMacInput(port: 22187, registry: registry), .foreground)
        XCTAssertEqual(registeredMacInput(port: 22188, registry: registry), .foreground)
    }

    /// Background input without its permissions would run every step in the foreground, so the
    /// companion refuses to start and names what to grant.
    func testBackgroundInputNeedsItsPermissionsBeforeTheCompanionStarts() throws {
        let background = try parseCompanionCommandOptions(
            args: ["start", "--platform", "macos", "--mac-input", "background"]
        ).get()
        let foreground = try parseCompanionCommandOptions(args: ["start", "--platform", "macos"]).get()
        let lacking = PermissionsOnlyInput(missing: ["Accessibility", "Screen Recording"])

        let problem = try XCTUnwrap(macInputPermissionProblem(background, input: lacking))
        XCTAssertTrue(problem.contains("needs Accessibility and Screen Recording"), problem)
        XCTAssertNil(macInputPermissionProblem(background, input: PermissionsOnlyInput(missing: [])))
        XCTAssertNil(macInputPermissionProblem(foreground, input: lacking))
    }

    /// `start_session` with `mac_input: background` refuses in the same way.
    func testABackgroundSessionNeedsThePermissionsToo() {
        let background = SessionBootstrapRequest(appID: "com.example.notes", platform: .macos, macInput: .background)
        let foreground = SessionBootstrapRequest(appID: "com.example.notes", platform: .macos)
        let lacking = PermissionsOnlyInput(missing: ["Accessibility"])

        XCTAssertThrowsError(try DefaultSessionBootstrapper.checkMacInputPermissions(background, input: lacking)) {
            XCTAssertTrue(String(describing: $0).contains("needs Accessibility"), "\($0)")
        }
        XCTAssertNoThrow(try DefaultSessionBootstrapper.checkMacInputPermissions(foreground, input: lacking))
        XCTAssertNoThrow(
            try DefaultSessionBootstrapper.checkMacInputPermissions(
                background,
                input: PermissionsOnlyInput(missing: [])
            )
        )
    }
}

/// Background input that only answers which permissions it lacks.
private struct PermissionsOnlyInput: MacBackgroundInputting {
    let missing: [String]

    func missingPermissions() -> [String] {
        missing
    }

    func press(at _: Point, appID _: String) async -> MacBackgroundResult {
        .done
    }

    func typeText(_: String, appID _: String) async -> MacBackgroundResult {
        .done
    }

    func replaceText(at _: Point, with _: String, appID _: String) async -> MacBackgroundResult {
        .done
    }

    func clearText(characterCount _: Int?, appID _: String) async -> MacBackgroundResult {
        .done
    }

    func pressKey(_: KeyboardKey, modifiers _: Set<KeyModifier>, appID _: String) async -> MacBackgroundResult {
        .done
    }

    func screenshot(appID _: String, options _: ScreenshotRequestOptions) async throws -> ScreenshotData {
        ScreenshotData(bytes: [])
    }

    func cursorLocation() -> Point? {
        nil
    }

    func moveCursor(to _: Point) {}
}
