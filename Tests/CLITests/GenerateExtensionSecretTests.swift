@testable import CLI
import Foundation
import StudioProtocol
import TestCodeGenerator
import TestCommons
import XCTest

/// `amoo generate test` gives an extension the flow's variables, so what it prints of the extension's words
/// must not show the secret ones.
final class GenerateExtensionSecretTests: XCTestCase {
    /// Generates a test whose extension runs `script` for each request.
    private func generate(_ script: String) throws -> CLIResult {
        let directory = try makeScratchDirectory().url
        let program = directory.appending(path: "amoo-ext-example")
        try "#!/bin/sh\n\(script)\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)

        let flow = directory.appending(path: "check.amoo.json")
        try Data("""
        { "platform": "ios", "vars": { "host": "example.test", "api_token": "tok-${host}-1" }, "steps": [
          { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
          { "tool": "example.check", "arguments": {} } ] }
        """.utf8).write(to: flow)
        let plan = try runGeneratePlanCommand(
            options: GeneratePlanOptions(flowPath: flow.path, outputDirectory: directory.path)
        )
        XCTAssertEqual(plan.exitCode, 0, plan.output)

        return try runGenerateTestCommand(
            options: parseGenerateTestOptions(args: [
                "--plan", directory.appending(path: "plan.json").path, "--var", "session=hunter2-session"
            ]),
            emitters: StudioCodeEmitters(ios: XCUITestEmitter(), android: EspressoEmitter()),
            extensionEmitter: ProcessFlowExtensionEmitter(environment: ["AMOO_EXTENSION_PATH": directory.path])
        )
    }

    func testAFailedProgramsStderrIsMasked() {
        XCTAssertThrowsError(
            try generate("echo 'no hunter2-session with tok-example.test-1' >&2; exit 3")
        ) { error in
            XCTAssertEqual("\(error)", "amoo-ext-example emit exited 3: no <redacted> with <redacted>")
        }
    }

    func testARefusalsMessageIsMasked() throws {
        let result = try generate(
            #"echo '{ "protocol": 1, "ok": false, "message": "no hunter2-session with tok-example.test-1" }'"#
        )
        XCTAssertEqual(result.exitCode, 65)
        XCTAssertTrue(result.output.contains("example.check: no <redacted> with <redacted>"), result.output)
        XCTAssertFalse(result.output.contains("hunter2"), result.output)
    }
}
