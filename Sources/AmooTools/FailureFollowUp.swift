/// Whether a failed call spends time after its own work answering a system dialog and explaining
/// the failure.
public enum FailureFollowUp {
    /// Set around a call whose failure nothing acts on, such as an optional flow step. A failure then
    /// returns as soon as the call's own work ends: no system dialog is looked for to answer and run
    /// again, and no reads explain it (`available_controls`, a dialog in front, device health). The
    /// result says so in `failure_follow_up: "skipped"`.
    @TaskLocal public static var skipped = false
}
