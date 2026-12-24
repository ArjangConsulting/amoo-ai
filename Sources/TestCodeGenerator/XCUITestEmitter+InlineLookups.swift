import Foundation

extension XCUITestEmitter {
    /// `body` with each first-match lookup that only its own next statement uses (a tap's
    /// `expect_*` postcondition waits on any match) written into that statement, so it declares no
    /// variable: `waitForHittability(app.buttons["done"].firstMatch, named: "doneButton", …)`. The
    /// wait keeps the name in its message. A later lookup that was numbered only because the inlined
    /// one held its name takes that name back (`searchTextField2` → `searchTextField`). `numbered` is
    /// the allocator's record of those names, since a name limit can shorten a numbered one further.
    static func inliningWaitOnlyLookups(_ body: String, numbered: [String: [String]]) -> String {
        var lines = body.components(separatedBy: "\n")
        var freed: [String] = []
        var index = 0
        while index + 1 < lines.count {
            guard let (name, expression) = firstMatchDeclaration(lines[index]),
                  occurrences(of: name, in: lines[index + 1]) > 0,
                  !lines.enumerated().contains(where: { offset, line in
                      offset != index && offset != index + 1 && occurrences(of: name, in: line) > 0
                  })
            else {
                index += 1
                continue
            }
            lines[index + 1] = replacing(name, with: expression, in: lines[index + 1])
            lines.remove(at: index)
            freed.append(name)
        }
        var result = lines.joined(separator: "\n")
        for name in freed where firstDeclarationIndex(of: name, in: result) == nil {
            let siblings = numbered[name] ?? []
            guard let sibling = siblings.first, firstDeclarationIndex(of: sibling, in: result) != nil,
                  siblings.dropFirst().first.flatMap({ firstDeclarationIndex(of: $0, in: result) }) == nil
            else { continue }
            result = result.replacingOccurrences(
                of: "\\b\(sibling)\\b", with: name, options: .regularExpression
            )
        }
        return result
    }

    private static func firstMatchDeclaration(_ line: String) -> (name: String, expression: String)? {
        let pattern = #"^\s+let ([A-Za-z_][A-Za-z0-9_]*)(?:: XCUIElement)? = (.+\.firstMatch)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let name = Range(match.range(at: 1), in: line),
              let expression = Range(match.range(at: 2), in: line)
        else { return nil }
        return (String(line[name]), String(line[expression]))
    }

    private static func firstDeclarationIndex(of name: String, in source: String) -> String.Index? {
        source.range(of: "let \(name)\\b", options: .regularExpression)?.lowerBound
    }

    /// The uses of `name` as an identifier in `line`, outside string literals.
    private static func occurrences(of name: String, in line: String) -> Int {
        segments(of: line).filter { !$0.quoted }.reduce(0) { $0 + identifierMatches(of: name, in: $1.text) }
    }

    private static func identifierMatches(of name: String, in text: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_.])\(name)(?![A-Za-z0-9_])") else {
            return 0
        }
        return regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func replacing(_ name: String, with expression: String, in line: String) -> String {
        segments(of: line).map { segment in
            segment.quoted ? segment.text : segment.text.replacingOccurrences(
                of: "(?<![A-Za-z0-9_.])\(name)(?![A-Za-z0-9_])",
                with: NSRegularExpression.escapedTemplate(for: expression),
                options: .regularExpression
            )
        }.joined()
    }

    /// `line` split into runs inside and outside double-quoted string literals.
    private static func segments(of line: String) -> [(text: String, quoted: Bool)] {
        var result: [(text: String, quoted: Bool)] = []
        var current = ""
        var quoted = false
        var escaped = false
        for character in line {
            if character == "\"", !escaped {
                if quoted {
                    current.append(character)
                    result.append((current, true))
                    current = ""
                } else {
                    result.append((current, false))
                    current = String(character)
                }
                quoted.toggle()
                continue
            }
            escaped = character == "\\" && !escaped
            current.append(character)
        }
        result.append((current, quoted))
        return result
    }
}
