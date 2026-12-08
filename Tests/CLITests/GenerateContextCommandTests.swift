@testable import CLI
import Foundation
import StudioProtocol
import TestCommons
import XCTest

/// `amoo generate context` shows the context `generate test` would use, where each key came from,
/// which bindings are empty, and whether a plan's embedded copy has gone stale.
final class GenerateContextCommandTests: XCTestCase {
    /// A repository root with an outer `amoo.md` and a nearer one in `ios/`.
    private func repository() throws -> URL {
        let root = try makeScratchDirectory().url
        try FileManager.default.createDirectory(at: root.appending(path: ".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: "ios"), withIntermediateDirectories: true)
        try fence(
            #"{"targetPlatform": "ios", "baseClass": "AppUITestCase", "harnessOwnsApp": true,"#
                + #" "selectorExpressions": {"home.title": "Ids.homeTitle"}}"#
        )
        .write(to: root.appending(path: "amoo.md"), atomically: true, encoding: .utf8)
        try fence(#"{"targetPlatform": "ios", "harnessLaunchesApp": true, "waitBindings": {}}"#)
            .write(to: root.appending(path: "ios/amoo.md"), atomically: true, encoding: .utf8)
        return root.appending(path: "ios")
    }

    private func fence(_ json: String) -> String {
        "Test context.\n\n```amoo-context\n\(json)\n```\n"
    }

    func testEachKeyNamesTheFileThatSetItAndEmptyBindingsAreListed() throws {
        let directory = try repository()
        let result = try runGenerateContextCommand(options: GenerateContextOptions(), directory: directory)
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(result.output.hasPrefix("ios: amoo.md"), result.output)
        let lines = result.output.components(separatedBy: "\n")
        XCTAssertTrue(lines.contains { $0.contains("harnessLaunchesApp") && $0.contains("ios/amoo.md") }, result.output)
        XCTAssertTrue(lines.contains { $0.contains("baseClass") && !$0.contains("ios/amoo.md") }, result.output)
        XCTAssertFalse(lines.contains { $0.trimmingCharacters(in: .whitespaces) == "imports" }, "an encoder default")
        XCTAssertTrue(
            result.output.contains("unset or empty: waitBindings, assertionBindings, timeoutExpressions, helpers"),
            result.output
        )

        let strict = try runGenerateContextCommand(options: GenerateContextOptions(strict: true), directory: directory)
        XCTAssertEqual(strict.exitCode, 1)
    }

    /// `generate test --plan` uses the plan's embedded context over amoo.md, so a plan written
    /// before the context changed keeps generating with the old values.
    func testAPlanWhoseEmbeddedContextDiffersFromAmooMdIsReported() throws {
        let directory = try repository()
        let discovered = try XCTUnwrap(RepositoryTestProfile.discover(from: directory, platform: .ios))
        var object = try XCTUnwrap(
            JSONSerialization
                .jsonObject(with: JSONEncoder().encode(discovered)) as? [String: Any]
        )
        object["harnessOwnsApp"] = false
        let stale = try JSONDecoder().decode(
            StudioTestContext.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        let plan = StudioAuthoredTest(
            formatVersion: 1, name: "Sign In", description: "", platform: .ios, steps: [], testContext: stale
        )
        let planURL = directory.appending(path: "plan.json")
        try JSONEncoder().encode(plan).write(to: planURL)

        let result = try runGenerateContextCommand(
            options: GenerateContextOptions(planPath: planURL.path, json: true), directory: directory
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any])
        let report = try XCTUnwrap((json["contexts"] as? [[String: Any]])?.first)
        XCTAssertEqual(report["source"] as? String, "plan")
        XCTAssertEqual(report["stale_plan_keys"] as? [String], ["harnessOwnsApp"])
    }

    func testNoContextIsSaidPlainlyAndFailsOnlyUnderStrict() throws {
        let root = try makeScratchDirectory().url
        try FileManager.default.createDirectory(at: root.appending(path: ".git"), withIntermediateDirectories: true)
        let result = try runGenerateContextCommand(options: GenerateContextOptions(), directory: root)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.output.hasPrefix("No test context found"), result.output)
        XCTAssertEqual(try runGenerateContextCommand(options: .init(strict: true), directory: root).exitCode, 1)
    }

    func testAMalformedSelectorPatternIsAProblem() throws {
        let root = try makeScratchDirectory().url
        try FileManager.default.createDirectory(at: root.appending(path: ".git"), withIntermediateDirectories: true)
        try fence(#"{"targetPlatform": "ios", "selectorExpressions": {"row.{{key}}": "Ids.row"}}"#)
            .write(to: root.appending(path: "amoo.md"), atomically: true, encoding: .utf8)
        let result = try runGenerateContextCommand(options: GenerateContextOptions(), directory: root)
        XCTAssertTrue(result.output.contains("problem: The selectorExpressions pattern 'row.{{key}}'"), result.output)
        XCTAssertEqual(try runGenerateContextCommand(options: .init(strict: true), directory: root).exitCode, 1)
    }

    func testAStarImportOptInIsANoteNotAProblem() throws {
        let root = try makeScratchDirectory().url
        try FileManager.default.createDirectory(at: root.appending(path: ".git"), withIntermediateDirectories: true)
        try fence(#"{"targetPlatform": "android", "imports": ["io.github.maniramezan.testcommons.compose.*"]}"#)
            .write(to: root.appending(path: "amoo.md"), atomically: true, encoding: .utf8)
        let result = try runGenerateContextCommand(options: .init(strict: true), directory: root)
        XCTAssertTrue(
            result.output.contains("note: imports lists io.github.maniramezan.testcommons.compose.*"),
            result.output
        )
        XCTAssertTrue(result.output.contains("\"useTestCommons\": true"), result.output)
        XCTAssertFalse(result.output.contains("problem:"), result.output)
    }

    func testOptionsParse() throws {
        let options = try parseGenerateContextOptions(args: ["--platform", "android", "--json", "--strict"])
        XCTAssertEqual(options, GenerateContextOptions(platform: .android, json: true, strict: true))
        XCTAssertThrowsError(try parseGenerateContextOptions(args: ["--platform", "watchos"]))
        XCTAssertThrowsError(try parseGenerateContextOptions(args: ["--plan"]))
    }
}
