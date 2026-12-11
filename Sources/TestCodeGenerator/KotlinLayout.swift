/// The layout rules of ktlint's `ktlint_official` style that apply across a generated Kotlin file,
/// after long statements are wrapped (`StatementWrapping`): a function with two or more parameters
/// lists them one per line; a multiline argument or parameter list ends in a trailing comma; a value
/// that spans lines starts on the line after its `=`; and class members are separated by a blank line.
enum KotlinLayout {
    static func applying(to source: String) -> String {
        var lines = source.components(separatedBy: "\n")
        lines = joiningExpressionBodies(lines.flatMap(multilineSignature))
        lines = wrappingMultilineValues(lines)
        lines = addingTrailingCommas(lines)
        lines = separatingMembers(lines)
        return lines.joined(separator: "\n")
    }

    /// A one-line `fun` header with two or more parameters, one parameter per line.
    private static func multilineSignature(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let fun = trimmed.range(of: "fun "),
              trimmed[..<fun.lowerBound].split(separator: " ").allSatisfy({ modifiers.contains(String($0)) }),
              let open = trimmed.firstIndex(of: "("),
              let close = SourceScanner.matchingClose(in: trimmed, from: open)
        else { return [line] }
        let inside = String(trimmed[trimmed.index(after: open) ..< close])
        var parameters: [String] = []
        var start = inside.startIndex
        for (index, character) in SourceScanner.topLevel(inside) where character == "," {
            parameters.append(inside[start ..< index].trimmingCharacters(in: .whitespaces))
            start = inside.index(after: index)
        }
        parameters.append(inside[start...].trimmingCharacters(in: .whitespaces))
        parameters = parameters.filter { !$0.isEmpty }
        guard parameters.count >= 2 else { return [line] }
        let indent = String(line.prefix { $0 == " " })
        return [indent + trimmed[...open]]
            + parameters.map { "\(indent)    \($0)," }
            + [indent + trimmed[close...]]
    }

    /// `): T =` and the one-line expression after it on one line, as ktlint keeps an expression body
    /// on its signature's last line when it fits.
    private static func joiningExpressionBodies(_ lines: [String]) -> [String] {
        var result: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(")"), trimmed.hasSuffix(" ="), index + 1 < lines.count {
                let body = lines[index + 1].trimmingCharacters(in: .whitespaces)
                let joined = line + " " + body
                if !body.isEmpty, joined.count <= 120, SourceScanner.depthChange(body) == 0 {
                    result.append(joined)
                    index += 2
                    continue
                }
            }
            result.append(line)
            index += 1
        }
        return result
    }

    private static let modifiers: Set<String> = [
        "private", "internal", "public", "protected", "override", "inline", "suspend", "open"
    ]

    /// `val x = <expression spanning lines>` as `val x =` with the expression indented below it.
    private static func wrappingMultilineValues(_ lines: [String]) -> [String] {
        var result: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard ["val ", "var ", "private val ", "private var "].contains(where: trimmed.hasPrefix),
                  let equals = trimmed.range(of: " = "),
                  !trimmed[..<equals.lowerBound].contains("("),
                  let end = valueEnd(lines, from: index), end > index
            else {
                result.append(line)
                index += 1
                continue
            }
            let indent = String(line.prefix { $0 == " " })
            result.append(indent + trimmed[..<equals.lowerBound] + " =")
            result.append(indent + "    " + trimmed[equals.upperBound...])
            result += lines[(index + 1) ... end].map { $0.isEmpty ? $0 : "    " + $0 }
            index = end + 1
        }
        return result
    }

    /// The last line of the value that starts on `lines[start]`: where its brackets close, then any
    /// chain links (`.x`, `?.x`, `?: y`) that continue it.
    private static func valueEnd(_ lines: [String], from start: Int) -> Int? {
        var depth = SourceScanner.depthChange(lines[start])
        var end = start
        while depth > 0, end + 1 < lines.count {
            end += 1
            depth += SourceScanner.depthChange(lines[end])
        }
        guard depth == 0 else { return nil }
        while end + 1 < lines.count {
            let next = lines[end + 1].trimmingCharacters(in: .whitespaces)
            guard next.hasPrefix(".") || next.hasPrefix("?.") || next.hasPrefix("?:") else { break }
            end += 1
            var inner = SourceScanner.depthChange(lines[end])
            while inner > 0, end + 1 < lines.count {
                end += 1
                inner += SourceScanner.depthChange(lines[end])
            }
        }
        return end
    }

    /// A trailing comma after the last argument or parameter of a list that spans lines.
    private static func addingTrailingCommas(_ lines: [String]) -> [String] {
        var result = lines
        // Only a call's or a declaration's list takes one, never a parenthesised expression's group.
        for (index, line) in lines.enumerated() where opensList(line) && !isComment(line) {
            var depth = 0
            var close = index
            repeat {
                depth += SourceScanner.depthChange(lines[close], parenthesesOnly: true)
                close += 1
            } while depth > 0 && close < lines.count
            close -= 1
            guard depth == 0, close > index + 1,
                  lines[close].trimmingCharacters(in: .whitespaces).hasPrefix(")")
            else { continue }
            let last = close - 1
            let content = result[last].trimmingCharacters(in: .whitespaces)
            guard !content.isEmpty, !content.hasSuffix(","), !content.hasSuffix("("), !isComment(result[last])
            else { continue }
            result[last] += ","
        }
        return result
    }

    /// Whether `line` ends by opening a call's arguments or a declaration's parameters: a `(` right
    /// after a name or a type argument list, not one that groups an expression.
    static func opensList(_ line: String) -> Bool {
        guard line.hasSuffix("("), let before = line.dropLast().last else { return false }
        return before.isLetter || before.isNumber || before == "_" || before == ">"
    }

    /// A blank line before each class member that does not open the class body.
    private static func separatingMembers(_ lines: [String]) -> [String] {
        var result: [String] = []
        for line in lines {
            if line.hasPrefix("    "), !line.hasPrefix("     "), startsDeclaration(line),
               let previous = result.last, !previous.isEmpty,
               !previous.hasSuffix("{"), !(previous.hasPrefix("    ") && isHeader(previous)) {
                result.append("")
            }
            result.append(line)
        }
        return result
    }

    private static func startsDeclaration(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return ["fun ", "val ", "var ", "@", "//", "/**"].contains(where: trimmed.hasPrefix)
            || modifiers.contains { trimmed.hasPrefix($0 + " ") }
    }

    /// An annotation or comment line, which belongs to the declaration below it.
    private static func isHeader(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("@") || isComment(line) || trimmed.hasPrefix("*")
    }

    private static func isComment(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("//") || trimmed.hasPrefix("/*") || trimmed.hasPrefix("*")
    }
}
