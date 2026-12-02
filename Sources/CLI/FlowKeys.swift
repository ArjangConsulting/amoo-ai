import AmooTools

/// Any key of a JSON object, for listing the keys a flow file holds.
private struct AnyFlowKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        stringValue = String(intValue)
        self.intValue = intValue
    }
}

/// Fails on a key a flow or step does not have. An unknown key was ignored before, so a misspelled or
/// camelCase one (`terminateAppAtEnd`) silently did nothing. The error names the snake_case key when
/// that is what was meant.
func rejectUnknownFlowKeys<Keys: CodingKey & CaseIterable>(
    in decoder: any Decoder,
    known _: Keys.Type,
    of part: String
) throws {
    let container = try decoder.container(keyedBy: AnyFlowKey.self)
    let known = Set(Keys.allCases.map(\.stringValue))
    guard let unknown = container.allKeys.map(\.stringValue).sorted().first(where: { !known.contains($0) }) else {
        return
    }
    throw DecodingError.dataCorrupted(.init(
        codingPath: decoder.codingPath + [AnyFlowKey(stringValue: unknown)],
        debugDescription: unknownFlowKeyMessage(unknown, known: known, of: part)
    ))
}

/// Why `key` is not a key of a flow or a step, naming the snake_case key when that is what was meant.
func unknownFlowKeyMessage(_ key: String, known: Set<String>, of part: String) -> String {
    let snake = SnakeCase.converting(key)
    let hint = snake != key && known.contains(snake)
        ? " Did you mean \(snake)? Flow keys are snake_case."
        : " Accepted: \(known.sorted().joined(separator: ", "))."
    return "Unknown \(part) key '\(key)'.\(hint)"
}
