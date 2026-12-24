import AmooCore
import AmooLogging
import Foundation

/// `assert_selected_count`: exactly `expected` of the elements matching a selector or scope are selected.
///
/// Like an assertion in a hand-written UI test, it waits for what it counts before counting: the
/// elements it ranges over must be present within `timeout_ms`, or the assertion fails saying the
/// scope never appeared. A count of zero is therefore never read off a screen that has not loaded.
/// The count is of the elements the device reports; nothing is merged, de-duplicated or filtered, so
/// pick a selector or a `parent_id` that names the selectable items themselves. A candidate that
/// reports no selected state is an error, never an unselected element.
extension DriverToolExecutor {
    /// Floor on the first query, so a tiny `timeout_ms` still asks the device once and can report
    /// what it saw instead of expiring before it looked.
    private static let selectedCountFirstQueryBudget: Swift.Duration = .seconds(2)

    /// Most selected elements listed in a result; the count is always exact.
    static let selectedCountListLimit = 12

    private static let selectedCountLogger = AmooLogger.forType(DriverToolExecutor.self)

    /// What the last completed query concluded.
    private enum CountObservation {
        /// The query has not completed, for example because the deadline passed first.
        case none
        /// The scope held no element to count.
        case noCandidates
        case counted(Tally)
    }

    /// What one pass over the candidates found.
    private struct Tally {
        var candidates: Int
        var selected: [ElementInfo]
        var decidedBy: [String]
    }

    private enum TallyOutcome {
        case counted(Tally)
        /// A candidate reported no selected state.
        case unreported(ElementInfo)
    }

    /// What the call asserts, for its results.
    private struct Check {
        var expected: Int
        var constraints: String
        var timeoutMS: Int
    }

    /// Reads every candidate's selected state; stops at the first one that reports none.
    private static func tally(_ candidates: [ElementInfo], platform: Platform?) -> TallyOutcome {
        var selected: [ElementInfo] = []
        var decidedBy: Set<String> = []
        for candidate in candidates {
            guard let state = observedSelection(of: candidate, platform: platform) else {
                return .unreported(candidate)
            }
            decidedBy.insert(state.decidedBy)
            if state.isSelected {
                selected.append(candidate)
            }
        }
        return .counted(Tally(candidates: candidates.count, selected: selected, decidedBy: decidedBy.sorted()))
    }

    /// Parses `expected`, a non-negative integer. Anything else is rejected rather than guessed at.
    static func parseExpectedSelectedCount(_ raw: String?) throws -> Int {
        guard let raw, let count = Int(raw.trimmingCharacters(in: .whitespaces)), count >= 0 else {
            throw ToolExecutionError(
                code: "invalid_argument",
                message: "expected must be a non-negative integer, got '\(raw ?? "")'."
            )
        }
        return count
    }

    func executeAssertSelectedCount(
        arguments: [String: String],
        driver: any PlatformDriver
    ) async throws -> ToolResult {
        let selector = try Self.selectedCountSelector(arguments)
        guard selector.id != nil || selector.label != nil || selector.containsText != nil
            || selector.parentSelector != nil else {
            return .error("A selector is required: id, label, contains_text or parent_id")
        }
        let expected = try Self.parseExpectedSelectedCount(arguments["expected"])
        let timeoutMS = arguments["timeout_ms"].flatMap(Int.init) ?? 5000
        let deadline = ContinuousClock.now + .milliseconds(max(1, timeoutMS))
        let appID = queryScopeAppID(arguments: arguments, driver: driver)
        let check = Check(expected: expected, constraints: Self.describeConstraints(selector), timeoutMS: timeoutMS)
        let platform = await knownPlatform(driver: driver, arguments: arguments)
        let logger = Self.selectedCountLogger
        logger.info("assert_selected_count started", context: "expected=\(expected) timeout_ms=\(timeoutMS)")

        var observation = CountObservation.none
        var firstQuery = true
        repeat {
            if Task.isCancelled {
                return ToolExecutionError(code: "cancelled", message: "Operation cancelled.").result
            }
            let readDeadline = firstQuery
                ? max(deadline, ContinuousClock.now + Self.selectedCountFirstQueryBudget)
                : deadline
            firstQuery = false
            do {
                let candidates = try await OperationDeadline.read(until: readDeadline) {
                    try await self.findScopedElements(selector, driver: driver, appID: appID)
                }
                guard !candidates.isEmpty else {
                    observation = .noCandidates
                    try? await Task.sleep(until: min(deadline, .now + .milliseconds(200)), clock: .continuous)
                    continue
                }
                let tally: Tally
                switch Self.tally(candidates, platform: platform) {
                case let .counted(counted): tally = counted
                case let .unreported(candidate):
                    return Self.selectedCountStateUnsupported(candidate, check: check)
                }
                observation = .counted(tally)
                if tally.selected.count == expected {
                    logger.info("assert_selected_count passed", context: "observed=\(tally.selected.count)")
                    return Self.selectedCountResult(passed: true, observation: observation, check: check)
                }
            } catch is OperationDeadline.DeadlineExceeded {
                break
            }
            try? await Task.sleep(until: min(deadline, .now + .milliseconds(200)), clock: .continuous)
        } while ContinuousClock.now < deadline

        let parentMissing: Bool = if case .noCandidates = observation {
            await (try? scopeParentExists(selector, driver: driver, appID: appID)) == false
        } else {
            false
        }
        logger.info("assert_selected_count failed", context: "expected=\(expected) timeout_ms=\(timeoutMS)")
        return Self.selectedCountResult(
            passed: false, observation: observation, check: check, parentMissing: parentMissing
        )
    }

