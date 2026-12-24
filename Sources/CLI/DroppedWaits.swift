import AmooLogging
import Foundation
import SessionCompiler
import StudioProtocol
import TestSession

private let logger = AmooLogger.forType(DroppedWaits.self)

/// A plan holds no `wait` steps, since a generated test waits for what each step needs. A pause before
/// an `assert_absent` or an `assert_selected_count` of zero, or before an extension's step that says its result can
/// still change, is different:
/// it gives something unwanted time to happen, and the generated check does not wait for that.
/// `generate plan` records a warning for it. What an extension's step depends on comes only from its
/// `describe` reply and the step's arguments, never from their names.
enum DroppedWaits {
    /// An extension could not say whether one of its steps depends on the pause before it.
    struct Undecided: Error, CustomStringConvertible {
        var tool: String
        var step: Int
        var waits: [String]
        var underlying: any Error

        var description: String {
            "generate plan has to ask an extension about \(tool) at flow step \(step), and could not. A generated"
                + " test leaves out \(DroppedWaits.named(waits)) before it, and only the extension can say whether"
                + " the step depends on that pause.\n\(underlying)\nNo plan was written. Fix this, then run"
                + " generate plan again."
        }
    }

    /// The declared count of an extension's step refers to variables the flow does not set, so the plan
    /// cannot say whether the step checks for an exact count.
    struct UnknownCount: Error, CustomStringConvertible {
        var tool: String
        var step: Int
        var waits: [String]
        var unset: UnsetCount

        var description: String {
            let names = unset.variables.map { "${\($0)}" }.joined(separator: ", ")
            return "\(tool) at flow step \(step) takes its count, \(unset.argument), from \(names), which the flow's"
                + " vars do not set. A generated test leaves out \(DroppedWaits.named(waits)) before it, and whether"
                + " that weakens the check depends on the count. generate plan does not read the environment, so that"
                + " a flow always gives the same plan.\nNo plan was written. Write the count in the step or set it in"
                + " the flow's vars, then run generate plan again."
        }
    }

    /// The argument holding a step's count, and the variables in it that have no value.
    struct UnsetCount: Error {
        var argument: String
        var variables: [String]
    }

    /// The warnings for the flow at `url`, asking `describer` about its extensions with the flow's secret
    /// values masked.
    static func warnings(
        for flow: TestFlow,
        at url: URL,
        actionSteps: [Int],
        describer: any FlowExtensionDescribing
    ) throws -> [StudioPlanWarning] {
        var secrets = ArtifactRedactor()
        for value in flowSecretValues(flow, overrides: [:], environment: ProcessInfo.processInfo.environment) {
            secrets.register(value)
        }
        let run = FlowExtensionRun(id: UUID().uuidString, flowPath: url.path, platform: flow.platform.lowercased())
        do {
            return try warnings(for: flow, actionSteps: actionSteps) {
                try describer.describe(prefix: $0, run: run, secrets: secrets)
            }
        } catch {
            logger.error("Extension could not be asked about a pause", error: error, context: "action=describe")
            throw error
        }
    }

