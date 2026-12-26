import AmooCore

extension DriverToolExecutor {
    /// One warning for each launch argument that looks like a flag and its value written with a space.
    /// Only commas and repeated `--arg` separate arguments, so the app receives such text as one
    /// argument and ignores it, which reads as a fault in the app. It is a warning and not an error
    /// because a value may contain spaces.
    static func launchArgumentWarnings(_ arguments: [String]) -> [String] {
        arguments.compactMap { argument in
            let words = argument.split(whereSeparator: \.isWhitespace)
            guard words.count > 1, let flag = words.first, flag.hasPrefix("-"), !flag.contains("=") else {
                return nil
            }
            return "The launch argument \"\(argument)\" was passed as one argument: a space does not separate"
                + " arguments. To pass several, separate them with commas in launch_args or repeat --arg."
        }
    }

    static func addingLaunchArgumentWarnings(to result: ToolResult, arguments: [String]) -> ToolResult {
        let warnings = launchArgumentWarnings(arguments)
        guard !warnings.isEmpty else { return result }
        var result = result
        var fields = result.structuredContent?.objectValue ?? [:]
        fields["warnings"] = .array((fields["warnings"]?.arrayValue ?? []) + warnings.map(Value.string))
        result.structuredContent = .object(fields)
        result.content += warnings.map { "\n⚠️ \($0)" }.joined()
        return result
    }
}
