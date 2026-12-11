import AmooCore
import AmooTools

/// One step's result, as `report.json` records it.
struct FlowStepRecord: Encodable, Equatable {
    var number: Int
    var name: String
    var tool: String
    /// 1-based, for a step with `repeat`.
    var repetition: Int?
    /// `passed`, `failed` or `optional_failed`.
    var status: String
    var elapsedMilliseconds: Int
    /// Wall-clock start and end, Unix seconds with fractions, so a step lines up with records kept
    /// elsewhere: a mock server's request history, backend logs.
    var startedAt: Double?
    var endedAt: Double?
    var message: String
    /// The tool's structured result: for a failed assertion, its `failure_kind` and last observed state.
    var result: Value?
    /// For a failed step: the screen as it was when the step failed.
    var failureScreenshot: String?
    /// With `--screenshots actions`: the screen the step started from.
    var beforeScreenshot: String?
    /// The called flow the step came from (`sign-in`, or `checkout/sign-in` when nested).
    var group: String?
    /// The type of the element the step resolved its selector to (`button`, `textField`, …), for a
    /// step that acts on or checks one element.
    var elementType: String?
    /// The toolkit's own type of that element (the exact `XCUIElement.ElementType` name on iOS), when
    /// the companion reports one.
    var toolkitType: String?
    /// The step's selector as the flow writes it (`id`, `label`, …, `${name}` references unresolved),
    /// so `generate plan --types-from` can tell this report belongs to the flow it compiles.
    var selector: [String: String]?

    enum CodingKeys: String, CodingKey {
        case number, name, tool, repetition, status, message, result, group
        case failureScreenshot = "failure_screenshot"
        case beforeScreenshot = "before_screenshot"
        case elapsedMilliseconds = "elapsed_ms"
        case elementType = "element_type"
        case toolkitType = "toolkit_type"
        case selector
        case startedAt = "started_at"
        case endedAt = "ended_at"
    }
}

extension FlowStepRecord {
    /// A step's record, taking its message, structured result and target type from `outcome`, and its
    /// called-flow group and written selector from `step`.
    init(
        number: Int,
        name: String,
        tool: String,
        repetition: Int?,
        status: String,
        elapsedMilliseconds: Int,
        startedAt: Double?,
        endedAt: Double?,
        outcome: ToolResult,
        failureScreenshot: String?,
        beforeScreenshot: String?,
        step: TestFlow.Step
    ) {
        self.init(
            number: number,
            name: name,
            tool: tool,
            repetition: repetition,
            status: status,
            elapsedMilliseconds: elapsedMilliseconds,
            startedAt: startedAt,
            endedAt: endedAt,
            message: outcome.content,
            result: outcome.structuredContent,
            failureScreenshot: failureScreenshot,
            beforeScreenshot: beforeScreenshot,
            group: step.group,
            elementType: outcome.targetElementType,
            toolkitType: outcome.targetToolkitType,
            selector: flowStepSelector(step)
        )
    }
}

/// The argument keys that choose a step's element.
let flowSelectorKeys = ["id", "label", "contains_text", "parent_id", "element_id", "element_label", "index", "first"]

/// `step`'s selector arguments as written, or `nil` when it has none.
func flowStepSelector(_ step: TestFlow.Step) -> [String: String]? {
    let selector = step.arguments.filter { flowSelectorKeys.contains($0.key) }
    return selector.isEmpty ? nil : selector
}
