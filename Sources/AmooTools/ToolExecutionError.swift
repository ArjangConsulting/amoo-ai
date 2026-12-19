import AmooCore

/// Stable machine-readable failure, without embedding device content or user input.
struct ToolExecutionError: Error {
    let code: String
    let message: String
    /// Extra structured fields merged into the result alongside `code`/`message`/`retryable`.
    var extra: [String: Value] = [:]
    /// `unknown` when the tool could not tell rather than found a mismatch; written as `verdict`.
    var verdict: ToolVerdict = .fail

    /// This error, marked as raised before anything reached the device unless it already says otherwise.
    var notDispatched: Self {
        var marked = self
        if marked.extra["dispatch_status"] == nil {
            marked.extra["dispatch_status"] = .string("not_dispatched")
        }
        return marked
    }

    var result: ToolResult {
        var object: [String: Value] = [
            "code": .string(code), "message": .string(message), "retryable": .bool(false)
        ]
        for (key, value) in extra {
            object[key] = value
        }
        if verdict == .unknown {
            object["verdict"] = .string(ToolVerdict.unknown.rawValue)
        }
        return ToolResult(content: message, isError: true, structuredContent: .object(object))
    }
}

extension DriverToolExecutor {
    /// Mutations and single-element assertions require an unambiguous selector.
    ///
    /// The naive "matched N elements" message pushed callers straight to raw coordinate taps —
    /// the exact fragile path the driving skill tells them to avoid — because it gave them
    /// nothing to disambiguate with. `find_elements` already resolved id/type/frame for every
    /// candidate to get here, so surface it: a real id lets the caller retry precisely, and a
    /// frame lets it tap a specific, already-computed point instead of eyeballing a screenshot.
    ///
    /// A control and the static text inside it that only repeats its label (an iOS button
    /// "Explain" and its own "Explain" text) are one thing on screen, so they resolve to the
    /// control. Generated XCUITest agrees: a label match takes `.firstMatch`, where the control comes
    /// before its own text in tree order, and its `requireSingleMatch` check drops the same text.
    func uniqueElement(_ elements: [ElementInfo]) throws -> ElementInfo? {
        if elements.count > 1 {
            let controls = Self.removingNoise(elements)
            if controls.count == 1 {
                return controls[0]
            }
        }
        guard elements.count <= 1 else {
            let candidates = Array(elements.prefix(8))
            let summary = candidates.map { element -> String in
                var parts = [element.id.isEmpty ? "id=(none)" : "id=\(element.id)"]
                if let type = element.type {
                    parts.append("type=\(type.rawValue)")
                }
                if let point = element.hitPoint ?? element.frame?.centre {
                    parts.append("at=(\(geometryNumber(point.x)),\(geometryNumber(point.y)))")
                }
                return "[" + parts.joined(separator: " ") + "]"
            }.joined(separator: ", ")
            throw ToolExecutionError(
                code: "ambiguous_selector",
                message: "Selector matched \(elements.count) elements: \(summary). Retry with the"
                    + " id of the one you want, scope with parent_id, or pick one of the matches with"
                    + " index (0-based) or first=true. If none has an id, tap its"
                    + " listed point directly rather than guessing coordinates from a screenshot.",
                extra: [
                    "candidates": .array(candidates.map { elementFields($0) }),
                    "candidate_total": .int(elements.count),
                    "candidates_truncated": .bool(elements.count > candidates.count)
                ]
            )
        }
        return elements.first
    }
}
