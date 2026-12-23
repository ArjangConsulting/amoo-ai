import StudioProtocol

/// Local names for elements whose id is mapped through a context's `selectorExpressions`.
///
/// The mapped expression is the repository's own name for the element, so the variable comes from
/// it rather than from the recorded id: the accessor's last member, then each argument's value
/// (a pattern's captures render as string literals there), then any label or text the query also
/// matches on, then a type suffix.
/// `AppID.shopCatalogItemCard("featured.1440")` looked up with `app.element(id:)` names
/// `shopCatalogItemCardFeatured1440View`; `AppID.Shop.itemCard(section: "featured", id: "1440")`
/// names `itemCardFeatured1440View`, since argument labels never reach the name.
extension TestIdentifierNaming {
    /// The local name for a mapped `expression`, or `nil` when the expression does not start with
    /// an accessor (`Type.member` or `Type.member(arguments)`), so the caller names it another way.
    ///
    /// `label` is the label or text the query also matches on, so the same mapped id narrowed to
    /// "Play" and to "Pause" names two elements, not one numbered twice.
    ///
    /// The suffix comes from `elementType` (the recorded type) when it names a role, else from a
    /// role-named namespace (`AppID.Tab.tasks` → `tasksTab`), else from `queriedElementType` (the type
    /// the lookup itself queries, such as `buttons`), else `View`; a member already ending in a role
    /// word (`searchButton`) takes none of the last three.
    static func mappedElementVariableBase(
        expression: String,
        label: String? = nil,
        elementType: String?,
        queriedElementType: String?,
        naming: StudioTestContext.ElementNaming? = nil
    ) -> String? {
        guard let accessor = accessorCall(expression) else { return nil }
        // A combined SwiftUI label arrives comma-joined; only its first clause names the element.
        let labelWords = textWords(from: label?.split(separator: ",").first.map(String.init))
        let tokens = words(from: accessor.member) + accessor.arguments.flatMap(argumentWords) + labelWords
        // A type whose word the member already ends in respells that word rather than repeating it.
        let typedEnding = elementType.flatMap { endsInRole(tokens, ofType: $0) ? $0 : nil }
        let explicit = (typedEnding == nil ? elementType.flatMap { roleWord(forElementType: $0, naming: naming) } : nil)
            ?? accessor.namespaces.last(where: isElementRole).map { roleWord(from: $0) }
        // A member already ending in a role word takes no fallback after it (`searchButton`).
        guard let role = explicit ?? (endsInRole(tokens, naming: naming) ? nil
            : queriedElementType.flatMap { roleWord(forElementType: $0, naming: naming) }
            ?? naming?.fallbackSuffix ?? "view")
        else {
            return camelCase(
                respellingEndingRole(tokens, naming: naming, as: typedEnding).joined(separator: " "),
                fallback: "element"
            )
        }
        // `saveButton` is one word here, so compare camel-case words: `saveButton` takes no second
        // `Button`, while `preview` still takes `View`.
        let spelled = pascalCase(tokens.joined(separator: " "))
        let suffix = spelled.hasSuffix(pascalCase(role)) ? [] : [role]
        let respellAs = respellType(typedEnding: typedEnding, elementType: elementType, naming: naming)
        return camelCase(
            respellingEndingRole(tokens + suffix, naming: naming, as: respellAs).joined(separator: " "),
            fallback: "element"
        )
    }