    /// One warning per `assert_absent`, `assert_selected_count` of zero or such extension step of `flow`, its calls
    /// expanded, that a `wait`
    /// precedes with no step that drives the app between them. `actionSteps` gives each plan action's flow step index.
    /// A step with `repeat` gets one, at its first action: each run has the same arguments and follows the same `wait`.
    ///
    /// `describe` is called at most once per extension, and only for one with a step after a `wait`.
    ///
    /// - Throws: ``Undecided`` when an extension it has to ask cannot be asked or does not offer the step, and
    ///   ``UnknownCount`` when the count such a step declares has no value in the flow.
    private static func warnings(
        for flow: TestFlow,
        actionSteps: [Int],
        describe: (String) throws -> FlowExtensionDescription
    ) throws -> [StudioPlanWarning] {
        var waits: [String] = []
        var warnings: [StudioPlanWarning] = []
        var described: [String: FlowExtensionDescription] = [:]
        for (index, step) in flow.steps.enumerated() {
            let arguments = step.arguments.mapValues { FlowVariableText.filling($0, from: flow.vars) }
            if step.tool == FlowPseudoTool.wait {
                waits.append("\(index + 1) (\(duration(arguments, repeats: step.repeatCount)))")
                continue
            }
            guard let (tool, _) = flowStepForPlan(step) else { continue }
            if let owned = FlowExtensionTool(toolName: tool) {
                guard !waits.isEmpty, let action = actionSteps.firstIndex(of: index) else { continue }
                let reliance = try reliance(on: waits, of: step, at: index + 1, filled: arguments) {
                    let description = try described[owned.prefix] ?? describe(owned.prefix)
                    described[owned.prefix] = description
                    guard let declared = description.step(named: owned.step) else {
                        throw FlowExtensionError.unknownStep(tool: tool, offered: description)
                    }
                    return declared
                }
                if let reliance {
                    warnings.append(warning(
                        waits: waits,
                        check: check(tool, number: index + 1, of: step, detail: reliance.detail),
                        action: action,
                        tool: tool,
                        reliance: reliance
                    ))
                }
                continue
            }
            guard flowIntent(forTool: tool, arguments: arguments) != .testStep else {
                waits = []
                continue
            }
            // A count of zero is met before anything has had time to appear, as an absence is.
            let expectsNone = tool == "assert_absent"
                || (tool == StudioTool.assertSelectedCount.rawValue && arguments["expected"] == "0")
            guard expectsNone, !waits.isEmpty, let action = actionSteps.firstIndex(of: index) else {
                continue
            }
            let selector = SessionPlanCompiler.selectorSummary(arguments)
            warnings.append(warning(
                waits: waits,
                check: check(tool, number: index + 1, of: step, detail: selector),
                action: action,
                tool: tool,
                selector: selector
            ))
        }
        return warnings
    }

    /// Why the extension's `step`, number `number`, depends on `waits` before it, or `nil` when it does not.
    private static func reliance(
        on waits: [String],
        of step: FlowStep,
        at number: Int,
        filled: [String: String],
        declared: () throws -> FlowExtensionDescription.Step
    ) throws -> Reliance? {
        do {
            return try Reliance(of: step, filled: filled, declared: declared())
        } catch let unset as UnsetCount {
            throw UnknownCount(tool: step.tool, step: number, waits: waits, unset: unset)
        } catch {
            throw Undecided(tool: step.tool, step: number, waits: waits, underlying: error)
        }
    }

    /// Why an extension's step depends on a pause before it.
    private enum Reliance {
        /// It checks for exactly `count`, `0` included, so one more breaks it.
        case exactCount(argument: String, count: Int)
        case absence
        /// It is given an argument that its extension declares under `needs_settle_when`.
        case settling(argument: String)

        /// `nil` when nothing `declared` applies to `step`, whose arguments with the flow's variables filled
        /// in are `filled`. The declared check comes before `needs_settle_when`.
        ///
        /// - Throws: ``UnsetCount`` when the declared count could be a whole number once variables the flow
        ///   does not set have a value.
        init?(
            of step: FlowStep,
            filled: [String: String],
            declared: FlowExtensionDescription.Step
        ) throws(UnsetCount) {
            switch declared.check {
            case let .exactCount(argument):
                if let count = filled[argument].flatMap(Self.wholeNumber) {
                    self = .exactCount(argument: argument, count: count)
                    return
                }
                let unset = Self.unsetVariables(inCount: filled[argument] ?? "")
                guard unset.isEmpty else { throw UnsetCount(argument: argument, variables: unset) }
            case .absence:
                self = .absence
                return
            case nil:
                break
            }
            let given = declared.needsSettleWhen.first { name in
                step.extensionArguments?[name].map { $0 != .null && $0 != .bool(false) } ?? false
            }
            guard let given else { return nil }
            self = .settling(argument: given)
        }

