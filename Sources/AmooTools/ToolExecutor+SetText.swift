import AmooCore
import AmooLogging
import Foundation

private let logger = AmooLogger.forType(TextInputResolution.self)

/// Logging category for resolving the field `set_text` / `fill_field` writes to.
private enum TextInputResolution {}

/// `set_text` / `fill_field`: resolving the one text input, writing to it and confirming the value.
extension DriverToolExecutor {
    /// How long one read of the written value may take once begun, past the polling window.
    static let writtenValueReadAllowance: Swift.Duration = .seconds(8)

    /// How long the field is looked for when the call sets no `timeout_ms`.
    static let fieldLookupMilliseconds = 5000

    func executeSetText(
        selector: ElementSelector,
        value: String,
        driver: any PlatformDriver,
        appID: String? = nil,
        pick: ElementPick? = nil,
        timeoutMS: Int? = nil
    ) async throws -> ToolResult {
        let matched: ElementInfo
        let siblings: [ElementInfo]
        var look = TextInputLook()
        do {
            (matched, siblings) = try await beforeGesture {
                try await resolvedTextInput(
                    selector: selector, driver: driver, appID: appID, pick: pick, timeoutMS: timeoutMS, look: &look
                )
            }
        } catch let refusal as ToolExecutionError where refusal.code != "deadline_exceeded" {
            // Returned, not thrown, so a dialog in front can still be answered and the call retried.
            return Self.addingStages(refusal.notDispatched.result, look.stages(until: .now))
        }
        let resolved = ContinuousClock.now
        let credential = CredentialDispatch.fieldClass
        if credential == .secret, !matched.isSecureTextEntry {
            return ToolExecutionError(
                code: "credential_field_not_secure",
                message: "set_text refused: a secret credential only fills a secure text field, and "
                    + "[\(matched.id)] \(matched.label) is not one. Target the password field instead.",
                extra: ["dispatch_status": .string("not_dispatched")]
            ).result
        }
        let stableSelector = Self.writeSelector(for: matched, siblings: siblings, parent: selector.parentSelector)
        let before = matched.value ?? ""
        try await writeText(
            value,
            into: matched,
            before: before,
            selector: stableSelector,
            siblings: siblings,
            driver: driver,
            appID: appID
        )
        // A shared id cannot name the field again, so verification re-resolves the one text input.
        let reread = ElementSelector(
            id: matched.id.isEmpty ? nil : matched.id,
            label: stableSelector.label,
            parentSelector: selector.parentSelector
        )

        let written = ContinuousClock.now
        let mode = try await verifyWrittenText(
            value, in: matched, before: before, reread: reread, driver: driver, appID: appID
        )
        var stages = look.stages(until: resolved)
        stages["write"] = resolved.duration(to: written)
        stages["verify"] = written.duration(to: .now)
        if mode == "cancelled" {
            return ToolExecutionError(code: "cancelled", message: "Operation cancelled.").result
        }
        return Self.addingStages(Self.setTextResult(mode: mode, matched: matched, value: value), stages)
    }

    /// The result of a write confirmed as `mode`. A credential's length is never reported.
    private static func setTextResult(mode: String, matched: ElementInfo, value: String) -> ToolResult {
        let credential = CredentialDispatch.fieldClass
        let filled = credential == nil ? "\(value.count) char(s)" : "a credential"
        var structured: [String: Value] = [
            "verified": .bool(mode == "exact"),
            "verification_mode": .string(mode),
            "element_id": .string(matched.id),
            "element_label": .string(matched.label)
        ]
        if credential == nil {
            structured["value_length"] = .int(value.count)
        }
        return ToolResult(
            content: mode == "unverified"
                ? "set_text failed: field did not expose the requested value."
                : "Filled field [\(matched.id)] \(matched.label) with \(filled) (\(mode)).",
            isError: mode == "unverified",
            structuredContent: .object(structured)
        )
    }

