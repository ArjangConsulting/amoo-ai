import AmooTools
@testable import CLI
import Foundation
import TestSession
import XCTest

/// Steps as a `describe` reply lists them, each with its name and a description.
func describedSteps(_ names: [String]) -> Value {
    .array(names.map { .object(["name": .string($0), "description": .string("Does \($0).")]) })
}

/// What amoo reads from a `describe` reply, what it ignores, and what it refuses.
final class FlowExtensionDescriptionTests: XCTestCase {
    private func parse(_ json: String, secrets: ArtifactRedactor = ArtifactRedactor()) throws
        -> FlowExtensionDescription {
        let reply = try JSONDecoder().decode(Value.self, from: Data(json.utf8))
        return try FlowExtensionDescription(reply: reply, prefix: "example", secrets: secrets)
    }

    private func parse(step: String) throws -> FlowExtensionDescription.Step? {
        try parse(#"{ "description": "A stub.", "steps": [ \#(step) ] }"#).steps.first
    }

    func testReadsADescriptionInFull() throws {
        let description = try parse("""
        { "protocol": 1, "description": "Drives a mock server.", "steps": [
          { "name": "select_variant", "description": "Serves a canned response." },
          { "name": "assert_request", "description": "Checks requests.",
            "check": { "kind": "exact_count", "argument": "times" },
            "needs_settle_when": ["distinct", "increasing"] },
          { "name": "assert_no_errors", "description": "Fails on an error.", "check": { "kind": "absence" } } ] }
        """)
        XCTAssertEqual(description.description, "Drives a mock server.")
        XCTAssertEqual(description.steps, [
            .init(name: "select_variant", description: "Serves a canned response."),
            .init(
                name: "assert_request",
                description: "Checks requests.",
                check: .exactCount(argument: "times"),
                needsSettleWhen: ["distinct", "increasing"]
            ),
            .init(name: "assert_no_errors", description: "Fails on an error.", check: .absence)
        ])
    }

    func testIgnoresWhatItDoesNotKnow() throws {
        let description = try parse("""
        { "description": "A stub.", "version": "2.0", "x_owner": 1, "steps": [
          { "name": "a", "description": "A.", "drives_app": true, "x_tags": [],
            "check": { "kind": "absence", "window": 5, "x_note": "n" } },
          { "name": "b", "description": "B.", "check": { "kind": "at_most", "argument": 7 } } ] }
        """)
        XCTAssertEqual(description.steps, [
            .init(name: "a", description: "A.", check: .absence),
            .init(name: "b", description: "B.")
        ])
    }

    func testRefusesAKnownPropertyOfTheWrongShapeByPathWithoutQuotingIt() {
        let step = { (properties: String) in
            #"{ "description": "A stub.", "steps": [ { "name": "a", "description": "A." }, \#(properties) ] }"#
        }
        let named = { (properties: String) in step(#"{ "name": "b", "description": "B.", \#(properties) }"#) }
        let replies = [
            (#"{ "steps": [] }"#, "description"),
            (#"{ "description": " ", "steps": [] }"#, "description"),
            (#"{ "description": "A stub." }"#, "steps"),
            (#"{ "description": "A stub.", "steps": "LEAK" }"#, "steps"),
            (step(#""LEAK""#), "steps[1]"),
            (step(#"{ "description": "B." }"#), "steps[1].name"),
            (step(#"{ "name": "LEAK", "description": "B." }"#), "steps[1].name"),
            (step(#"{ "name": "a", "description": "LEAK", "check": { "kind": "absence" } }"#), "steps[1].name"),
            (step(#"{ "name": "b" }"#), "steps[1].description"),
            (step(#"{ "name": "b", "description": "" }"#), "steps[1].description"),
            (named(#""check": "LEAK""#), "steps[1].check"),
            (named(#""check": {}"#), "steps[1].check.kind"),
            (named(#""check": { "kind": "LEAK" }"#), "steps[1].check.kind"),
            (named(#""check": { "kind": "exact_count" }"#), "steps[1].check.argument"),
            (named(#""check": { "kind": "exact_count", "argument": "LEAK it" }"#), "steps[1].check.argument"),
            (named(#""needs_settle_when": "LEAK""#), "steps[1].needs_settle_when"),
            (named(#""needs_settle_when": ["a", "LEAK"]"#), "steps[1].needs_settle_when[1]")
        ]
        for (reply, path) in replies {
            XCTAssertThrowsError(try parse(reply), reply) { error in
                guard case let FlowExtensionError.invalidDescription(executable, refused, _) = error else {
                    return XCTFail("\(error)")
                }
                XCTAssertEqual(executable, "amoo-ext-example")
                XCTAssertEqual(refused, path, reply)
                XCTAssertFalse("\(error)".contains("LEAK"), "\(error)")
            }
        }
    }

    /// The secret straddles the cut of the shortened text, so masking after it would leave its start.
    func testMasksDescriptionsBeforeShorteningThem() throws {
        var secrets = ArtifactRedactor()
        secrets.register("hunter2-token")
        let lead = String(repeating: "x", count: FlowExtensionDescription.Step.summaryLength - 5)
        let description = try parse("""
        { "description": "Uses hunter2-token.", "steps": [
          { "name": "a", "description": "\(lead) hunter2-token" } ] }
        """, secrets: secrets)
        XCTAssertEqual(description.description, "Uses <redacted>.")
        XCTAssertEqual(description.steps.first?.description, lead + " <redacted>")
        XCTAssertEqual(description.offered, "a (\(lead) <red…)")
    }

    func testListsWhatIsOfferedOnOneLine() throws {
        let description = try parse(#"""
        { "description": "A stub.", "steps": [
          { "name": "b", "description": "Second.\nMore." }, { "name": "a", "description": "First." } ] }
        """#)
        XCTAssertEqual(description.offered, "a (First.), b (Second. More.)")
        XCTAssertNil(try parse(step: #"{ "name": "a", "description": "A." }"#)?.check)
    }

    // MARK: - A run

    /// Answers every verb, and `describe` with step names alone, the format before steps were described.
    private actor NameOnlyInvoker: FlowExtensionInvoking {
        private(set) var verbs: [String] = []

        func invoke(prefix _: String, verb: String, request _: Value, timeout _: Swift.Duration) async throws -> Value {
            verbs.append(verb)
            return .object(["protocol": .int(1), "ok": .bool(true), "steps": .array([.string("check")])])
        }
    }

    private struct Executor: ToolExecutor {
        func execute(toolName: String, arguments _: [String: String]) async -> ToolResult {
            XCTFail("\(toolName) ran")
            return .success("ok")
        }
    }

    func testARunDoesNotStartWithAnExtensionThatOnlyNamesItsSteps() async throws {
        let invoker = NameOnlyInvoker()
        var context = FlowRunContext(environment: [:])
        context.extensions = FlowExtensionSession(invoker: invoker, run: FlowExtensionRun(id: "run-1", platform: "ios"))
        let flow = #"{ "platform": "ios", "steps": [ { "tool": "press_back" }, { "tool": "example.check" } ] }"#

        let result = try await runFlowSteps(
            JSONDecoder().decode(TestFlow.self, from: Data(flow.utf8)), executor: Executor(), context: context
        )

        XCTAssertEqual(result.verdictReason, "extension_not_started")
        XCTAssertTrue(result.lines[0].contains("amoo-ext-example describe replied with a description"), result.lines[0])
        XCTAssertTrue(result.lines[0].contains("Update the extension"), result.lines[0])
        let verbs = await invoker.verbs
        XCTAssertEqual(verbs, ["describe"])
    }
}
