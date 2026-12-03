/// The first line of an optional step's failure. Its outcome does not matter to the check, so a
/// multi-line message (an adb stack trace) stays in `report.json` instead of the run's output.
func optionalFailureLine(_ message: String, reported: Bool) -> String {
    let lines = message.split(whereSeparator: \.isNewline)
    guard let first = lines.first, lines.count > 1 else { return message }
    let more = lines.count - 1
    return reported
        ? "\(first) (\(more) more line(s) in report.json)"
        : "\(first) (\(more) more line(s); --output-dir keeps them in report.json)"
}