    /// The element type a lookup expression queries: `buttons` in `app.buttons[…]`, `button` in
    /// `descendants(matching: .button)`. `nil` for `.any` or a lookup with no typed query, such as a
    /// repository's own `element(id:)` helper.
    static func queriedElementType(in lookup: String) -> String? {
        let tokens = lookup.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }).map(String.init)
        var found: String?
        for (index, token) in tokens.enumerated() {
            if let singular = elementQueries[token] {
                found = singular
            } else if index > 0, tokens[index - 1] == "matching" {
                found = token == "any" ? nil : token
            }
        }
        return found
    }

    /// XCUIElementTypeQueryProvider collections → the element type each queries.
    private static let elementQueries: [String: String] = [
        "buttons": "button", "staticTexts": "staticText", "textFields": "textField",
        "secureTextFields": "secureTextField", "searchFields": "searchField", "cells": "cell",
        "switches": "switch", "toggles": "toggle", "images": "image", "links": "link",
        "sliders": "slider", "steppers": "stepper", "tabBars": "tabBar", "scrollViews": "scrollView"
    ]

    /// The members before the last, the last member before the call, and the call's top-level
    /// arguments, as written.
    private static func accessorCall(_ expression: String) -> Accessor? {
        let trimmed = Substring(expression).drop(while: \.isWhitespace)
        let open = trimmed.firstIndex(of: "(")
        let path = open.map { trimmed[..<$0] } ?? trimmed
        let members = path.split(separator: ".", omittingEmptySubsequences: false).map { member in
            member.filter { $0 != "`" && !$0.isWhitespace }
        }
        // A leading `.` is an implicit member (`.itemCard("x")`); every other member is an identifier.
        guard let member = members.last, members.dropFirst().allSatisfy(isIdentifier),
              members.first.map({ $0.isEmpty || isIdentifier($0) }) ?? false
        else { return nil }
        let namespaces = Array(members.dropLast())
        guard let open else { return Accessor(namespaces: namespaces, member: member, arguments: []) }
        let arguments = topLevelArguments(trimmed[trimmed.index(after: open)...])
        return Accessor(namespaces: namespaces, member: member, arguments: arguments)
    }

    private static func isIdentifier(_ text: String) -> Bool {
        guard let first = text.first, first.isLetter || first == "_" else { return false }
        return text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// A mapped expression read as an accessor: `AppID.Shop.itemCard(section: "a", id: "b")` has
    /// namespaces `AppID`, `Home`, member `itemCard` and two arguments.
    private struct Accessor {
        let namespaces: [String]
        let member: String
        let arguments: [String]
    }

    /// The comma-separated arguments up to the call's closing parenthesis, skipping commas nested in
    /// brackets or string literals.
    private static func topLevelArguments(_ text: Substring) -> [String] {
        var arguments = [String]()
        var current = ""
        var depth = 0
        var inString = false
        var escaped = false
        for character in text {
            if inString {
                current.append(character)
                // An unescaped quote closes the literal; a backslash escapes the next character.
                inString = escaped || character != "\""
                escaped = !escaped && character == "\\"
                continue
            }
            switch character {
            case "\"":
                inString = true
            case "(", "[":
                depth += 1
            case ")", "]":
                if depth == 0 {
                    arguments.append(current)
                    return arguments.filter { !$0.allSatisfy(\.isWhitespace) }
                }
                depth -= 1
            case "," where depth == 0:
                arguments.append(current)
                current = ""
                continue
            default:
                break
            }
            current.append(character)
        }
        arguments.append(current)
        return arguments.filter { !$0.allSatisfy(\.isWhitespace) }
    }

    /// One argument's naming words, without its label: a string literal's contents, otherwise the
    /// last member of the expression (`.featured` and `Section.featured` both give `featured`).
    private static func argumentWords(_ argument: String) -> [String] {
        var value = Substring(argument).drop(while: \.isWhitespace)
        if let colon = value.firstIndex(of: ":"), !value[..<colon].contains("\""),
           isIdentifier(value[..<colon].filter { !$0.isWhitespace }) {
            value = value[value.index(after: colon)...].drop(while: \.isWhitespace)
        }
        let text = String(value).trimmingSuffixWhitespace()
        if text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") {
            let contents = text.dropFirst().dropLast()
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
            return words(from: contents)
        }
        return words(from: text.split(separator: ".").last.map(String.init))
    }
}

extension XCUITestEmitter {
    /// The local name for an element whose id the context maps to `mapped`, looked up by `element`.
    static func mappedVariableName(
        _ mapped: String,
        for operation: StudioToolOperation,
        element: String,
        labelKey: String = "label",
        naming: StudioTestContext.ElementNaming? = nil
    ) -> String? {
        let arguments = operation.arguments
        return TestIdentifierNaming.mappedElementVariableBase(
            expression: mapped,
            label: arguments["name_hint"] ?? arguments[labelKey] ?? arguments["contains_text"],
            elementType: TestIdentifierNaming.elementType(of: operation),
            queriedElementType: TestIdentifierNaming.queriedElementType(
                in: element.replacingOccurrences(of: mapped, with: "")
            ),
            naming: naming
        )
    }
}

private extension String {
    func trimmingSuffixWhitespace() -> String {
        var result = self
        while let last = result.last, last.isWhitespace {
            result.removeLast()
        }
        return result
    }
}
