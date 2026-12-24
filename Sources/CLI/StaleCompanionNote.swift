import AmooCore
import AmooTools
import StudioProtocol

/// What a failed step says when the companion that served it was started older than its sources: the
/// failure may come from something the sources already fix. `env up` warns once at the start, which a
/// failure many steps later no longer shows.
///
/// Nil when that companion was current, or when its age is not known (it was not started through
/// `amoo companion start`, which `amoo env up` uses too).
func staleCompanionNote(
    platform: Platform,
    port: Int,
    registry: CompanionRegistry = CompanionRegistry()
) -> String? {
    let name = platform.rawValue
    guard registry.registration(platform: name, port: port)?.staleBuild == true else { return nil }
    return "The running \(name) companion is older than its sources, so this failure may come from something they"
        + " already fix. Run `amoo companion build --platform \(name)`, then restart the companion"
        + " (`amoo env down` and `amoo env up` for a runtime) and try again."
}

extension ToolResult {
    /// A failure of `tool` with `note` as a warning. A passing result is returned unchanged, and so is
    /// a failure the companion had no part in: a refused argument, a WebView tool (it talks to the
    /// debug bridge) or a flow extension's step.
    func notingStaleCompanion(_ note: String?, tool: String) -> ToolResult {
        guard isError, let note, !tool.hasPrefix("webview_"), FlowExtensionTool(toolName: tool) == nil,
              structuredContent?.objectValue?["code"] != .string("invalid_argument")
        else { return self }
        return DriverToolExecutor.notingDriverNotes(self, [note])
    }
}
