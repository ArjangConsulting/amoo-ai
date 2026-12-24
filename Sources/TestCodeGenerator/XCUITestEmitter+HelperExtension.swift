import Foundation

extension XCUITestEmitter {
    /// `source` with the `stepFunctions` a long test is split into, then the helpers pasted into the
    /// test class, moved to a `private extension` of the class in the same file, so the class body holds
    /// only its state, lifecycle and test, and stays within a linted type body length, which counts no
    /// extension, however long the test is and however many helpers it needs. A helper is a private
    /// function the class declares that is neither an override, the test, nor one of the context's own
    /// `members`. In the extension a helper drops its `private`, which the extension's carries, as
    /// SwiftFormat's `extensionAccessControl` rule writes it; the class's private `app` and
    /// `defaultTimeout` stay reachable from an extension in the same file, and a class-level
    /// `@MainActor` covers the extension's functions too.
    static func movingHelpersToExtension(
        _ source: String,
        className: String,
        members: String,
        stepFunctions: [String] = []
    ) -> String {
        var lines = source.components(separatedBy: "\n")
        guard let header = lines.firstIndex(where: { $0.contains("class \(className):") }),
              let close = lines.lastIndex(of: "}"), close > header
        else { return source }
        let blocks = memberBlocks(in: lines, from: header + 1, to: close)
        let steps = blocks.filter { block in
            stepFunctions.contains { lines[block.declaration].contains("private func \($0)()") }
        }
        let helpers = blocks.filter { block in
            isHelper(lines[block.declaration], members: members)
                && !steps.contains { $0.declaration == block.declaration }
        }
        let moved = steps + helpers
        guard !moved.isEmpty else { return source }
        let functions = moved.map { block in
            lines[block.range].enumerated().map { offset, line in
                block.range.lowerBound + offset == block.declaration ? droppingPrivate(line) : line
            }
            .joined(separator: "\n")
        }
        for block in moved.sorted(by: { $0.declaration > $1.declaration }) {
            lines.removeSubrange(block.range)
        }
        let body = lines.joined(separator: "\n")
            .replacingOccurrences(of: #"\n([ \t]*\n){2,}"#, with: "\n\n", options: .regularExpression)
        return body + "\n\nprivate extension \(className) {\n" + functions.joined(separator: "\n\n") + "\n}"
    }

    private struct MemberBlock {
        let range: ClosedRange<Int>
        let declaration: Int
    }

    /// The class's members, each with the comments above it, between `start` and the class's `}`.
    private static func memberBlocks(in lines: [String], from start: Int, to end: Int) -> [MemberBlock] {
        var blocks: [MemberBlock] = []
        var comment: Int?
        var index = start
        while index < end {
            let line = lines[index]
            let isMemberLine = line.hasPrefix("    ") && !line.hasPrefix("     ")
            guard isMemberLine, !line.hasPrefix("    }") else {
                comment = nil
                index += 1
                continue
            }
            if line.hasPrefix("    //") {
                comment = comment ?? index
                index += 1
                continue
            }
            let last = closingLine(of: line, at: index, in: lines, before: end)
            blocks.append(MemberBlock(range: (comment ?? index) ... last, declaration: index))
            comment = nil
            index = last + 1
        }
        return blocks
    }

    /// The last line of the member declared at `index`: the `    }` closing a function or a
    /// multi-line property, or the line itself.
    private static func closingLine(of line: String, at index: Int, in lines: [String], before end: Int) -> Int {
        let opensBody = line.contains("func ") || ["{", "[", "("].contains { line.hasSuffix($0) }
        guard opensBody, !(line.contains("{") && line.hasSuffix("}")) else { return index }
        let closers = ["    }", "    ]", "    )"]
        return (index + 1 ..< end).first { candidate in
            let text = lines[candidate]
            return closers.contains(text) || (text.hasPrefix("    }") && !text.hasPrefix("     "))
                || (line.hasSuffix("[") && text.hasPrefix("    ]"))
        } ?? index
    }

    private static func isHelper(_ declaration: String, members: String) -> Bool {
        let trimmed = declaration.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("private "), !trimmed.contains("override "), !trimmed.contains("func test"),
              let name = trimmed.range(of: #"func [A-Za-z_][A-Za-z0-9_]*"#, options: .regularExpression)
        else { return false }
        // The context's own members stay in the class as it wrote them, whatever isolation they gained.
        return !members.contains(trimmed[name] + "(")
    }

    private static func droppingPrivate(_ declaration: String) -> String {
        guard let range = declaration.range(of: "private ") else { return declaration }
        return declaration.replacingCharacters(in: range, with: "")
    }
}
