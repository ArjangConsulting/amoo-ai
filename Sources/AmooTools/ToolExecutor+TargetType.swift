import AmooCore
import Synchronization

/// The type of the element one tool call resolved its selector to, so the session records it beside
/// the step: a flow authored by id then still tells the code generator what the element is.
final class ResolvedTargetType: Sendable {
    @TaskLocal static var current: ResolvedTargetType?

    private let type = Mutex<ElementType?>(nil)
    private let identifier = Mutex<String?>(nil)
    private let toolkit = Mutex<String?>(nil)

    /// The last element type a lookup in this call resolved; a waiting lookup reads several times.
    var value: ElementType? {
        type.withLock { $0 }
    }

    /// The accessibility identifier (iOS) or test tag / resource id (Android) of the last element a
    /// lookup in this call resolved, `nil` when it had none.
    var elementID: String? {
        identifier.withLock { $0 }
    }

    /// The toolkit's own type of the last element a lookup in this call resolved, when the companion
    /// reports one (the exact `XCUIElement.ElementType` name on iOS).
    var toolkitType: String? {
        toolkit.withLock { $0 }
    }

    func record(_ element: ElementInfo?) {
        guard let element else { return }
        identifier.withLock { $0 = element.id.isEmpty ? nil : element.id }
        guard let resolved = element.type else { return }
        type.withLock { $0 = resolved }
        toolkit.withLock { $0 = element.toolkitType }
    }
}

extension DriverToolExecutor {
    /// Tools whose single selector names the element they act on or check. Others resolve several
    /// elements (a drag's source and target) or none, so their last lookup says nothing of a target.
    static let targetTypeRecordingTools: Set<String> = [
        "tap_element", "set_text", "fill_field", "scroll_to_element", "wait_for_element",
        "assert_visible", "assert_enabled", "assert_value", "assert_selected", "assert_checked",
        "assert_state_description", "assert_text"
    ]

    /// The type this call's target resolved to, for a tool that has one target.
    func recordedTargetType(toolName: String) -> String? {
        guard Self.targetTypeRecordingTools.contains(toolName) else { return nil }
        return ResolvedTargetType.current?.value?.rawValue
    }

    /// The toolkit's own type of this call's target, for a tool that has one target.
    func recordedTargetToolkitType(toolName: String) -> String? {
        guard Self.targetTypeRecordingTools.contains(toolName) else { return nil }
        return ResolvedTargetType.current?.toolkitType
    }
}
