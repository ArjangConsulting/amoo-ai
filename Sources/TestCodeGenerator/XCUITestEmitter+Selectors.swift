import StudioProtocol

/// How a plan operation's `id` / `label` / `contains_text` (and optional `parent_id`, `index` /
/// `first`) become an XCUITest element query.
///
/// The selector fields are constraints and all of them apply, the way the live resolver and both
/// companions apply them: `id = X AND label contains Y` matches only an element that has both. The
/// query is built in the same order the live resolver works in: ancestor scope first, then every
/// constraint, then `first` / `index` among the survivors.
extension XCUITestEmitter {
    static func query(
        _ operation: StudioToolOperation,
        context: StudioTestContext? = nil,
        idKey: String = "id",
        labelKey: String = "label",
        containsTextKey: String = "contains_text"
    ) throws -> String {
        let pick = try elementPick(operation)
        let id = operation.arguments[idKey]
        let label = operation.arguments[labelKey]
        let contains = operation.arguments[containsTextKey]
        guard id != nil || label != nil || contains != nil else {
            throw TestCodeGeneratorError.missingArgument(
                tool: operation.tool, argument: "id, label, or contains_text"
            )
        }
        let typed = typedQuery(operation, context: context, idKey: idKey)
        let scope = scopeQuery(operation, context: context, typed: typed)
        // A bare label the repository looks up through its own helper; the helper owns the match.
        var picksByIndex = false
        if case .index = pick {
            picksByIndex = true
        }
        if let label, id == nil, contains == nil, scope.isAny, !picksByIndex,
           let expression = context?.labelExpressions[label] {
            return expression
        }
        // A lone id keeps the subscript form: one XCUIElement that fails on duplicates, exactly as
        // the live resolver reports `ambiguous_selector`. Anything combined, scoped or picked is a
        // matching query that can be narrowed.
        if let id, label == nil, contains == nil, scope.isAny {
            let mapped = context?.selectorExpressions[id]
            if let pick {
                if mapped != nil, context?.idLookupTemplate != nil {
                    return try templatedLookup(id, pick: pick, operation: operation, context: context, typed: typed)
                }
                return "\(scope.expression).matching(identifier: \(mapped ?? literal(id)))\(pick.suffix)"
            }
            if mapped != nil {
                return lookupByID(id, context: context, scope: scope.expression, typed: typed)
            }
            return "\(scope.expression)[\(literal(id))]"
        }
        var query = scope.expression
        if let id {
            query += ".matching(identifier: \(context?.selectorExpressions[id] ?? literal(id)))"
        }
        if let label {
            query += ".matching(NSPredicate(format: \"label == %@\", \(literal(label))))"
        }
        if let contains {
            query += ".matching(NSPredicate(format: \"label CONTAINS %@\", \(literal(contains))))"
        }
        return query + narrowing(pick, hasID: id != nil)
    }

    // Named components make this tuple an internal rendering detail, never an API value.
    // swiftlint:disable large_tuple
    static func lookup(
        _ operation: StudioToolOperation,
        context: StudioTestContext?,
        localNames: inout LocalNameAllocator,
        lookups: inout [String: String],
        idKey: String = "id",
        labelKey: String = "label",
        checksSingleMatch: Bool = true,
        element given: String? = nil
    ) throws -> (element: String, variable: String, declaration: String) {
        let element = try given ?? query(operation, context: context, idKey: idKey, labelKey: labelKey)
        // Every use checks again: the screen may hold a duplicate it did not hold at the first use.
        // A given element resolves its own matches.
        func checked(_ variable: String) throws -> String {
            guard checksSingleMatch, given == nil else { return "" }
            let check = try singleMatchCheck(
                operation, variable: variable, context: context, idKey: idKey, labelKey: labelKey
            )
            return check.isEmpty ? "" : "\n\(check)"
        }
        if let variable = lookups[element] {
            return try (element, variable, checked(variable))
        }
        let mappedID = operation.arguments[idKey].flatMap { context?.selectorExpressions[$0] }
        // A mapped id is named from the repository's accessor, never from the recorded id it replaced.
        let naming = context?.elementNaming
        let named = namedAsTyped(operation, context: context, idKey: idKey)
        let base = mappedID.flatMap {
            mappedVariableName($0, for: named, element: element, labelKey: labelKey, naming: naming)
        }
            ?? elementVariableName(
                for: named,
                idKey: idKey,
                labelKey: labelKey,
                element: element,
                naming: naming
            )
        let variable = localNames.next(base)
        lookups[element] = variable
        // Every local the body declares is an element; `codeStyle.explicitTypes` says so in its type.
        let type = context?.codeStyle?.explicitTypes == true ? ": XCUIElement" : ""
        return try (element, variable, "\(indent)let \(variable)\(type) = \(element)" + checked(variable))
    }