        /// `text` as a count: ASCII digits only, so neither `-1` nor `+2` is one.
        private static func wholeNumber(_ text: String) -> Int? {
            isDigits(text) ? Int(text) : nil
        }

        private static func isDigits(_ text: String) -> Bool {
            text.allSatisfy { $0.isASCII && $0.isNumber }
        }

        /// The variables `text` still refers to, when only digits stand around them. With any other text it
        /// is no count, whatever they hold.
        private static func unsetVariables(inCount text: String) -> [String] {
            var names: [String] = []
            for segment in FlowVariableText.segments(in: text) {
                switch segment {
                case let .text(literal):
                    guard isDigits(literal) else { return [] }
                case let .reference(name):
                    if !names.contains(name) {
                        names.append(name)
                    }
                }
            }
            return names
        }

        /// What made it so.
        var detail: String? {
            switch self {
            case let .exactCount(argument, count): "\(argument)=\(count)"
            case .absence: nil
            case let .settling(argument): argument
            }
        }

        /// What the check loses without the pause.
        var effect: String {
            switch self {
            case let .exactCount(_, count):
                "whose check can pass as soon as the count is \(count), so it can miss one more that would come"
                    + " during the pause"
            case .absence:
                "whose check passes while nothing has happened yet, so it can miss what would happen during the pause"
            case let .settling(argument):
                "whose check can look before the app is done; its extension says that matters when \(argument) is"
                    + " given"
            }
        }

        var category: StudioPlanWarning.Category {
            switch self {
            case .exactCount: .exactCountWaitDropped
            case .absence, .settling: .waitBeforeAbsenceDropped
            }
        }
    }

    private static func duration(_ arguments: [String: String], repeats: Int?) -> String {
        let parts = arguments.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return (parts + [repeats.map { "repeat=\($0)" }].compactMap(\.self)).joined(separator: ", ")
    }

    /// The check a warning is about, as `tool at flow step n (detail, repeat=2)`. It names a `repeat`, since
    /// the one warning is about every run.
    private static func check(_ tool: String, number: Int, of step: FlowStep, detail: String?) -> String {
        let repeated = step.repeatCount.flatMap { $0 > 1 ? "repeat=\($0)" : nil }
        let details = [detail, repeated].compactMap(\.self)
        return "\(tool) at flow step \(number)"
            + (details.isEmpty ? "" : " (\(details.joined(separator: ", ")))")
    }

    private static func warning(
        waits: [String],
        check: String,
        action: Int,
        tool: String,
        selector: String?
    ) -> StudioPlanWarning {
        StudioPlanWarning(
            kind: .notApplicable,
            actionIndex: action,
            toolName: tool,
            reason: "\(named(waits)) before \(check)"
                + " \(waits.count == 1 ? "is" : "are") not in the generated test, whose check passes as soon as the"
                + " element is absent, so it misses one that would appear during the pause. Before the absence check,"
                + " assert something visible that shows the screen is done, or keep this check in the flow.",
            category: .waitBeforeAbsenceDropped,
            selector: selector
        )
    }

    private static func warning(
        waits: [String],
        check: String,
        action: Int,
        tool: String,
        reliance: Reliance
    ) -> StudioPlanWarning {
        StudioPlanWarning(
            kind: .notApplicable,
            actionIndex: action,
            toolName: tool,
            reason: "\(named(waits)) before \(check)"
                + " \(waits.count == 1 ? "is" : "are") not in the generated test, \(reliance.effect). Before the check,"
                + " assert something visible that shows the app is done, or keep this check in the flow.",
            category: reliance.category
        )
    }

    static func named(_ waits: [String]) -> String {
        (waits.count == 1 ? "the wait at flow step " : "the waits at flow steps ") + waits.joined(separator: ", ")
    }
}
