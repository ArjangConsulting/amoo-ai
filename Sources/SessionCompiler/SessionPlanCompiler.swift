import AmooCore
import Foundation
import StudioProtocol
import TestSession

/// A step recorded in a `.amoo.json` flow file, runnable via `amoo flow` with no translation.
/// Mirrors `TestFlow.Step` in `Sources/CLI/FlowCommand.swift` — kept separate (rather than
/// shared) because `TestFlow` lives in the `CLI` executable target, which `AmooTools` cannot
/// depend on. Field names/order match exactly so a `CompiledSessionFlow` round-trips through
/// the same JSON shape `amoo flow` expects.
public struct CompiledSessionFlow: Codable, Equatable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        public let name: String?
        public let tool: String
        public let arguments: [String: String]

        public init(name: String? = nil, tool: String, arguments: [String: String]) {
            self.name = name
            self.tool = tool
            self.arguments = arguments
        }
    }

    public let platform: String
    public let deviceID: String
    public let steps: [Step]

    enum CodingKeys: String, CodingKey {
        case platform
        case deviceID = "device_id"
        case steps
    }

    public init(platform: String, deviceID: String, steps: [Step]) {
        self.platform = platform
        self.deviceID = deviceID
        self.steps = steps
    }
}

/// One action excluded from `compiledPlan.toolOperations`, or included with an approximate
/// translation, surfaced so the caller knows what to review before generating code.
///
/// Aliased to the `StudioProtocol` type so there is exactly one warning shape in the system: the
/// same values returned here are also persisted inside `StudioCompiledPlan.warnings`, which is what
/// lets `amoo generate test` detect dropped steps in a plan it reads back off disk.
public typealias SessionPlanWarning = StudioPlanWarning

public enum SessionPlanCompilerError: Error, Equatable, CustomStringConvertible {
    case unsupportedPlatform(String)

    public var description: String {
        switch self {
        case let .unsupportedPlatform(value):
            "Session records an unsupported platform '\(value)'; expected iOS, Android or macOS."
        }
    }
}

public struct CompileSessionToPlanResult: Codable, Sendable {
    public let testFlow: CompiledSessionFlow
    public let studioTest: StudioAuthoredTest
    public let warnings: [SessionPlanWarning]
    /// Every run of two or more consecutive identical taps, collapsed or not, with the gaps that
    /// decided it. This is the evidence for tuning `retryTapInterval` — the default is a guess, and
    /// the runs it *declines* to collapse are as informative as the ones it does.
    public let retryRunObservations: [SessionPlanCompiler.RetryRunObservation]
    /// The interval this compile actually used, so a report is interpretable on its own.
    public let retryTapIntervalSeconds: Double

    public init(
        testFlow: CompiledSessionFlow,
        studioTest: StudioAuthoredTest,
        warnings: [SessionPlanWarning],
        retryRunObservations: [SessionPlanCompiler.RetryRunObservation] = [],
        retryTapIntervalSeconds: Double = SessionPlanCompiler.defaultRetryTapInterval
    ) {
        self.testFlow = testFlow
        self.studioTest = studioTest
        self.warnings = warnings
        self.retryRunObservations = retryRunObservations
        self.retryTapIntervalSeconds = retryTapIntervalSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case testFlow, studioTest, warnings, retryRunObservations, retryTapIntervalSeconds
    }

    /// Both new fields post-date plans already written to disk, so absence decodes to the
    /// pre-existing behaviour rather than failing to read an older artifact.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        testFlow = try container.decode(CompiledSessionFlow.self, forKey: .testFlow)
        studioTest = try container.decode(StudioAuthoredTest.self, forKey: .studioTest)
        warnings = try container.decodeIfPresent([SessionPlanWarning].self, forKey: .warnings) ?? []
        retryRunObservations = try container.decodeIfPresent(
            [SessionPlanCompiler.RetryRunObservation].self,
            forKey: .retryRunObservations
        ) ?? []
        retryTapIntervalSeconds = try container.decodeIfPresent(
            Double.self,
            forKey: .retryTapIntervalSeconds
        ) ?? SessionPlanCompiler.defaultRetryTapInterval
    }
}

/// Compiler pipeline helpers are split across extensions.
/// Deterministically translates a recorded `SessionReport` into both a directly-replayable
/// `CompiledSessionFlow` (for `amoo flow`) and a best-effort `StudioAuthoredTest` (for
/// `amoo generate test --plan`). No LLM involved — this mirrors the mechanical nature of a
/// recording, as opposed to `StudioChatService`'s conversational plan authoring.
public enum SessionPlanCompiler {
    struct TranslatedAction {
        let studioTool: StudioTool
        let studioArguments: [String: String]
        let approximate: Bool
    }

