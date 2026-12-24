/// Wraps generated statements that run past a line limit, the way ktlint (`ktlint_official`) and a
/// strict SwiftLint configuration expect, as the last step over a finished source file.
///
/// Only a line that holds a whole statement is wrapped: its brackets balance and it is not a comment
/// or a declaration header. In order, a long statement breaks after its assignment's `=`, inside its
/// trailing lambda, before each `.` (or Kotlin `?.`) of a call chain, and finally between its outermost call's
/// arguments, one per line with the closing parenthesis on its own line (Kotlin adds a trailing
/// comma); a Swift array or dictionary literal breaks between its entries the same way, without the
/// trailing comma unless `trailingCommas` asks for it. Each part that still does not fit is wrapped the same way. A
/// line none of these shorten is
/// left as it is. Earlier passes read statements line by line, so they must all run before this one.
enum StatementWrapping {
    enum Language {
        case kotlin
        case swift
    }

    /// `source` with each over-long statement line wrapped to fit `limit`. `trailingCommas` ends the
    /// last entry of a wrapped Swift array or dictionary literal with a comma; Kotlin always has them.
    static func wrapping(
        _ source: String,
        limit: Int,
        language: Language,
        trailingCommas: Bool = false
    ) -> String {
        var inRawString = false
        return source.components(separatedBy: "\n").map { line -> String in
            let quotes = line.components(separatedBy: "\"\"\"").count - 1
            defer {
                if quotes % 2 == 1 {
                    inRawString.toggle()
                }
            }
            guard !inRawString, quotes == 0, line.count > limit else { return line }
            let indent = String(line.prefix { $0 == " " })
            let wrapper = Wrapper(limit: limit, language: language, trailingCommas: trailingCommas)
            if isStatement(line) {
                return wrapper.wrap(String(line.dropFirst(indent.count)), indent: indent).joined(separator: "\n")
            }
            // A call opening a trailing block, `launchApp(extras = …) {`, wraps its call the same way.
            guard line.hasSuffix(" {"), isStatement(String(line.dropLast(2))), !opensControlFlow(line) else {
                return line
            }
            var lines = wrapper.wrap(String(line.dropFirst(indent.count).dropLast(2)), indent: indent)
            lines[lines.count - 1] += " {"
            return lines.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    private static func opensControlFlow(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return ["if ", "if(", "for ", "for(", "while ", "when ", "else", "try", "catch", "guard ", "switch ", "do "]
            .contains(where: trimmed.hasPrefix)
    }

    private static func isStatement(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let skipped = ["//", "/*", "*", "import ", "package ", "@"]
        guard !skipped.contains(where: trimmed.hasPrefix) else { return false }
        let declarations = ["fun ", "func ", "class ", "private fun ", "private func ", "override "]
        guard !declarations.contains(where: trimmed.contains) else { return false }
        return SourceScanner.isBalanced(trimmed)
    }
}

private struct Wrapper {
    let limit: Int
    let language: StatementWrapping.Language
    let trailingCommas: Bool

    func wrap(_ statement: String, indent: String) -> [String] {
        guard indent.count + statement.count > limit else { return [indent + statement] }
        let inner = indent + "    "
        // Kotlin starts a multi-line value on the line after its `=`; Swift keeps it on the `=` line
        // and wraps the value, breaking after the `=` only when nothing else fits.
        if language == .kotlin, let (head, value) = assignment(statement) {
            return [indent + head] + wrap(value, indent: inner)
        }
        if language == .swift, let guarded = wrappedGuard(statement, indent: indent) {
            return guarded
        }
        // A Swift argument that ends in a closure carries the comma of the call it belongs to.
        let comma = language == .swift && statement.hasSuffix("},") ? "," : ""
        if let (head, body) = trailingLambda(String(statement.dropLast(comma.count))) {
            return opening(head, indent: indent) + wrap(body, indent: inner) + [indent + "}" + comma]
        }
        // `a and b or c`: each operand on its own line, the operator ending the line before the next,
        // as ktlint's `binary-expression-wrapping` asks and Kotlin's grammar needs for an infix call.
        if let operands = infixOperands(statement) {
            return wrap(operands[0], indent: indent) + operands.dropFirst().flatMap { wrap($0, indent: inner) }
        }
        // `(a or b)` followed by at most an operator or a comma: the group's contents between its own
        // lines, with nothing added inside the parentheses.
        if let (contents, suffix) = group(statement) {
            return [indent + "("] + wrap(contents, indent: inner) + [indent + ")" + suffix]
        }
        let links = chain(statement)
        if links.count > 1 {
            var lines = wrap(links[0], indent: indent)
            for link in links.dropFirst() {
                var wrapped = wrap(link, indent: inner)
                // A link after a lambda or (in Kotlin) an argument list that closed on its own line
                // joins that line: `}.isSuccess`, `).assertIsDisplayed()`.
                let closers = language == .kotlin ? ["}", ")"] : ["}"]
                if let last = lines.last, closers.contains(last.trimmingCharacters(in: .whitespaces)),
                   lines.count > 1 {
                    lines[lines.count - 1] = last + wrapped.removeFirst().trimmingCharacters(in: .whitespaces)
                }
                lines += wrapped
            }
            return lines
        }
        if let call = call(statement), !call.arguments.isEmpty {
            let last = call.arguments.count - 1
            let lines = call.arguments.enumerated().flatMap { index, argument in
                let comma = index < last || language == .kotlin ? "," : ""
                return wrap(argument + comma, indent: inner)
            }
            return [indent + call.head + "("] + lines + [indent + ")" + call.tail]
        }
        return wrappedCollection(statement, indent: indent)
            ?? wrappedSwiftAssignment(statement, indent: indent)
            ?? [indent + statement]
    }

    /// The call before a trailing closure with the closure's brace, the call wrapped too when the two do
    /// not fit on a Swift line.
    private func opening(_ head: String, indent: String) -> [String] {
        guard language == .swift else { return [indent + head + " {"] }
        // Two characters short of the limit, for the ` {` that follows.
        let narrower = Self(limit: limit - 2, language: language, trailingCommas: trailingCommas)
        var lines = narrower.wrap(head, indent: indent)
        lines[lines.count - 1] += " {"
        return lines
    }

    /// `guard condition else { return }` with the condition wrapped as a statement of its own when the line
    /// that opens the block does not fit either; nil for anything else.
    private func wrappedGuard(_ statement: String, indent: String) -> [String]? {
        guard statement.hasPrefix("guard "), let (head, body) = trailingLambda(statement),
              head.hasSuffix(" else") else {
            return nil
        }
        // Two more characters: the ` {` after it.
        guard indent.count + head.count + 2 > limit else { return nil }
        var lines = wrap(String(head.dropLast(" else".count)), indent: indent)
        guard lines.count > 1 else { return nil }
        lines[lines.count - 1] += " else {"
        return lines + wrap(body, indent: indent + "    ") + [indent + "}"]
    }

    /// A Swift assignment broken after its `=`, the value wrapped below it; nil for anything else.
    private func wrappedSwiftAssignment(_ statement: String, indent: String) -> [String]? {
        guard language == .swift, let (head, value) = assignment(statement) else { return nil }
        return [indent + head] + wrap(value, indent: indent + "    ")
    }

    /// `label: [a, b]` with one entry per line and the closing bracket on its own line, the last entry
    /// without the trailing comma SwiftLint's default `trailing_comma` rejects, or with the one its
    /// `mandatory_comma` asks for under `trailingCommas`; nil for anything else.
    private func wrappedCollection(_ statement: String, indent: String) -> [String]? {
        guard let literal = collection(statement) else { return nil }
        let inner = indent + "    "
        let last = literal.arguments.count - 1
        let lines = literal.arguments.enumerated().flatMap { index, element in
            wrap(element + (index < last || trailingCommas ? "," : ""), indent: inner)
        }
        return [indent + literal.head + "["] + lines + [indent + "]" + literal.tail]
    }

    /// A Swift array or dictionary literal, alone, as a labelled argument or as an assigned or appended value, and
    /// followed by at most a comma: the text before its `[`, its elements, and what follows its `]`.
    private func collection(_ statement: String) -> CallParts? {
        guard language == .swift,
              let open = SourceScanner.topLevel(statement).first(where: { "([{".contains($0.1) }),
              open.1 == "[",
              let close = SourceScanner.matchingClose(in: statement, from: open.0)
        else { return nil }
        let head = String(statement[..<open.0])
        let tail = String(statement[statement.index(after: close)...])
        // Nothing, an argument label, an assignment or `+=` to a property, or a new constant or variable.
        let heads = "^([A-Za-z_][A-Za-z0-9_]*: |[A-Za-z_][A-Za-z0-9_.]* \\+?= "
            + "|(let|var) [A-Za-z_][A-Za-z0-9_]*(: [^=]+)? = )?$"
        guard head.range(of: heads, options: .regularExpression) != nil,
              tail.isEmpty || tail == ","
        else { return nil }
        let inside = String(statement[statement.index(after: open.0) ..< close])
        // `names: [String],` in a wrapped declaration is a parameter and its type, not a literal.
        guard !(head.hasSuffix(": ") && SwiftTypeSpelling.matches(inside)) else { return nil }
        var elements: [String] = []
        var start = inside.startIndex
        for (index, character) in SourceScanner.topLevel(inside) where character == "," {
            elements.append(inside[start ..< index].trimmingCharacters(in: .whitespaces))
            start = inside.index(after: index)
        }
        elements.append(inside[start...].trimmingCharacters(in: .whitespaces))
        elements = elements.filter { !$0.isEmpty }
        guard elements.count > 1 || elements.first.map({ $0 != ":" }) == true else { return nil }
        return CallParts(head: head, arguments: elements, tail: tail)
    }

    /// `val x =` / `let x: T =` / `name =` and the value assigned, for a statement that assigns at top
    /// level or a named argument.
    private func assignment(_ statement: String) -> (String, String)? {
        let starts = ["val ", "var ", "let ", "_ = "]
        // A named argument, `extras = mapOf(…)`, wraps after its `=` as an assignment does.
        let named = statement.range(of: #"^[A-Za-z_][A-Za-z0-9_]* = "#, options: .regularExpression) != nil
        guard starts.contains(where: statement.hasPrefix) || named,
              let equals = SourceScanner.topLevel(statement).first(where: { index, character in
                  character == "=" && SourceScanner.isAssignment(statement, at: index)
              })?.0
        else { return nil }
        let head = String(statement[...equals])
        let value = statement[statement.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, !head.contains("(") else { return nil }
        return (head, value)
    }

    /// The call before a statement's final top-level `{ … }` and the lambda's body.
    private func trailingLambda(_ statement: String) -> (String, String)? {
        guard statement.hasSuffix("}"),
              let open = SourceScanner.topLevel(statement).last(where: { $0.1 == "{" })?.0
        else { return nil }
        let head = statement[..<open].trimmingCharacters(in: .whitespaces)
        let body = statement[statement.index(after: open) ..< statement.index(before: statement.endIndex)]
            .trimmingCharacters(in: .whitespaces)
        guard !head.isEmpty, !body.isEmpty, !body.contains("->"), !body.contains(" in ") else { return nil }
        return (head, body)
    }

    /// The links of a call chain, split before each top-level `.` (not one inside a number), the
    /// receiver's included, as ktlint's `chain-method-continuation` lays a multiline chain out. A
    /// receiver made only of properties is one link. Kotlin's `?.` is one token and starts its link whole;
    /// Swift's `?` belongs to the receiver and stays on its line.
    private func chain(_ statement: String) -> [String] {
        var links: [String] = []
        var start = statement.startIndex
        var previous: Character = " "
        for (index, character) in SourceScanner.topLevel(statement, includingClosers: true) {
            defer { previous = character }
            guard character == ".", index > statement.startIndex, !previous.isNumber,
                  ![" ", "(", ","].contains(previous)
            else { continue }
            let link = language == .kotlin && previous == "?" ? statement.index(before: index) : index
            links.append(String(statement[start ..< link]))
            start = link
        }
        links.append(String(statement[start...]))
        // A receiver of plain properties (`context.applicationInfo`) stays together up to its first
        // call; in Swift the first call stays with it too (`app.descendants(matching: .any)`).
        let plain = { (link: String) in !link.contains("(") && !link.contains("{") }
        while links.count > 1, plain(links[0]), plain(links[1]) || language == .swift {
            links[0] += links.remove(at: 1)
        }
        return links
    }

    /// The operands of a top-level infix `and` / `or` expression in Kotlin, each but the last ending
    /// with its operator, or nil.
    private func infixOperands(_ statement: String) -> [String]? {
        guard language == .kotlin else { return nil }
        let topLevel = Set(SourceScanner.topLevel(statement).map(\.0))
        var operands: [String] = []
        var start = statement.startIndex
        var index = statement.startIndex
        while index < statement.endIndex {
            let infix = [" and ", " or "].first { statement[index...].hasPrefix($0) && topLevel.contains(index) }
            guard let infix else {
                index = statement.index(after: index)
                continue
            }
            operands.append(String(statement[start ..< index]) + " " + infix.trimmingCharacters(in: .whitespaces))
            index = statement.index(index, offsetBy: infix.count)
            start = index
        }
        guard !operands.isEmpty else { return nil }
        return operands + [String(statement[start...])]
    }

    /// The contents of a statement that is one parenthesised group, and what follows the group: nothing,
    /// a comma, or an infix operator.
    private func group(_ statement: String) -> (String, String)? {
        guard language == .kotlin, statement.hasPrefix("("),
              let close = SourceScanner.matchingClose(in: statement, from: statement.startIndex)
        else { return nil }
        let suffix = String(statement[statement.index(after: close)...])
        guard suffix.range(of: #"^( (and|or))?,?$"#, options: .regularExpression) != nil else { return nil }
        let contents = statement[statement.index(after: statement.startIndex) ..< close]
        return (contents.trimmingCharacters(in: .whitespaces), suffix)
    }

    /// The text before a statement's last top-level argument list, its arguments, and what follows.
    private func call(_ statement: String) -> CallParts? {
        guard let open = SourceScanner.topLevel(statement).last(where: { $0.1 == "(" })?.0,
              let close = SourceScanner.matchingClose(in: statement, from: open)
        else { return nil }
        let head = String(statement[..<open])
        let tail = String(statement[statement.index(after: close)...])
        // A `(` after anything but a name or a type argument list groups an expression: not a call.
        guard let named = head.last, named.isLetter || named.isNumber || named == "_" || named == ">",
              tail.count < 40
        else { return nil }
        let inside = String(statement[statement.index(after: open) ..< close])
        var arguments: [String] = []
        var start = inside.startIndex
        for (index, character) in SourceScanner.topLevel(inside) where character == "," {
            arguments.append(inside[start ..< index].trimmingCharacters(in: .whitespaces))
            start = inside.index(after: index)
        }
        arguments.append(inside[start...].trimmingCharacters(in: .whitespaces))
        return CallParts(head: head, arguments: arguments.filter { !$0.isEmpty }, tail: tail)
    }
}

/// A call split at its last top-level argument list.
private struct CallParts {
    let head: String
    let arguments: [String]
    let tail: String
}

/// Whether a scan, character by character, is inside a string literal.
struct StringLiteralScan {
    private(set) var inString = false
    private var escaped = false

    /// Records `character` and returns whether it belongs to a string literal, its quotes included.
    mutating func skips(_ character: Character) -> Bool {
        if inString {
            if escaped {
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                inString = false
            }
            return true
        }
        if character == "\"" {
            inString = true
            return true
        }
        return false
    }
}

/// Reads Kotlin and Swift source one character at a time, outside string literals.
enum SourceScanner {
    /// The characters of `text` at bracket depth zero and outside strings. With `includingClosers`,
    /// a closing bracket that returns to depth zero is included as well.
    static func topLevel(_ text: String, includingClosers: Bool = false) -> [(String.Index, Character)] {
        var result: [(String.Index, Character)] = []
        var depth = 0
        var literal = StringLiteralScan()
        for index in text.indices {
            let character = text[index]
            if literal.skips(character) {
                continue
            }
            switch character {
            case "(", "[", "{":
                if depth == 0 {
                    result.append((index, character))
                }
                depth += 1
            case ")", "]", "}":
                depth -= 1
                if depth == 0, includingClosers {
                    result.append((index, character))
                }
            default:
                if depth == 0 {
                    result.append((index, character))
                }
            }
        }
        return result
    }

    static func isBalanced(_ text: String) -> Bool {
        var depth = 0
        var literal = StringLiteralScan()
        for character in text {
            if literal.skips(character) {
                continue
            }
            switch character {
            case "(", "[", "{": depth += 1
            case ")", "]", "}":
                depth -= 1
                if depth < 0 {
                    return false
                }
            default: break
            }
        }
        return depth == 0 && !literal.inString
    }

    /// The index of the bracket closing the one at `open`.
    static func matchingClose(in text: String, from open: String.Index) -> String.Index? {
        var depth = 0
        var literal = StringLiteralScan()
        for index in text[open...].indices {
            let character = text[index]
            if literal.skips(character) {
                continue
            }
            switch character {
            case "(", "[", "{": depth += 1
            case ")", "]", "}":
                depth -= 1
                if depth == 0 {
                    return index
                }
            default: break
            }
        }
        return nil
    }

    /// Whether the `=` at `index` assigns, rather than being part of `==`, `!=`, `<=`, `>=` or `=>`.
    static func isAssignment(_ text: String, at index: String.Index) -> Bool {
        let before = index > text.startIndex ? text[text.index(before: index)] : " "
        let afterIndex = text.index(after: index)
        let after = afterIndex < text.endIndex ? text[afterIndex] : " "
        return before == " " && after == " "
    }
}

extension SourceScanner {
    /// The net count of opening brackets on `line` (only parentheses with `parenthesesOnly`), outside
    /// strings.
    static func depthChange(_ line: String, parenthesesOnly: Bool = false) -> Int {
        var depth = 0
        var literal = StringLiteralScan()
        for character in line {
            if literal.skips(character) {
                continue
            }
            switch character {
            case "(": depth += 1
            case ")": depth -= 1
            case "[", "{": depth += parenthesesOnly ? 0 : 1
            case "]", "}": depth -= parenthesesOnly ? 0 : 1
            default: break
            }
        }
        return depth
    }
}
