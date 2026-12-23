// swiftlint:disable multiline_arguments
import AmooCore

extension DriverToolExecutor {
    // swiftlint:disable:next function_body_length cyclomatic_complexity
    func executeStateAssertion(
        tool: String, arguments: [String: String], driver: any PlatformDriver
    ) async throws -> ToolResult {
        guard let selector = try Self.preferredSelector(arguments: arguments, includeDescription: true) else {
            throw ToolExecutionError(code: "invalid_argument", message: "An element selector is required")
        }
        let checked = tool == "assert_checked"
        let expected: Value
        if checked {
            expected = try .bool(Self.parseExpectedSelection(arguments["expected"]))
        } else {
            guard (arguments["expected"] != nil) != (arguments["contains"] != nil) else {
                throw ToolExecutionError(
                    code: "invalid_argument",
                    message: "Provide exactly one of expected or contains"
                )
            }
            expected = .string(arguments["expected"] ?? arguments["contains"] ?? "")
        }
        let started = ContinuousClock.now
        let deadline = started + .milliseconds(max(1, arguments["timeout_ms"].flatMap(Int.init) ?? 5000))
        let pick = try ElementPick.parse(arguments)
        let appID = queryScopeAppID(arguments: arguments, driver: driver)
        var fields: [String: Value] = [
            "passed": .bool(false), "property": .string(checked ? "checked" : "state_description"),
            "expected": expected, "observed": .null,
            "selector": .string(Self.describeConstraints(selector)), "dispatch_status": .string("not_applicable")
        ]
        let capabilities = await driver.inspectionCapabilities()
        fields["provider"] = .string(capabilities.provider)
        if capabilities.assertions[tool] == "unsupported" {
            fields["failure_kind"] = .failureKind(.unsupportedProperty)
            fields["code"] = .string("state_property_unsupported")
            return ToolResult(
                content: "\(tool) unsupported by provider \(capabilities.provider). Required coverage remains blocked.",
                isError: true, structuredContent: .object(fields)
            )
        }
        let platform = checked ? await knownPlatform(driver: driver, arguments: arguments) : nil
        repeat {
            try Task.checkCancellation()
            do {
                let match = try await OperationDeadline.read(until: deadline) {
                    try await self.resolveElement(
                        selector: selector, driver: driver, appID: appID, pick: pick, missingIsNil: true
                    )
                }
                fields["last_observation_status"] = .string(match == nil ? "no_match" : "query_completed")
                if let match {
                    fields["element_id"] = .string(match.id)
                    if checked, Self.checkedReportsSelection(match, platform: platform) {
                        return Self.checkedFromSelection(match, fields: fields)
                    }
                    let actual: Value? = if checked {
                        match.semantics?.isCheckable == true
                            ? match.semantics?.isChecked.map(Value.bool) : nil
                    } else {
                        match.semantics?.stateDescription.map(Value.string)
                    }
                    guard let actual else {
                        fields["failure_kind"] = .failureKind(.unsupportedProperty)
                        fields["code"] = .string("state_property_unsupported")
                        return ToolResult(
                            content: "\(tool) unsupported: provider did not report the applicable native property.",
                            isError: true, structuredContent: .object(fields)
                        )
                    }
                    fields["observed"] = actual
                    let matches = if let substring = arguments["contains"], !checked {
                        actual.stringValue?.contains(substring) == true
                    } else {
                        actual == expected
                    }
                    if matches {
                        fields["passed"] = .bool(true)
                        return .success("Native state assertion matched.", structuredContent: .object(fields))
                    }
                }
            } catch let error as ToolExecutionError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                fields["failure_kind"] = .failureKind(.observationFailed)
                fields["observation_error"] = .string(String(describing: error))
                fields["companion_health"] = .string("unconfirmed")
                break
            }
            try? await Task.sleep(until: min(deadline, .now + .milliseconds(100)), clock: .continuous)
        } while ContinuousClock.now < deadline
        let elapsed = started.duration(to: .now).components
        fields["elapsed_ms"] = .int(Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000))
        fields["failure_kind"] = fields["failure_kind"]
            ?? .failureKind(fields["observed"] == .null ? .selectorMiss : .assertionMismatch)
        fields["device_health"] = .string("unconfirmed")
        let observed = fields["observed"].flatMap { $0 == .null ? nil : Self.plain($0) } ?? "no matching element"
        let target = fields["selector"].flatMap(Self.plain) ?? "the element"
        let property = fields["property"].flatMap(Self.plain) ?? "state"
        let wanted = fields["expected"].flatMap(Self.plain) ?? "?"
        return ToolResult(
            content: "Native state assertion did not match \(target): expected \(property) \(wanted),"
                + " last observed \(observed).",
            isError: true, structuredContent: .object(fields)
        )
    }
}

extension DriverToolExecutor {
    /// `assert_checked` on a Compose selectable reported as checked: the generated `isOn()` and
    /// `isToggleable()` checks fail on it, since it has no toggleable state, so this one fails as well.
    static func checkedFromSelection(_ match: ElementInfo, fields: [String: Value]) -> ToolResult {
        var fields = fields
        let state = match.semantics?.stateDescription ?? ""
        fields["observed"] = match.semantics?.isChecked.map(Value.bool) ?? .null
        fields["failure_kind"] = .failureKind(.checkedReportsSelection)
        fields["code"] = .string("checked_reports_selection")
        fields["state_description"] = .string(state)
        return ToolResult(
            content: "assert_checked cannot pass on [\(match.id)]: its checked flag reports selection (state"
                + " description \"\(state)\"), not a toggle, so the generated isOn() check fails"
                + " on it. Assert it with assert_selected.",
            isError: true, structuredContent: .object(fields)
        )
    }

    /// A scalar `Value` as plain text for a one-line message.
    static func plain(_ value: Value) -> String? {
        switch value {
        case let .string(text): "\"\(text)\""
        case let .bool(flag): String(flag)
        case let .int(number): String(number)
        case let .double(number): String(number)
        default: nil
        }
    }
}

// swiftlint:enable multiline_arguments
