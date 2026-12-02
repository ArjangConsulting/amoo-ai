import AmooCore
@testable import CLI
import Foundation
import StudioProtocol
import TestCodeGenerator
import TestCommons
import XCTest

/// A Kotlin test written into a package's folder declares that package, or `am instrument -e class
/// <package>.<Name>` cannot find it.
final class GenerateKotlinPackageTests: XCTestCase {
    private var emitters: StudioCodeEmitters {
        var result = StudioCodeEmitters(ios: XCUITestEmitter(), android: EspressoEmitter())
        result.register(ComposeEspressoEmitter(), for: .init(platform: .android, toolkit: .compose))
        return result
    }

    private func androidPlan(context: StudioTestContext? = nil) throws -> String {
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Sign In",
            description: "",
            platform: .android,
            steps: [],
            testContext: context,
            compiledPlan: .init(
                compiler: "ai",
                compilerVersion: "1",
                toolOperations: [.init(id: "op-1", tool: "tap_element", arguments: ["id": "submit"])]
            )
        )
        let url = try makeScratchDirectory().url.appending(path: "plan.json")
        try JSONEncoder().encode(test).write(to: url)
        return url.path
    }

    private func generate(_ plan: String, into directory: URL, toolkit: String) throws -> String {
        let options = try parseGenerateTestOptions(args: [
            "--plan", plan, "--out", directory.path, "--ui-toolkit", toolkit
        ])
        let result = try runGenerateTestCommand(options: options, emitters: emitters)
        XCTAssertEqual(result.exitCode, 0, result.output)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: directory.path).first {
            $0.hasSuffix(".kt")
        })
        return try String(contentsOf: directory.appending(path: file), encoding: .utf8)
    }

    func testThePackageComesFromTheFolderBelowTheSourceRoot() {
        XCTAssertEqual(
            kotlinPackage(forOutputDirectory: "/repo/app/src/androidTest/kotlin/com/example/app"),
            "com.example.app"
        )
        XCTAssertEqual(kotlinPackage(forOutputDirectory: "/repo/app/src/androidTest/java/com/example/"), "com.example")
        XCTAssertNil(kotlinPackage(forOutputDirectory: "/repo/app/src/androidTest/kotlin"), "the root is no package")
        XCTAssertNil(kotlinPackage(forOutputDirectory: "/tmp/out/com/example"), "not under a source root")
        XCTAssertNil(kotlinPackage(forOutputDirectory: "/repo/src/test/kotlin/com/my-app"), "not an identifier")
    }

    func testBothToolkitsDeclareThePackageOfTheFolderTheyAreWrittenTo() throws {
        let plan = try androidPlan()
        for toolkit in ["view", "compose"] {
            let directory = try makeScratchDirectory().url.appending(path: "app/src/androidTest/kotlin/com/example/app")
            let source = try generate(plan, into: directory, toolkit: toolkit)
            XCTAssertTrue(source.hasPrefix("package com.example.app\n\n"), "\(toolkit): \(source.prefix(80))")
        }
    }

    func testTheContextsPackageWinsAndOtherFoldersGetNone() throws {
        let contextPlan = try androidPlan(context: StudioTestContext(kotlinPackage: "com.example.generated"))
        let inPackage = try makeScratchDirectory().url.appending(path: "app/src/androidTest/kotlin/com/example/app")
        let source = try generate(contextPlan, into: inPackage, toolkit: "view")
        XCTAssertTrue(source.hasPrefix("package com.example.generated\n"), String(source.prefix(80)))

        let elsewhere = try makeScratchDirectory().url
        XCTAssertFalse(try generate(androidPlan(), into: elsewhere, toolkit: "view").contains("package "))
    }
}