    // Polls for up to `window` (three seconds) until the field shows `value` (`exact`), or a secure field
    // shows a changed masked value (`masked_change`); `unverified` otherwise, `cancelled` when cancelled.
    // A read begun inside the window may finish past it, up to `writtenValueReadAllowance`: on a busy
    // simulator one read of a password field after typing took about five seconds, and cutting it at
    // the window turned text that was typed into `deadline_exceeded`.
    // swiftlint:disable:next function_parameter_count
    func verifyWrittenText(
        _ value: String,
        in matched: ElementInfo,
        before: String,
        reread: ElementSelector,
        driver: any PlatformDriver,
        appID: String?,
        window: Swift.Duration = .seconds(3)
    ) async throws -> String {
        let deadline = ContinuousClock.now.advanced(by: window)
        var mode = "unverified"
        repeat {
            if Task.isCancelled {
                return "cancelled"
            }
            try Task.checkCancellation()
            let updated: ElementInfo?
            do {
                let readDeadline = max(deadline, ContinuousClock.now + Self.writtenValueReadAllowance)
                updated = try await OperationDeadline.read(until: readDeadline) {
                    try await self.resolveTextInput(selector: reread, driver: driver, appID: appID, pick: nil).0
                }
            } catch where Self.isTransientCapture(error) && ContinuousClock.now < deadline {
                logger.debug("Retrying the written-value read after a transient capture", context: "feature=set_text")
                _ = await Self.pauseAfterTransientCapture(error, deadline: deadline)
                continue
            }
            if updated?.value == value {
                mode = "exact"
                break
            }
            if matched.isSecureTextEntry, let observed = updated?.value,
               !observed.isEmpty, observed != before, !value.isEmpty {
                mode = "masked_change"
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return mode
    }

    // Writes `value` into `matched`. When the device cannot tell the field apart from elements sharing its
    // identifier (its label is empty or shared too), it focuses the field at its own position, clears it
    // and types, as a tap with an index followed by type_text would.
    // swiftlint:disable:next function_parameter_count
    func writeText(
        _ value: String,
        into matched: ElementInfo,
        before: String,
        selector: ElementSelector,
        siblings: [ElementInfo],
        driver: any PlatformDriver,
        appID: String?
    ) async throws {
        let others = siblings.filter { $0 != matched && !matched.id.isEmpty && $0.id == matched.id }
        let ambiguous = !others.isEmpty && (selector.label == nil || others.contains { $0.label == matched.label })
        guard ambiguous, let point = matched.hitPoint ?? matched.frame?.centre else {
            try await driver.setText(selector, text: value, appID: appID)
            return
        }
        try await driver.tap(at: point)
        if !before.isEmpty {
            try await driver.clearText(characterCount: before.count)
        }
        try await driver.typeText(value)
    }

    /// The selector the device-side write uses for `matched`. When its id is shared (a SwiftUI search
    /// bar's magnifier carries the field's identifier), the field's own label narrows it to the input.
    nonisolated static func writeSelector(
        for matched: ElementInfo,
        siblings: [ElementInfo],
        parent: ParentSelector?
    ) -> ElementSelector {
        guard !matched.id.isEmpty else { return ElementSelector(label: matched.label, parentSelector: parent) }
        let sharedID = siblings.contains { $0.id == matched.id && $0 != matched }
        return ElementSelector(
            id: matched.id,
            label: sharedID && !matched.label.isEmpty ? matched.label : nil,
            parentSelector: parent
        )
    }

    // swiftlint:disable function_parameter_count
    /// The visible, enabled text input `set_text` / `fill_field` writes to, and every element the
    /// selector matched, or the error that refuses the write. Every step only reads.
    ///
    /// A read that failed because of the moment it ran (Android's "Accessibility hierarchy changed
    /// during capture", or a capture past the companion's walk limit on either platform) is retried
    /// until the call's deadline (`timeout_ms`, else 5 seconds), as `tap_element` does. A field that is
    /// not there, hidden or disabled yet is polled for until the same deadline: right after a launch the
    /// first look can come before the first frame. `look` collects where the time went.
    func resolvedTextInput(
        selector: ElementSelector,
        driver: any PlatformDriver,
        appID: String?,
        pick: ElementPick?,
        timeoutMS: Int?,
        look: inout TextInputLook
    ) async throws -> (ElementInfo, [ElementInfo]) {
        // swiftlint:enable function_parameter_count
        let deadline = ContinuousClock.now + .milliseconds(max(1, timeoutMS ?? Self.fieldLookupMilliseconds))
        var attempt = 0
        while true {
            try Task.checkCancellation()
            attempt += 1
            let attemptStarted = ContinuousClock.now
            let read: (ElementInfo?, [ElementInfo])
            do {
                // Without timeout_ms a single slow read is not cut off: only the device's own RPC bound applies.
                read = try await timeoutMS == nil
                    ? resolveTextInput(selector: selector, driver: driver, appID: appID, pick: pick)
                    : OperationDeadline.read(until: firstReadDeadline(deadline)) {
                        try await self.resolveTextInput(selector: selector, driver: driver, appID: appID, pick: pick)
                    }
                noteReadCompleted()
            } catch where Self.isTransientCapture(error) && ContinuousClock.now < deadline {
                logger.debug("Retrying text field resolution after a transient capture", context: "attempt=\(attempt)")
                _ = await Self.pauseAfterTransientCapture(error, deadline: deadline)
                look.captureRetry += attemptStarted.duration(to: .now)
                try Task.checkCancellation()
                // No read can complete past the deadline, so the race is what to report.
                guard ContinuousClock.now < deadline else {
                    logger.error(
                        "Text field resolution kept racing a changing tree until its deadline",
                        error: error,
                        context: "feature=set_text action=resolve attempts=\(attempt)"
                    )
                    throw error
                }
                continue
            }
            if let matched = read.0, matched.isVisible, matched.isEnabled {
                // The input chosen, which the session and the flow report record as the step's target.
                ResolvedTargetType.current?.record(matched)
                return (matched, read.1)
            }
            guard ContinuousClock.now + .milliseconds(200) < deadline else {
                logger.info(
                    "No visible, enabled field within the lookup budget",
                    context: "feature=set_text action=resolve attempts=\(attempt) matched=\(read.0 != nil)"
                )
                throw Self.textInputRefusal(read.0)
            }
            try await Task.sleep(for: .milliseconds(200))
            look.fieldWait += attemptStarted.duration(to: .now)
        }
    }

    /// Why no write was sent: nothing matched, or the match was hidden or disabled.
    private static func textInputRefusal(_ matched: ElementInfo?) -> ToolExecutionError {
        guard matched != nil else {
            return ToolExecutionError(
                code: "element_not_found",
                message: "set_text failed: no text field matched the selector",
                extra: ["dispatch_status": .string("not_dispatched"), "failure_kind": .failureKind(.selectorMiss)]
            )
        }
        return ToolExecutionError(
            code: "element_not_actionable",
            message: "set_text failed: matched field is not visible and enabled",
            extra: ["dispatch_status": .string("not_dispatched")]
        )
    }

    /// The element `set_text` / `fill_field` writes to, and every element the selector matched. When a
    /// selector matches several elements of which exactly one is a text input, the input is the target
    /// without needing `index`: a SwiftUI search bar's magnifier image inherits the field's identifier.
    func resolveTextInput(
        selector: ElementSelector,
        driver: any PlatformDriver,
        appID: String?,
        pick: ElementPick?
    ) async throws -> (ElementInfo?, [ElementInfo]) {
        guard selector.description == nil else {
            return try await (resolveElement(selector: selector, driver: driver, appID: appID, pick: pick), [])
        }
        let all = try await validateGeometry(findScopedElements(selector, driver: driver, appID: appID))
        let inputs = all.filter { $0.type == .textField }
        let candidates = pick == nil && all.count > 1 && inputs.count == 1 ? inputs : all
        return try (pickElement(candidates, pick: pick), all)
    }
}

/// Where `set_text` / `fill_field`'s look for its field spent its time, for `stage_ms`.
struct TextInputLook {
    let started = ContinuousClock.now
    /// Reads that found no visible, enabled field yet, and the pauses after them.
    var fieldWait = Swift.Duration.zero
    /// Reads that raced a changing tree, and the pauses after them.
    var captureRetry = Swift.Duration.zero

    /// `resolve` (the whole look), `field_wait` and `capture_retry`, the two parts of it that a field
    /// still appearing or a tree still changing cost.
    func stages(until end: ContinuousClock.Instant) -> [String: Swift.Duration] {
        ["resolve": started.duration(to: end), "field_wait": fieldWait, "capture_retry": captureRetry]
    }
}
