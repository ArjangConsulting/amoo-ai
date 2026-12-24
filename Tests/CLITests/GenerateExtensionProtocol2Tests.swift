// swiftlint:disable multiline_arguments
import AmooTools
@testable import CLI
import Foundation
import StudioProtocol
import TestCodeGenerator
import TestCommons
import TestSession
import XCTest

/// Flow-extension protocol 2 at `emit`: mapped variables reach an extension as code, and a setup reply
/// can ask for launch environment keys.
final class GenerateExtensionProtocol2Tests: XCTestCase {
    private final class Emitter: FlowExtensionEmitting, @unchecked Sendable {
        private(set) var requests: [(prefix: String, request: [String: Value])] = []
        var version = 2
        var launchEnvironment: [String: [String: Value]] = [:]

        func emit(prefix: String, request: Value, secrets _: ArtifactRedactor) throws -> Value {
            let fields = request.objectValue ?? [:]
            requests.append((prefix, fields))
            var reply: [String: Value] = ["protocol": .int(version)]
            switch fields["phase"]?.stringValue {
            case "setup":
                reply["lines"] = .array([.string("let \(prefix)Session = try \(prefix).open()")])
                reply["launch_environment"] = launchEnvironment[prefix].map(Value.object)
            case "step":
                let codes = fields["step"]?.objectValue?["expressions"]?.objectValue ?? [:]
                let pasted = codes.keys.sorted().compactMap { codes[$0]?.stringValue }.joined(separator: ", ")
                reply["lines"] = .array([.string("try \(prefix).check(\(pasted))")])
            default:
                break
            }
            return .object(reply)
        }
    }

    private func test(
        flow: String,
        context: StudioTestContext = StudioTestContext(varExpressions: ["account_email": "account.email"])
    ) throws -> StudioAuthoredTest {
        let directory = try makeScratchDirectory().url
        let flowURL = directory.appending(path: "sign-in.amoo.json")
        try flow.write(to: flowURL, atomically: true, encoding: .utf8)
        let result = try runGeneratePlanCommand(options: GeneratePlanOptions(
            flowPath: flowURL.path, outputDirectory: directory.path
        ))
        XCTAssertEqual(result.exitCode, 0, result.output)
        let data = try Data(contentsOf: directory.appending(path: "plan.json"))
        return try VarExpressions.applying(
            to: JSONDecoder().decode(StudioAuthoredTest.self, from: data).replacingTestContext(context)
        )
    }

    private let flow = """
    { "platform": "ios", "vars": { "account_email": "", "token": "t-1" }, "steps": [
      { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app" } },
      { "tool": "auth.check", "arguments": { "times": 1, "claims": {
        "sub": "${account_email}", "auth": "Bearer ${token} for ${account_email}", "plain": "${token}" } } } ] }
    """