    /// The candidates' selector; `parent_id` alone is a valid one, which `preferredSelector` is not.
    private static func selectedCountSelector(_ arguments: [String: String]) throws -> ElementSelector {
        func value(_ key: String) -> String? {
            arguments[key].flatMap { $0.isEmpty ? nil : $0 }
        }
        let parent = value("parent_id").map { ParentSelector.selector(ElementSelector(id: $0)) }
        return ElementSelector(
            id: value("id"),
            label: value("label"),
            containsText: value("contains_text"),
            parentSelector: parent
        )
    }

    private static func selectedCountStateUnsupported(_ candidate: ElementInfo, check: Check) -> ToolResult {
        ToolExecutionError(
            code: "selected_state_unsupported",
            message: "assert_selected_count is unsupported here: the device did not report a selected state"
                + " for [\(candidate.id)] \(candidate.label) (selector: \(check.constraints)). An element with"
                + " no reported state is never counted as unselected; narrow the selector to elements that"
                + " report one.",
            extra: ["selector": .string(check.constraints), "expected": .int(check.expected)]
        ).result
    }

    private static func selectedCountResult(
        passed: Bool,
        observation: CountObservation,
        check: Check,
        parentMissing: Bool = false
    ) -> ToolResult {
        var fields: [String: Value] = [
            "passed": .bool(passed),
            "expected": .int(check.expected),
            "selector": .string(check.constraints),
            "timeout_ms": .int(check.timeoutMS)
        ]
        var detail = ""
        switch observation {
        case .none:
            fields["observed"] = .string("no_observation")
            fields["resolution_failed"] = .bool(true)
            fields["failure_kind"] = .failureKind(.observationFailed)
            detail = "the device could not be queried before the deadline, so nothing was counted"
        case .noCandidates:
            fields["observed"] = .string("no_candidates")
            fields["resolution_failed"] = .bool(true)
            fields["failure_kind"] = .failureKind(.selectorMiss)
            fields["scope_status"] = .string(parentMissing ? "parent_not_found" : "no_candidates")
            detail = parentMissing
                ? "the parent named by parent_id never appeared, so there was nothing to count"
                : "no element matched the selector, so there was nothing to count (the scope must be present)"
        case let .counted(tally):
            fields["observed_count"] = .int(tally.selected.count)
            fields["candidates"] = .int(tally.candidates)
            fields["decided_by"] = .array(tally.decidedBy.map { .string($0) })
            fields["selected"] = .array(tally.selected.prefix(selectedCountListLimit).map {
                .object(["id": .string($0.id), "label": .string($0.label)])
            })
            fields["selected_truncated"] = .bool(tally.selected.count > selectedCountListLimit)
            if !passed {
                fields["failure_kind"] = .failureKind(.assertionMismatch)
                detail = "observed \(tally.selected.count) selected of \(tally.candidates) candidates"
            }
        }
        if passed {
            return .success(
                "\(check.expected) of the matching elements are selected (selector: \(check.constraints))",
                structuredContent: .object(fields)
            )
        }
        return ToolResult(
            content: "assert_selected_count failed after \(check.timeoutMS)ms: expected \(check.expected)"
                + " selected; \(detail). Selector: \(check.constraints).",
            isError: true,
            structuredContent: .object(fields)
        )
    }
}
