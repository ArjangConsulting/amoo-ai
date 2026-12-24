import AmooCore
@testable import CLI
import Foundation
import StudioProtocol
import XCTest

// swiftlint:disable multiline_arguments

private let sampleHarness = """
import XCTest
import AppUIIdentifiers
class AppUITestCase: XCTestCase {
    var app: XCUIApplication!
    func setUp() { app.launch() }
    func makeApplication() -> XCUIApplication { XCUIApplication() }
    func waitForHittability(_ element: XCUIElement, timeout: TimeInterval = UITestConstants.timeout) {}
    func waitForVisibility(_ element: XCUIElement, timeout: TimeInterval = UITestConstants.timeout) {}
}
class TaskTests: AppUITestCase {}
enum AppUIAutomationID {
    enum Tab {
        static let tasks = "tasks"
    }
}

"""

private struct Project {
    let root: URL

    var agents: URL {
        root.appendingPathComponent("AGENTS.md")
    }

    var profile: URL {
        root.appendingPathComponent("amoo.md")
    }

    func text(_ file: URL) throws -> String {
        try String(contentsOf: file, encoding: .utf8)
    }

    func replace(_ old: String, with new: String, in file: URL) throws {
        let current = try text(file)
        XCTAssertTrue(current.contains(old), "\(old) is not in \(current)")
        try current.replacingOccurrences(of: old, with: new).write(to: file, atomically: true, encoding: .utf8)
    }
}