    func testAStepThatRefersToAMappedVarCarriesItsCodeByPointer() throws {
        let emitter = Emitter()
        let attached = try attachingExtensionCode(
            to: test(flow: flow), framework: "xcuitest", allowIncomplete: false, emitter: emitter
        )

        let step = try XCTUnwrap(emitter.requests.first { $0.request["phase"] == .string("step") }?.request)
        XCTAssertEqual(step["protocols"], .array([.int(1), .int(2)]))
        XCTAssertEqual(step["var_expressions"], .object(["account_email": .string("account.email")]))
        XCTAssertEqual(step["vars"], .object(["token": .string("t-1")]), "a mapped var has no literal")
        let fields = try XCTUnwrap(step["step"]?.objectValue)
        XCTAssertEqual(fields["arguments"], .object(["times": .int(1), "claims": .object([
            "sub": .string("${account_email}"),
            "auth": .string("Bearer t-1 for ${account_email}"),
            "plain": .string("t-1")
        ])]))
        XCTAssertEqual(fields["expressions"], .object([
            "/claims/sub": .string("account.email"),
            "/claims/auth": .string(#""Bearer t-1 for \(account.email)""#)
        ]))
        XCTAssertEqual(fields["expression_forms"], .object([
            "/claims/sub": .string("whole"), "/claims/auth": .string("interpolated")
        ]))
        let source = try XCUITestEmitter().generate(attached).source
        XCTAssertTrue(source.contains(#"try auth.check("Bearer t-1 for \(account.email)", account.email)"#), source)
    }

    func testKotlinGetsKotlinCode() throws {
        let emitter = Emitter()
        _ = try attachingExtensionCode(
            to: test(flow: flow), framework: "espresso", allowIncomplete: false, emitter: emitter
        )
        let step = try XCTUnwrap(emitter.requests.first { $0.request["phase"] == .string("step") }?.request)
        XCTAssertEqual(
            step["step"]?.objectValue?["expressions"]?.objectValue?["/claims/auth"],
            .string(#""Bearer t-1 for ${account.email}""#)
        )
    }

    func testAVersionOneReplyToAStepWithExpressionsIsARefusal() throws {
        let emitter = Emitter()
        emitter.version = 1
        XCTAssertThrowsError(try attachingExtensionCode(
            to: test(flow: flow), framework: "xcuitest", allowIncomplete: false, emitter: emitter
        )) { error in
            XCTAssertTrue("\(error)".contains("auth.check: answered protocol 1"), "\(error)")
        }
    }

    func testWithoutVarExpressionsAStepIsAsBefore() throws {
        let emitter = Emitter()
        emitter.version = 1
        _ = try attachingExtensionCode(
            to: test(flow: flow, context: StudioTestContext()), framework: "xcuitest", allowIncomplete: false,
            emitter: emitter
        )
        let step = try XCTUnwrap(emitter.requests.first { $0.request["phase"] == .string("step") }?.request)
        XCTAssertNil(step["step"]?.objectValue?["expressions"])
        XCTAssertEqual(step["var_expressions"], .object([:]))
        XCTAssertEqual(
            step["step"]?.objectValue?["arguments"]?.objectValue?["claims"]?.objectValue?["sub"], .string("")
        )
    }

    func testAMappedVarInAnArgumentKeyIsRefused() throws {
        let keyed = """
        { "platform": "ios", "vars": { "account_email": "" }, "steps": [
          { "tool": "auth.check", "arguments": { "claims": { "${account_email}": "x" } } } ] }
        """
        XCTAssertThrowsError(try attachingExtensionCode(
            to: test(flow: keyed), framework: "xcuitest", allowIncomplete: false, emitter: Emitter()
        )) { error in
            XCTAssertEqual(error as? ExtensionCodeError, .referenceInKey(tool: "auth.check", key: "${account_email}"))
        }
    }

    // MARK: - launch_environment

    private let launchFlow = """
    { "platform": "ios", "extensions": ["moq", "auth"], "steps": [
      { "tool": "device_launch_app", "arguments": { "app_id": "com.example.app", "environment": "RECORDED=on" } },
      { "tool": "tap_element", "arguments": { "id": "go" } } ] }
    """

    func testExtensionLaunchKeysAreSetAfterEverySetupAndBeforeTheLaunch() throws {
        let emitter = Emitter()
        emitter.launchEnvironment = [
            "moq": ["MOCK_URL": .string("moqSession.url"), "RECORDED": .string("ignored")],
            "auth": ["AUTH_TOKEN": .string("authSession.token")]
        ]
        let attached = try attachingExtensionCode(
            to: test(flow: launchFlow, context: StudioTestContext()), framework: "xcuitest", allowIncomplete: false,
            emitter: emitter
        )
        let source = try XCUITestEmitter().generate(attached).source

        let setups = try ["let authSession = try auth.open()", "let moqSession = try moq.open()"].map {
            try XCTUnwrap(source.range(of: $0), source).lowerBound
        }
        let keys = try [
            #"app.launchEnvironment["MOCK_URL"] = moqSession.url"#,
            #"app.launchEnvironment["AUTH_TOKEN"] = authSession.token"#
        ].map { try XCTUnwrap(source.range(of: $0), source).lowerBound }
        let launch = try XCTUnwrap(source.range(of: "app.launch()")).lowerBound
        XCTAssertLessThan(try XCTUnwrap(setups.max()), try XCTUnwrap(keys.min()), source)
        XCTAssertLessThan(try XCTUnwrap(keys.max()), launch, source)
        XCTAssertTrue(source.contains(#"app.launchEnvironment["RECORDED"] = "on""#), "the flow's own key wins")
        XCTAssertFalse(source.contains("ignored"), source)
    }

    func testTwoExtensionsSettingOneKeyIsAnError() throws {
        let emitter = Emitter()
        emitter.launchEnvironment = ["moq": ["URL": .string("a")], "auth": ["URL": .string("b")]]
        XCTAssertThrowsError(try attachingExtensionCode(
            to: test(flow: launchFlow, context: StudioTestContext()), framework: "xcuitest", allowIncomplete: false,
            emitter: emitter
        )) { error in
            guard case let .duplicateLaunchKey(key, prefixes) = error as? ExtensionCodeError else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(key, "URL")
            XCTAssertEqual(Set(prefixes), ["moq", "auth"])
        }
    }

    func testAHarnessThatLaunchesLeavesNoPlaceForExtensionKeys() throws {
        let emitter = Emitter()
        emitter.launchEnvironment = ["moq": ["MOCK_URL": .string("moqSession.url")]]
        XCTAssertThrowsError(try attachingExtensionCode(
            to: test(flow: launchFlow, context: StudioTestContext(
                baseClass: "AppUITestCase", harnessLaunchesApp: true
            )),
            framework: "xcuitest", allowIncomplete: false, emitter: emitter
        )) { error in
            XCTAssertEqual(error as? ExtensionCodeError, .noLaunchSite(keys: ["moq": ["MOCK_URL"]], platform: .ios))
        }
    }
}

// swiftlint:enable multiline_arguments