    // swiftlint:enable large_tuple

    /// How a matching query becomes one element: the recorded pick, else the single match.
    ///
    /// An id never names text that only repeats its control's label, so with no pick the live
    /// resolver requires exactly one match, scoped or combined, and reports `ambiguous_selector`
    /// otherwise. `.element` is that query's single element and fails on duplicates, as the lone id
    /// subscript does. A label-only query keeps `.firstMatch`: the live resolver collapses a control
    /// and its own label text into the control, which comes first in tree order.
    private static func narrowing(_ pick: ElementPick?, hasID: Bool) -> String {
        if let pick {
            return pick.suffix
        }
        return hasID ? ".element" : ElementPick.first.suffix
    }

    /// The query the constraints run against: every element, or the descendants of `parent_id`; of
    /// the `typed` element type when there is one (`app.buttons`). `isAny` says it is unscoped.
    private static func scopeQuery(
        _ operation: StudioToolOperation,
        context: StudioTestContext?,
        typed: TypedQuery? = nil
    ) -> (expression: String, isAny: Bool) {
        let any = "app.descendants(matching: .any)"
        let within = typed.map { ".\($0.property)" } ?? ".descendants(matching: .any)"
        guard let parent = operation.arguments["parent_id"], !parent.isEmpty else {
            return (typed.map { "app.\($0.property)" } ?? any, true)
        }
        return ("\(lookupByID(parent, context: context, scope: any, typed: nil))\(within)", false)
    }

    /// A picked, mapped id behind the context's lookup template. The template has an unknown shape,
    /// but it names one element, and `firstMatch` is valid on any `XCUIElement`: `first` picks the
    /// first of its matches. An index cannot be taken from an element, so it stays refused.
    private static func templatedLookup(
        _ id: String,
        pick: ElementPick,
        operation: StudioToolOperation,
        context: StudioTestContext?,
        typed: TypedQuery?
    ) throws -> String {
        guard case .first = pick else {
            throw TestCodeGeneratorError.invalidArgument(
                tool: operation.tool, argument: "index", value: "not supported with idLookupTemplate"
            )
        }
        return "\(lookupByID(id, context: context, scope: "app", typed: typed)).firstMatch"
    }

    /// The single element with identifier `id`, through the context's lookup template when mapped. A
    /// template's `{{elementType}}` is the typed query's `XCUIElement.ElementType` (`.button`), else
    /// `.any`.
    private static func lookupByID(
        _ id: String,
        context: StudioTestContext?,
        scope: String,
        typed: TypedQuery?
    ) -> String {
        guard let mapped = context?.selectorExpressions[id] else { return "\(scope)[\(literal(id))]" }
        let template = context?.idLookupTemplate ?? "\(scope)[{{id}}]"
        return template.replacingOccurrences(of: "{{id}}", with: mapped)
            .replacingOccurrences(of: "{{elementType}}", with: ".\(typed?.elementType ?? "any")")
    }

    /// Which of several matching elements the recording chose with `index` / `first`.
    enum ElementPick {
        case first
        case index(Int)

        /// The 0-based position among the matches, for emitters that index a list of them.
        var position: Int {
            switch self {
            case .first: 0
            case let .index(index): index
            }
        }

        /// The query suffix that narrows a multi-match query to one element.
        var suffix: String {
            switch self {
            case .first: ".firstMatch"
            case let .index(index): ".element(boundBy: \(index))"
            }
        }
    }

    static func elementPick(_ operation: StudioToolOperation) throws -> ElementPick? {
        if let raw = operation.arguments["index"] {
            guard let index = Int(raw), index >= 0 else {
                throw TestCodeGeneratorError.invalidArgument(tool: operation.tool, argument: "index", value: raw)
            }
            return .index(index)
        }
        if operation.arguments["first"]?.lowercased() == "true" {
            return .first
        }
        return nil
    }
}
