import AmooCore

public extension DriverToolExecutor {
    /// `result` with each note the driver added during the call (``DriverNotes``) as a warning:
    /// appended to `warnings` and shown after the message, as every other call warning is.
    /// `notes` defaults to the notes collected so far in the current call.
    static func notingDriverNotes(
        _ result: ToolResult,
        _ notes: [String] = DriverNotes.current?.all ?? []
    ) -> ToolResult {
        guard !notes.isEmpty else { return result }
        var noted = result
        var fields = noted.structuredContent?.objectValue ?? [:]
        let warnings = fields["warnings"]?.arrayValue ?? []
        let fresh = notes.filter { note in !warnings.contains(.string(note)) }
        guard !fresh.isEmpty else { return result }
        fields["warnings"] = .array(warnings + fresh.map(Value.string))
        noted.structuredContent = .object(fields)
        noted.content += fresh.map { "\n⚠️ \($0)" }.joined()
        return noted
    }
}