    /// amoo's own session / codegen lifecycle tools. They never touch the app under test, so they
    /// must never surface as a step — not even as an `XCTFail` placeholder — in a generated test.
    ///
    /// Legacy recordings may still contain these calls; ignore them instead of emitting failing test steps.
    static let controlPlaneTools: Set<String> = [
        "start_session", "start_test_session", "end_session", "end_test_session",
        "list_sessions", "get_session_report", "compile_session_to_plan", "session_startup_status"
    ]

    // One case per MCP tool that needs remapping; splitting the lookup would only hide the table.
    // swiftlint:disable cyclomatic_complexity

    /// MCP tool names that map onto Studio's codegen-facing tool vocabulary, and how their
    /// arguments translate. Anything not listed here has no Studio-tool equivalent and is
    /// excluded from `compiledPlan.toolOperations` (but still included, untranslated, in the
    /// replayable `testFlow`).
    static func translate(toolName: String, arguments: [String: String]) -> TranslatedAction? {
        if let tool = StudioTool(rawValue: toolName), directTranslations.contains(tool) {
            return standingInForCredential(.init(studioTool: tool, studioArguments: arguments, approximate: false))
        }
        switch toolName {
        case "fill_field":
            return standingInForCredential(translateFillField(arguments))
        case "drag":
            return translateDrag(arguments)
        case "pinch":
            return translatePinch(arguments)
        case "assert_visible":
            return translateAssertVisible(arguments)
        case "assert_absent":
            return translateAssertAbsent(arguments)
        case "assert_value":
            return translateAssertValue(arguments)
        case "assert_enabled":
            return translateAssertEnabled(arguments)
        case "assert_checked":
            return translateAssertChecked(arguments)
        case "assert_state_description":
            return translateAssertStateDescription(arguments)
        case "assert_selected":
            return translateAssertSelected(arguments)
        default:
            return nil
        }
    }

    // swiftlint:enable cyclomatic_complexity

    struct ProcessedAction {
        let operation: StudioToolOperation?
        let step: StudioAuthoredTest.Step?
        let warnings: [SessionPlanWarning]
    }

