import StudioProtocol

/// A name that already ends in a role word (`searchButton`, `emailField`, `titleLabel`) says what the
/// element is, so it takes no fallback suffix after it, and a context's `suffixes` respell that word
/// for its type (`emailField` → `emailTextField` when `textField` maps to `TextField`) without
/// doubling it. Mapped and unmapped names follow the same rule.
extension TestIdentifierNaming {
    /// Ending words → the element type whose suffix respells them.
    private static let roleWordTypes: [String: String] = [
        "button": "button", "link": "link",
        "field": "textField", "textfield": "textField",
        "text": "staticText", "label": "staticText",
        "switch": "switch", "toggle": "switch",
        "slider": "slider", "stepper": "stepper", "image": "image",
        "cell": "cell", "row": "cell"
    ]

    /// The type of the element `operation` acts on: the one the recording saw, else the one the
    /// operation implies (text goes into a text field, a secure one for a credential). Only the
    /// operation's own lookup gets it, so a wait on the same id before a fill keeps its own name.
    static func elementType(of operation: StudioToolOperation) -> String? {
        if let recorded = operation.arguments["element_type"] ?? operation.arguments["type"] {
            return recorded
        }
        switch operation.tool {
        case StudioTool.setText.rawValue, "fill_field":
            return operation.arguments["credential"] == nil ? "textField" : "secureTextField"
        default:
            return nil
        }
    }

    /// Whether the last camel-case word of `tokens` is a role: one of the default role words, or the
    /// last word of a suffix the context configures.
    static func endsInRole(_ tokens: [String], naming: StudioTestContext.ElementNaming?) -> Bool {
        guard let last = tokens.last.flatMap({ camelWords($0).last })?.lowercased() else { return false }
        if isElementRole(last) {
            return true
        }
        return naming?.suffixes.values.contains { camelWords($0).last?.lowercased() == last } ?? false
    }

    /// The role family a word or an element type belongs to: `field` for every text input, `label`
    /// for static text, `toggle` for a switch.
    private static let roleFamilies: [String: String] = [
        "button": "button", "link": "button",
        "field": "field", "textfield": "field", "securetextfield": "field", "searchfield": "field",
        "text": "label", "label": "label", "statictext": "label",
        "switch": "toggle", "toggle": "toggle",
        "slider": "slider", "stepper": "stepper", "image": "image",
        "cell": "cell", "row": "cell", "tab": "tab", "tabbar": "tab"
    ]

    /// Whether `tokens` already ends in a word for `type` (`searchField` for a secure text field), so
    /// the type's suffix would repeat it: the ending is respelled for the type instead.
    static func endsInRole(_ tokens: [String], ofType type: String) -> Bool {
        guard let last = tokens.last.flatMap({ camelWords($0).last })?.lowercased(),
              let family = roleFamilies[normalizedType(type)]
        else { return false }
        return roleFamilies[last] == family
    }

    /// The type a name's ending is respelled for: `typedEnding` when the name already ended in that
    /// type's word, else the element's own type when the context maps a suffix for it. The ending then
    /// came from that suffix, and its last word must not be read back as another type's:
    /// `SearchField` is a search field's suffix, not a `textField`'s `Field`.
    static func respellType(
        typedEnding: String?,
        elementType: String?,
        naming: StudioTestContext.ElementNaming?
    ) -> String? {
        if let typedEnding {
            return typedEnding
        }
        guard let elementType,
              naming?.suffixes.keys.contains(where: { normalizedType($0) == normalizedType(elementType) }) == true
        else { return nil }
        return elementType
    }

    /// `tokens` with an ending role word respelled as the context's suffix for `type` (by default the
    /// type that word names), unless the name already ends with that suffix.
    static func respellingEndingRole(
        _ tokens: [String],
        naming: StudioTestContext.ElementNaming?,
        as explicitType: String? = nil
    ) -> [String] {
        guard let naming, let lastToken = tokens.last else { return tokens }
        var lastWords = camelWords(lastToken)
        guard let ending = lastWords.last,
              let type = explicitType ?? roleWordTypes[ending.lowercased()],
              let suffix = naming.suffixes.first(where: { normalizedType($0.key) == normalizedType(type) })?.value
        else { return tokens }
        let suffixWords = camelWords(suffix).map { $0.lowercased() }
        let nameWords = (tokens.dropLast().flatMap(camelWords) + lastWords).map { $0.lowercased() }
        guard !suffixWords.isEmpty, !nameWords.suffix(suffixWords.count).elementsEqual(suffixWords) else {
            return tokens
        }
        lastWords.removeLast()
        let respelled = lastWords + camelWords(suffix).map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return tokens.dropLast() + [respelled.joined()]
    }

    /// `searchTextField` → `search`, `Text`, `Field`; a run of capitals stays one word (`URLField` →
    /// `URL`, `Field`).
    static func camelWords(_ token: String) -> [String] {
        var words: [String] = []
        var current = ""
        let characters = Array(token)
        for (index, character) in characters.enumerated() {
            let startsWord = character.isUppercase && !current.isEmpty
                && (current.last?.isUppercase == false
                    || (index + 1 < characters.count && characters[index + 1].isLowercase))
            if startsWord {
                words.append(current)
                current = ""
            }
            current.append(character)
        }
        if !current.isEmpty {
            words.append(current)
        }
        return words
    }

    private static func normalizedType(_ type: String) -> String {
        type.lowercased().filter(\.isLetter)
    }
}
