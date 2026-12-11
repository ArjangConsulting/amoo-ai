import Foundation

/// Element types a flow run recorded, read from its `report.json` for `generate plan --from-flow
/// --types-from`: the flow stays the source of the plan and lends only each step's resolved type.
///
/// Steps are matched by the report's `number`, amoo's flat step number after `call` expansion. A
/// numbered step whose tool or written selector differs from the flow's refuses the report, naming
/// the first such step, so a run of an older version of the flow cannot attach the wrong types. It
/// reads the layout `amoo flow` writes from 5d7d05f (`element_type`) and the following commit
/// (`selector`), under `format_version` 1.
enum FlowRecordedTypes {
    struct Refusal: Error, Equatable {
        var message: String
    }

    /// What a run recorded of one step's element: amoo's type, and the toolkit's own when reported.
    struct Recorded: Equatable {
        var elementType: String?
        var toolkitType: String?
    }

    private struct Report: Decodable {
        var steps: [Step]
    }

    private struct Step: Decodable {
        var number: Int
        var tool: String
        var elementType: String?
        var toolkitType: String?
        var selector: [String: String]?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: FlowReportStepKey.self)
            number = try container.decode(Int.self, forKey: .number)
            tool = try container.decode(String.self, forKey: .tool)
            elementType = try container.decodeIfPresent(String.self, forKey: .elementType)
            toolkitType = try container.decodeIfPresent(String.self, forKey: .toolkitType)
            selector = try container.decodeIfPresent([String: String].self, forKey: .selector)
        }
    }

    /// For each flow step index (0-based) the run recorded a type for, that type.
    static func load(_ url: URL, for flow: TestFlow) throws -> [Int: Recorded] {
        let report: Report
        do {
            report = try JSONDecoder().decode(Report.self, from: Data(contentsOf: url))
        } catch {
            throw Refusal(message: "Could not read \(url.path) as an amoo flow report.json: \(error)")
        }
        return try types(in: report.steps, for: flow, path: url.path)
    }

    private static func types(in steps: [Step], for flow: TestFlow, path: String) throws -> [Int: Recorded] {
        let flowHasSelectors = flow.steps.contains { flowStepSelector($0) != nil }
        if flowHasSelectors, !steps.contains(where: { $0.selector != nil }) {
            throw Refusal(
                message: "\(path) records no step selectors, so it cannot be matched to the flow."
                    + " Run the flow again with this amoo to record them."
            )
        }
        var types: [Int: Recorded] = [:]
        for step in steps {
            let index = step.number - 1
            guard flow.steps.indices.contains(index) else {
                throw Refusal(
                    message: "Step \(step.number) of \(path) is not in the flow, which has"
                        + " \(flow.steps.count) step(s). The report comes from another version of the flow."
                )
            }
            let written = flow.steps[index]
            guard written.tool == step.tool, flowStepSelector(written) == step.selector else {
                throw Refusal(
                    message: "Step \(step.number) of \(path) ran \(describe(step.tool, step.selector)),"
                        + " but the flow's step \(step.number) is \(describe(written.tool, flowStepSelector(written)))."
                        + " The report comes from another version of the flow."
                )
            }
            let recorded = Recorded(
                elementType: step.elementType.flatMap { $0.isEmpty ? nil : $0 },
                toolkitType: step.toolkitType.flatMap { $0.isEmpty ? nil : $0 }
            )
            if recorded.elementType != nil || recorded.toolkitType != nil {
                types[index] = recorded
            }
        }
        return types
    }

    private static func describe(_ tool: String, _ selector: [String: String]?) -> String {
        let keys = (selector ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return keys.isEmpty ? tool : "\(tool) (\(keys.joined(separator: ", ")))"
    }
}

private enum FlowReportStepKey: String, CodingKey {
    case number, tool, selector
    case elementType = "element_type"
    case toolkitType = "toolkit_type"
}