    // Keeps the ordered action-classification and warning pipeline visible in one place.
    // swiftlint:disable:next function_body_length cyclomatic_complexity
    static func process(
        index: Int,
        action: SessionAction,
        next: SessionAction?,
        retry: RetryContext
    ) -> ProcessedAction {
        let transient = looksTransient(action)

        // amoo's own lifecycle calls are never an application test step. Drop them before any
        // vocabulary check so a recorded `compile_session_to_plan` (from an `end_session` recompile
        // or an explicit call) becomes a `.notApplicable` note, never an `.excluded` gap.
        if controlPlaneTools.contains(action.toolName) {
            return ProcessedAction(
                operation: nil,
                step: nil,
                warnings: [SessionPlanWarning(
                    kind: .notApplicable,
                    actionIndex: index,
                    toolName: action.toolName,
                    reason: "amoo session/codegen control-plane call; never part of the generated test"
                )]
            )
        }

        if let warning = unsupportedAccessibilityAssertion(index: index, action: action)
            ?? untranslatableDeviceState(index: index, action: action) {
            return ProcessedAction(operation: nil, step: nil, warnings: [warning])
        }

        // Legacy reports may mark audits as test steps; observations never become assertions.
        if DiagnosticEvidence.toolNames.contains(action.toolName) {
            return ProcessedAction(
                operation: nil,
                step: nil,
                warnings: [SessionPlanWarning(
                    kind: .notApplicable,
                    actionIndex: index,
                    toolName: action.toolName,
                    reason: "diagnostic observation; evidence retained in the session report"
                )]
            )
        }

        // A failed selector is evidence from exploration, never a replayable test instruction.
        // Check isError as well as intent so plans compiled from recordings made before intent was
        // introduced receive the same safety guarantee.
        if action.isError || action.intent == .failedProbe {
            return ProcessedAction(
                operation: nil,
                step: nil,
                warnings: [SessionPlanWarning(
                    kind: .notApplicable,
                    actionIndex: index,
                    toolName: action.toolName,
                    reason: "failed exploratory action omitted from compiledPlan: \(action.result)",
                    transient: transient
                )]
            )
        }
        if action.intent == .diagnostic, queryOnlyTools.contains(action.toolName) {
            return processInspection(index: index, action: action, next: next, transient: transient)
        }
        if action.intent == .diagnostic || action.intent == .recovery {
            return ProcessedAction(
                operation: nil,
                step: nil,
                warnings: [SessionPlanWarning(
                    kind: .notApplicable,
                    actionIndex: index,
                    toolName: action.toolName,
                    reason: "\(action.intent.rawValue) action intentionally omitted from compiledPlan",
                    transient: transient
                )]
            )
        }

        if let processed = extensionStep(index: index, action: action) {
            return processed
        }
        guard let translated = translate(toolName: action.toolName, arguments: action.arguments) else {
            if queryOnlyTools.contains(action.toolName) {
                return processInspection(index: index, action: action, next: next, transient: transient)
            }
            let warning = SessionPlanWarning(
                kind: .excluded,
                actionIndex: index,
                toolName: action.toolName,
                reason: excludedReason(for: action),
                transient: transient,
                // An authored assertion that cannot be compiled leaves nothing in the plan to fail,
                // which is a different problem from a missing step.
                category: assertionTools.contains(action.toolName) ? .assertionUnsupported : .actionExcluded,
                selector: selectorSummary(action.arguments)
            )
            return ProcessedAction(operation: nil, step: nil, warnings: [warning])
        }

        var warnings: [SessionPlanWarning] = []
        if translated.approximate {
            warnings.append(SessionPlanWarning(
                kind: .approximate,
                actionIndex: index,
                toolName: action.toolName,
                reason: "translated to '\(translated.studioTool.rawValue)' using an approximate selector mapping;"
                    + " review before generating",
                category: assertionTools.contains(action.toolName) ? .assertionWeakened : nil,
                selector: selectorSummary(action.arguments)
            ))
        }
        warnings.append(contentsOf: coverageWarnings(index: index, action: action, translated: translated))
        if translated.studioArguments.values.contains(where: { $0.contains("<redacted") }) {
            warnings.append(SessionPlanWarning(
                kind: .redacted,
                actionIndex: index,
                toolName: action.toolName,
                reason: "contains a redacted value that must be hand-filled before replay or codegen"
            ))
        }
        warnings += unresolvedVariableWarnings(index: index, action: action, translated.studioArguments)
        if transient {
            warnings.append(transientWarning(index: index, toolName: action.toolName))
        }
        if retry.count > 1 {
            warnings.append(retryWarning(
                index: index,
                toolName: action.toolName,
                retryCount: retry.count,
                interval: retry.interval,
                gaps: retry.gaps
            ))
        }

        let stepID = "step-\(index)"
        let operation = StudioToolOperation(
            id: stepID,
            // Back to a String at the boundary: the plan's wire format is unchanged.
            tool: translated.studioTool.rawValue,
            arguments: translated.studioArguments
        )
        let described = describe(tool: translated.studioTool, arguments: translated.studioArguments)
        let step = StudioAuthoredTest.Step(id: stepID, instruction: described.instruction, expected: described.expected)
        return ProcessedAction(operation: operation, step: step, warnings: warnings)
    }

    /// A `describe_screen` / `find_elements` / `get_view_hierarchy` right before a state change
    /// usually encodes "I verified X was on screen". Compile the last such inspection into an
    /// `assert_visible` for the element it queried; if it queried nothing assertable, keep it out
    /// of the plan but point out that an assertion belongs there.
    private static func processInspection(
        index: Int,
        action: SessionAction,
        next: SessionAction?,
        transient: Bool
    ) -> ProcessedAction {
        let precedesTransition = next.map(isTransition) ?? false
        let isSuccessfulTrailingAssertion = next == nil && action.toolName == "find_elements"
            && action.result.contains("Found 0 element(s)") == false
        guard precedesTransition || isSuccessfulTrailingAssertion, let selector = inspectionSelector(action) else {
            let reason = precedesTransition
                ? "inspection right before a state change, but it queried nothing assertable; "
                + "consider adding an explicit assertion here"
                : "inspection-only tool with no effect on the app; intentionally omitted from compiledPlan"
            var warnings = [SessionPlanWarning(
                kind: .notApplicable,
                actionIndex: index,
                toolName: action.toolName,
                reason: reason,
                transient: transient,
                category: .inspectionOmitted,
                selector: selectorSummary(action.arguments)
            )]
            if let state = observedSelectedState(action) {
                warnings.append(selectedStateNotAsserted(index: index, action: action, state: state))
            }
            return ProcessedAction(operation: nil, step: nil, warnings: warnings)
        }
        let stepID = "step-\(index)"
        let operation = StudioToolOperation(
            id: stepID,
            tool: StudioTool.assertVisible.rawValue,
            arguments: selector
        )
        let described = describe(tool: .assertVisible, arguments: selector)
        let step = StudioAuthoredTest.Step(id: stepID, instruction: described.instruction, expected: described.expected)
        var warnings = [SessionPlanWarning(
            kind: .approximate,
            actionIndex: index,
            toolName: action.toolName,
            reason: "observation compiled into an assert_visible nobody authored, on its queried element; "
                + "confirm this is the check the recording meant to make",
            transient: transient,
            category: .observationApproximated,
            selector: selectorSummary(selector)
        )]
        if let state = observedSelectedState(action) {
            warnings.append(selectedStateNotAsserted(index: index, action: action, state: state))
        }
        return ProcessedAction(operation: operation, step: step, warnings: warnings)
    }