final class InitUpdateTests: InitTestCase {
    /// A project that `amoo init --save` set up.
    private func setUpProject(harness: String = sampleHarness) async throws -> Project {
        let root = try makeScratchDirectory().url.appendingPathComponent("app")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".git"), withIntermediateDirectories: true
        )
        try harness.write(to: root.appendingPathComponent("AppUITests.swift"), atomically: true, encoding: .utf8)
        let project = Project(root: root)
        let result = await initialize(project, extra: ["--framework", "native", "--app-id", "com.example.app"])
        XCTAssertEqual(result.exitCode, 0, result.output)
        return project
    }

    private func initialize(_ project: Project, extra: [String] = []) async -> CLIResult {
        await runInitCommand(
            [
                "--platform", "ios", "--device", "phone", "--save", "--no-skills", "--non-interactive",
                "--out", project.root.appendingPathComponent(".amoo.json").path, "--agents-file", project.agents.path
            ] + extra,
            runtime: runtime(discovery: discovery(devices: [candidate("phone")]), setup: succeedingSetup)
        )
    }

    private func update(
        _ project: Project,
        extra: [String] = ["--non-interactive", "--no-skills"],
        prompter: ScriptedPrompter = ScriptedPrompter(),
        interactive: Bool = false,
        agentStatus: @escaping (URL) -> AgentStatusReport = { AgentStatusReport(root: $0.path) },
        updateAgents: @escaping (AgentInstallOptions) -> CLIResult = { _ in
            XCTFail("AI client files must not be updated")
            return CLIResult(output: "", exitCode: 1)
        }
    ) async -> CLIResult {
        await runInitCommand(
            ["--update", "--agents-file", project.agents.path] + extra,
            runtime: runtime(
                prompter: prompter, interactive: interactive, discovery: discovery(devices: []),
                setup: forbidden("an update must not start a device"),
                agentStatus: agentStatus, updateAgents: updateAgents
            )
        )
    }

    private func bindings(_ project: Project) throws -> StudioTestContext {
        try RepositoryTestProfile.load(project.profile, platform: .ios)
    }

    func testUpdateOnAProjectThatWasNeverSetUpPointsToInitAndWritesNothing() async throws {
        let project = try Project(root: makeScratchDirectory().url)
        let plain = await update(project)
        XCTAssertEqual(plain.exitCode, 1)
        XCTAssertTrue(plain.output.contains("Run `amoo init` to set this project up first."), plain.output)
        let json = await update(project, extra: ["--json"])
        XCTAssertEqual(json.exitCode, 1)
        let report = try JSONDecoder().decode(InitManifest.self, from: Data(json.output.utf8))
        XCTAssertFalse(report.ok)
        XCTAssertTrue(report.error?.contains("Run `amoo init`") ?? false, json.output)
        try "# Notes\n".write(to: project.agents, atomically: true, encoding: .utf8)
        let unmanaged = await update(project)
        XCTAssertEqual(unmanaged.exitCode, 1)
        XCTAssertEqual(try project.text(project.agents), "# Notes\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.profile.path))
    }

    func testUpdateRejectsSetupFlags() {
        for flags in [["--platform", "ios"], ["--device", "phone"], ["--save"], ["--client", "codex"]] {
            XCTAssertThrowsError(try parseInitRequest(["--update"] + flags), "\(flags)")
        }
        XCTAssertNoThrow(try parseInitRequest([
            "--update", "--agents-file", "AGENTS.md", "--dry-run", "--json", "--yes", "--non-interactive", "--no-skills"
        ]))
    }

    func testFreshInitBindsAVisibilityHelperAndUpdateIsThenANoOp() async throws {
        let project = try await setUpProject()
        XCTAssertEqual(try bindings(project).waitBindings["waitForVisibility"], "waitForVisibility({{element}})")
        let before = try (project.text(project.agents), project.text(project.profile))
        let result = await update(project)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.output, "Project setup is already up to date.")
        XCTAssertEqual(try project.text(project.agents), before.0)
        XCTAssertEqual(try project.text(project.profile), before.1)
    }

    func testVisibilityIsNeverBoundWithoutAHelperInTheProject() async throws {
        let harness = sampleHarness.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.contains("waitForVisibility") }.joined(separator: "\n")
        let project = try await setUpProject(harness: harness)
        XCTAssertNil(try bindings(project).waitBindings["waitForVisibility"])
        let result = await update(project)
        XCTAssertEqual(result.output, "Project setup is already up to date.")
        XCTAssertNil(try bindings(project).waitBindings["waitForVisibility"])
    }

    /// The profile of a project set up before the helper existed, edited by hand since.
    private func age(_ project: Project) throws {
        try project.replace(
            """
            ,
                "waitForVisibility" : "waitForVisibility({{element}})"
            """,
            with: "", in: project.profile
        )
        try project.replace(
            "\"waitForHittability\" : \"waitForHittability({{element}})\"",
            with: "\"waitForHittability\" : \"tapReady({{element}})\"", in: project.profile
        )
        try project.replace(
            "\"harnessOwnsApp\" : true", with: "\"harnessOwnsApp\" : true,\n  \"teamNote\" : {\"owner\" : \"QA\"}",
            in: project.profile
        )
        try project.replace("# Amoo repository integration", with: "# Our conventions", in: project.profile)
    }

    func testHeadlessUpdateAddsWhatIsMissingAndKeepsEveryHandEdit() async throws {
        let project = try await setUpProject()
        try age(project)
        let result = await update(project, extra: ["--json"])
        XCTAssertEqual(result.exitCode, 0, result.output)
        let report = try JSONDecoder().decode(InitManifest.self, from: Data(result.output.utf8))
        XCTAssertTrue(report.ok)
        let notes = try XCTUnwrap(report.notes)
        XCTAssertEqual(notes.count, 2, "\(notes)")
        XCTAssertTrue(notes.contains { $0.contains("added ios waitBindings.waitForVisibility") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.contains("kept ios waitBindings.waitForHittability") }, "\(notes)")
        XCTAssertEqual(try bindings(project).waitBindings["waitForVisibility"], "waitForVisibility({{element}})")
        XCTAssertEqual(try bindings(project).waitBindings["waitForHittability"], "tapReady({{element}})")
        let text = try project.text(project.profile)
        XCTAssertTrue(text.contains("\"teamNote\""), text)
        XCTAssertTrue(text.hasPrefix("# Our conventions"), text)
    }

    func testRunningInitAgainUpdatesTheProfileTheSameWay() async throws {
        let project = try await setUpProject()
        try age(project)
        let result = await initialize(project)
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(result.output.contains("added ios waitBindings.waitForVisibility"), result.output)
        XCTAssertEqual(try bindings(project).waitBindings["waitForHittability"], "tapReady({{element}})")
        // Neither flag was repeated; what the first run recorded stays.
        let saved = try XCTUnwrap(readInitLocations(agentsFile: project.agents.path))
        XCTAssertEqual(saved.framework, "native")
        XCTAssertEqual(saved.appID, "com.example.app")
        let changed = await initialize(project, extra: ["--app-id", "com.example.other"])
        XCTAssertTrue(changed.output.contains("com.example.other"), changed.output)
        XCTAssertEqual(readInitLocations(agentsFile: project.agents.path)?.appID, "com.example.other")
        let manifest = try project.text(project.root.appendingPathComponent(".amoo.json"))
        XCTAssertFalse(manifest.contains("notes"), manifest)
    }

    func testATerminalAsksBeforeReplacingAValueAndKeepsItByDefault() async throws {
        let project = try await setUpProject()
        try age(project)
        let edited = try project.text(project.profile)
        let prompter = ScriptedPrompter()
        _ = await update(project, extra: ["--no-skills"], prompter: prompter, interactive: true)
        XCTAssertEqual(prompter.transcript.filter { $0.contains("Replace it with") }.count, 1)
        XCTAssertEqual(try bindings(project).waitBindings["waitForHittability"], "tapReady({{element}})")

        try edited.write(to: project.profile, atomically: true, encoding: .utf8)
        let quiet = ScriptedPrompter()
        _ = await update(project, extra: ["--no-skills", "--yes"], prompter: quiet, interactive: true)
        XCTAssertTrue(quiet.transcript.isEmpty, "\(quiet.transcript)")
        XCTAssertEqual(try bindings(project).waitBindings["waitForHittability"], "tapReady({{element}})")

        let agreeing = ScriptedPrompter()
        agreeing.confirms = [true]
        _ = await update(project, extra: ["--no-skills"], prompter: agreeing, interactive: true)
        XCTAssertEqual(try bindings(project).waitBindings["waitForHittability"], "waitForHittability({{element}})")
        XCTAssertTrue(try project.text(project.profile).contains("\"teamNote\""))
    }

    func testDryRunReportsWithoutWriting() async throws {
        let project = try await setUpProject()
        try age(project)
        try FileManager.default.removeItem(at: project.root.appendingPathComponent(".amoo.json"))
        let before = try (project.text(project.agents), project.text(project.profile))
        let result = await update(project, extra: ["--dry-run", "--non-interactive"])
        XCTAssertTrue(result.output.hasPrefix("Dry run: nothing was written."), result.output)
        XCTAssertTrue(result.output.contains("waitForVisibility"), result.output)
        XCTAssertEqual(try project.text(project.agents), before.0)
        XCTAssertEqual(try project.text(project.profile), before.1)
    }

    func testBindingsOfTheDiscoveredHarnessAreNotAddedToAnotherBaseClass() async throws {
        let project = try await setUpProject()
        try """
        ```amoo-context
        {"targetPlatform": "ios", "baseClass": "OtherTestCase"}
        ```
        """.write(to: project.profile, atomically: true, encoding: .utf8)
        let result = await update(project)
        XCTAssertTrue(result.output.contains("kept ios baseClass"), result.output)
        let context = try bindings(project)
        XCTAssertEqual(context.baseClass, "OtherTestCase")
        XCTAssertTrue(context.waitBindings.isEmpty)
        XCTAssertFalse(context.harnessOwnsApp)
        XCTAssertEqual(context.selectorExpressions["tasks"], "AppUIAutomationID.Tab.tasks")
    }

    func testAHarnessAddedAfterInitIsBoundAsAWhole() async throws {
        let project = try await setUpProject(harness: "import XCTest\n")
        try project.replace(
            "\"harnessOwnsApp\" : false", with: "\"harnessOwnsApp\" : false,\n  \"targetPlatform\" : \"ios\"",
            in: project.profile
        )
        try project.replace(",\n  \"targetPlatform\" : \"ios\",", with: ",", in: project.profile)
        try sampleHarness.write(
            to: project.root.appendingPathComponent("AppUITests.swift"), atomically: true, encoding: .utf8
        )
        _ = await update(project)
        let context = try bindings(project)
        XCTAssertEqual(context.baseClass, "AppUITestCase")
        XCTAssertTrue(context.harnessOwnsApp)
        XCTAssertTrue(context.harnessLaunchesApp)
    }

    func testUpdateKeepsHandEditsInsideTheManagedBlockAndRestoresMissingLines() async throws {
        let project = try await setUpProject()
        try project.replace(
            "- Prepare devices: `amoo init` (guided) or `amoo init --help`",
            with: "- Prepare devices: ask the QA channel first\n- Test data: reset nightly\n\n### Notes\n\nKeep me.",
            in: project.agents
        )
        let review = "- Before recording or export, review `amoo.md` against existing tests and complete uncertain "
            + "bindings.\n"
        try project.replace(review, with: "", in: project.agents)
        let result = await update(project)
        XCTAssertTrue(result.output.contains("kept the Prepare devices"), result.output)
        let text = try project.text(project.agents)
        XCTAssertTrue(text.contains("- Prepare devices: ask the QA channel first\n"), text)
        XCTAssertTrue(
            text.contains("- Test data: reset nightly\n\n### Notes\n\nKeep me.\n<!-- amoo:init:end -->"),
            text
        )
        XCTAssertTrue(text.contains(review), text)
        _ = await update(project)
        XCTAssertEqual(try project.text(project.agents), text, "a second update changes nothing")
    }

    func testStatusLinesFollowTheConfigButAReworededOneStays() async throws {
        let project = try await setUpProject()
        try #"{"version": 1, "screenshots": {"scale": 0.5}}"#.write(
            to: project.root.appendingPathComponent(AmooProjectConfig.fileName), atomically: true, encoding: .utf8
        )
        try project.replace("- Sign-in: no", with: "- Sign-in: (ask QA) no", in: project.agents)
        _ = await update(project)
        let text = try project.text(project.agents)
        XCTAssertTrue(text.contains("- Screenshots: 0.5 × 1 pixel per point"), text)
        XCTAssertTrue(text.contains("- Sign-in: (ask QA) no"), text)
    }

    func testWindowsLineEndingsSurvive() async throws {
        let project = try await setUpProject()
        try age(project)
        for file in [project.agents, project.profile] {
            try project.replace("\n", with: "\r\n", in: file)
        }
        let agents = try Data(contentsOf: project.agents)
        _ = await update(project)
        XCTAssertEqual(try Data(contentsOf: project.agents), agents)
        XCTAssertEqual(try bindings(project).waitBindings["waitForVisibility"], "waitForVisibility({{element}})")
        let text = try project.text(project.profile)
        XCTAssertFalse(text.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
    }

    func testAnOuterProfileValueCountsAsSet() async throws {
        let root = try makeScratchDirectory().url
        let nested = root.appendingPathComponent("iOS")
        for directory in [root.appendingPathComponent(".git"), nested] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try sampleHarness.write(
            to: nested.appendingPathComponent("AppUITests.swift"), atomically: true, encoding: .utf8
        )
        let outer = Project(root: root)
        let inner = Project(root: nested)
        try """
        ```amoo-context
        {"targetPlatform": "ios", "repo": "iOS", "waitBindings": {"waitForHittability": "sharedWait({{element}})"}}
        ```
        """.write(to: outer.profile, atomically: true, encoding: .utf8)
        try "```amoo-context\n{\"targetPlatform\": \"ios\"}\n```\n"
            .write(to: inner.profile, atomically: true, encoding: .utf8)
        try saveInitLocations(InitSavedLocations(platform: .ios, repoPath: "iOS"), agentsFile: outer.agents.path)
        let result = await update(outer)
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertNil(try bindings(inner).waitBindings["waitForHittability"])
        XCTAssertEqual(try bindings(inner).waitBindings["waitForVisibility"], "waitForVisibility({{element}})")
        XCTAssertEqual(
            try RepositoryTestProfile.discover(from: nested, platform: .ios)?.waitBindings["waitForHittability"],
            "sharedWait({{element}})"
        )
    }

    func testUpdateOffersInstalledClientFilesInATerminalAndOnlyHintsHeadless() async throws {
        let project = try await setUpProject()
        let stale = AgentStatusReport(
            root: project.root.path, installedVersion: "0.1.0", clients: [.claude], agents: ["amoo"],
            files: [.init(path: "amoo.md", state: .outdated)], installationFound: true
        )
        let headless = await update(project, extra: ["--non-interactive"], agentStatus: { _ in stale })
        XCTAssertTrue(headless.output.contains("run amoo agent update"), headless.output)
        var targets: [String] = []
        let guided = await update(project, extra: [], interactive: true, agentStatus: { _ in stale }, updateAgents: {
            targets.append($0.target)
            return CLIResult(output: "refreshed", exitCode: 0)
        })
        XCTAssertEqual(targets, [project.root.path])
        XCTAssertTrue(guided.output.contains("refreshed"), guided.output)
    }
}

// swiftlint:enable multiline_arguments
