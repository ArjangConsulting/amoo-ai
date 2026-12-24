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
    /// A failure of `tool` with `note` as a warning. Returned unchanged are a pass, a result that could not
    /// tell, and a failure the companion had no part in: a call that was never sent (a refused argument
    /// included), a WebView tool (it talks to the debug bridge) or a flow extension's step.
    func notingStaleCompanion(_ note: String?, tool: String) -> ToolResult {
        let fields = structuredContent?.objectValue
        guard verdict == .fail, let note, !tool.hasPrefix("webview_"), FlowExtensionTool(toolName: tool) == nil,
              fields?["code"] != .string("invalid_argument"),
              fields?["dispatch_status"] != .string("not_dispatched")
        else { return self }
        return DriverToolExecutor.notingDriverNotes(self, [note])
    }
}

/// One flow step's executor, which knows whether the step got as far as calling it: one that failed on its
/// own (an undefined `${name}`, a screenshot without a directory) says nothing of the companion.
actor FlowStepExecutor: ToolExecutor {
    private let executor: any ToolExecutor
    private(set) var wasCalled = false

    init(_ executor: any ToolExecutor) {
        self.executor = executor
    }

    func execute(toolName: String, arguments: [String: String]) async -> ToolResult {
        wasCalled = true
        return await executor.execute(toolName: toolName, arguments: arguments)
    }
}