    // Preserve ordered plan construction and validation.
    // swiftlint:disable function_body_length
    /// - Parameter retryTapInterval: How close together identical taps must be to read as a retry
    ///   loop rather than deliberate repeats. Defaults to `AMOO_RETRY_TAP_INTERVAL_MS`, then
    ///   `defaultRetryTapInterval`. See that property for why this is tunable and not a fixed
    ///   constant — every run of repeated taps reports its gaps in `retryRunObservations` so the
    ///   value can be chosen from real recordings.
    /// - Parameter context: The app's test context, else the one the recording's codegen intent
    ///   carries. Its `labelExpressions` decide which text selectors are the project's own localized
    ///   lookups rather than visible copy.
    public static func compile(
        report: SessionReport,
        testName: String?,
        testDescription: String?,
        retryTapInterval: TimeInterval? = nil,
        context: StudioTestContext? = nil
    ) throws -> CompileSessionToPlanResult {
        let interval = retryTapInterval ?? retryTapIntervalFromEnvironment()
        guard let platform = Platform(lenient: report.platform) else {
            throw SessionPlanCompilerError.unsupportedPlatform(report.platform)
        }
        let flowSteps = report.actions.map {
            CompiledSessionFlow.Step(tool: $0.toolName, arguments: $0.arguments)
        }
        let testFlow = CompiledSessionFlow(
            platform: report.platform,
            deviceID: report.deviceID,
            steps: flowSteps
        )

        let retries = retryRuns(report.actions, interval: interval)
        let processed = processActions(
            report.actions,
            retries: retries,
            interval: interval,
            appID: report.appID,
            platform: platform,
            session: SessionLaunch(arguments: report.launchArguments, environment: report.launchEnvironment)
        )
        let toolOperations = annotatePresetOptionTaps(processed.compactMap(\.operation))
        let steps = processed.compactMap(\.step)
        let context = try context ?? recordedContext(of: report)
        var warnings = processed.flatMap(\.warnings) + qualityWarnings(report.actions, toolOperations, context: context)
        if (report.launchArguments + Array(report.launchEnvironment.values))
            .contains(where: { $0.contains("<redacted") }) {
            warnings.append(SessionPlanWarning(
                kind: .redacted,
                actionIndex: 0,
                toolName: "start_session",
                reason: "Launch metadata contains redacted secrets; bind runtime credentials before exporting."
            ))
        }

        // A recording made through the MCP flow keeps `compile_session_to_plan` out of its history,
        // so its `test_name` / `test_description` would otherwise be lost when `end_session` (or a
        // re-run of `amoo generate plan`) recompiles the report. Recover them from any control-plane
        // call the history still carries, so the descriptive name survives a recompile.
        let recordedName = report.actions.last {
            controlPlaneTools.contains($0.toolName) && ($0.arguments["test_name"]?.isEmpty == false)
        }?.arguments["test_name"]
        let recordedDescription = report.actions.last {
            controlPlaneTools.contains($0.toolName) && ($0.arguments["test_description"]?.isEmpty == false)
        }?.arguments["test_description"]

        let name = testName ?? report.codegenIntent?.testName ?? report
            .testName ?? recordedName ?? semanticTestName(for: report)
        let description = testDescription ?? report.codegenIntent?.testDescription ?? recordedDescription
            ?? "Generated from session \(report.sessionID) (\(report.appID) on \(report.deviceID))"

        var studioTest = StudioAuthoredTest(
            formatVersion: 1,
            name: name,
            description: description,
            platform: platform,
            steps: steps,
            requirements: StudioTestRequirements(
                appId: report.appID,
                deviceName: report.deviceID,
                launchArguments: report.launchArguments,
                launchEnvironment: report.launchEnvironment
            ),
            compiledPlan: StudioCompiledPlan(
                compiler: "session-compiler",
                compilerVersion: "1",
                toolOperations: toolOperations,
                // Persisted into the plan, not just returned alongside it, so a plan saved to disk
                // still knows what went missing when `amoo generate test` reads it back later.
                warnings: warnings.isEmpty ? [] : warnings
            )
        )

        studioTest = context.map { studioTest.replacingTestContext($0) } ?? studioTest
        return CompileSessionToPlanResult(
            testFlow: testFlow,
            studioTest: studioTest,
            warnings: warnings,
            retryRunObservations: retries.observations,
            retryTapIntervalSeconds: interval
        )
    }
}

// swiftlint:enable function_body_length
