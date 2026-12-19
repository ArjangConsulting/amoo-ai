import AmooCore

/// What one tool call established about the app: it passed, it failed, or the tool could not tell.
///
/// `unknown` is not a softer failure. It means nothing was asserted, so a caller must neither retry it
/// into a pass nor report it as an app defect. The command line maps the three to exit codes 0, 1 and 4.
public enum ToolVerdict: String, Sendable, Equatable, Codable, CaseIterable {
    case pass
    case fail
    case unknown
}

/// Values of a result's `failure_class` field.
public enum ToolFailureClass {
    /// The failed check was a setup or environment check (`precondition=true`), so the app itself was
    /// never judged.
    public static let precondition = "precondition"
}

public extension ToolResult {
    /// A result for a tool that could not tell whether its condition held. It is an error, so every
    /// consumer that only reads `isError` stops on it, and it carries `verdict: "unknown"` so one that
    /// reads ``verdict`` can tell it apart from a failure.
    static func unknown(_ content: String, structuredContent fields: [String: Value] = [:]) -> Self {
        var fields = fields
        fields["verdict"] = .string(ToolVerdict.unknown.rawValue)
        return Self(content: content, isError: true, structuredContent: .object(fields))
    }

    /// `unknown` when the result's structured `verdict` says the tool could not tell; otherwise `fail`
    /// for an error and `pass` for anything else. Other `verdict` values some tools report (`pass`,
    /// `fail`, `notAssessed`) leave the call's own error state in charge.
    var verdict: ToolVerdict {
        if structuredContent?.objectValue?["verdict"] == .string(ToolVerdict.unknown.rawValue) {
            return .unknown
        }
        return isError ? .fail : .pass
    }

    /// The result's `failure_class`: ``ToolFailureClass/precondition`` for a failed setup check, `nil`
    /// for an ordinary failure or a pass.
    var failureClass: String? {
        guard isError else { return nil }
        return structuredContent?.objectValue?["failure_class"]?.stringValue
    }

    /// What decided a failed or unknown result, for a run's `verdict_reason`: its `failure_kind`, else
    /// its error `code`. `nil` for a pass or a result that names neither.
    var verdictReason: String? {
        guard isError, let fields = structuredContent?.objectValue else { return nil }
        return fields["failure_kind"]?.stringValue ?? fields["code"]?.stringValue
    }
}
