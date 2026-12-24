import Foundation

/// Drops each helper an emitter pasted that nothing in the finished file calls, so a strict target's
/// dead-code rules (detekt `UnusedPrivateMember`, SwiftLint `unused_declaration`) find none. Pasting is
/// decided per tool, and a body can take another path than the one a helper serves (a Compose scroll
/// that only needs the container, not the viewport page), so the finished text decides: a helper
/// stays while its name appears anywhere outside its own declaration, and the check repeats, since
/// dropping one helper can leave another it called unused. Overloads share a name, so they are kept or
/// dropped together: one calling another is no use of either.
enum UnusedHelpers {
    /// `source` without its unused Kotlin `private fun` members, keeping any named in `keeping`
    /// (members the context supplies, which are the repository's to keep or drop).
    static func removingKotlin(from source: String, keeping: Set<String> = []) -> String {
        removing(from: source, keeping: keeping) { line, _ in
            match(line, #"^    private fun (?:<[^>]*> )?([A-Za-z_][A-Za-z0-9_]*)\("#)
        }
    }

    /// `source` without the unused functions of its `private extension`, where an XCUITest's pasted
    /// helpers live. Members of the class itself, the context's included, are left alone. An extension
    /// left empty is dropped too.
    static func removingSwift(from source: String) -> String {
        let pruned = removing(from: source, keeping: []) { line, index in
            index.isInPrivateExtension ? match(line, #"^    (?:@\w+ )*func ([A-Za-z_][A-Za-z0-9_]*)\("#) : nil
        }
        return pruned.replacingOccurrences(
            of: #"\n\nprivate extension [A-Za-z_][A-Za-z0-9_]* \{\s*\}"#,
            with: "",
            options: .regularExpression
        )
    }

    private struct Position {
        let isInPrivateExtension: Bool
    }

    private static func removing(
        from source: String,
        keeping: Set<String>,
        helperName: (String, Position) -> String?
    ) -> String {
        var lines = source.components(separatedBy: "\n")
        var anyRemoved = false
        while let unused = unusedBlocks(in: lines, keeping: keeping, helperName: helperName) {
            for block in unused.reversed() {
                lines.removeSubrange(block)
            }
            anyRemoved = true
        }
        guard anyRemoved else { return source }
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: #"\n([ \t]*\n){2,}"#, with: "\n\n", options: .regularExpression)
            .replacingOccurrences(of: #"\{\n\n+(    \S)"#, with: "{\n$1", options: .regularExpression)
            .replacingOccurrences(of: #"\n\n+(\}\n?)"#, with: "\n$1", options: .regularExpression)
    }

    /// The declarations of the first helper name that nothing outside them mentions, in file order, or nil
    /// when every helper is used.
    private static func unusedBlocks(
        in lines: [String],
        keeping: Set<String>,
        helperName: (String, Position) -> String?
    ) -> [Range<Int>]? {
        var names: [String] = []
        var blocks: [String: [Range<Int>]] = [:]
        var inExtension = false
        for (index, line) in lines.enumerated() {
            if line.hasPrefix("private extension ") {
                inExtension = true
            } else if line == "}" {
                inExtension = false
            }
            guard let name = helperName(line, Position(isInPrivateExtension: inExtension)),
                  !keeping.contains(name)
            else { continue }
            if blocks[name] == nil {
                names.append(name)
            }
            blocks[name, default: []].append(blockRange(at: index, in: lines))
        }
        for name in names {
            guard let declared = blocks[name] else { continue }
            var rest = lines
            for block in declared.reversed() {
                rest.removeSubrange(block)
            }
            var text = rest.joined(separator: "\n")
            // With the library, a member call on an element, query or app reaches its function, not this
            // helper.
            if text.contains("import \(XCUITestEmitter.testCommonsModule)") {
                text = text.replacingOccurrences(
                    of: "\\.\(name)\\((with|timeout|by):", with: "", options: .regularExpression
                )
            }
            if text.range(of: "\\b\(name)\\b", options: .regularExpression) == nil {
                return declared
            }
        }
        return nil
    }

    /// The member declared at `index`, with its comments and attributes above it: through its body's
    /// `}` (or an expression body's last line) at member indentation.
    private static func blockRange(at index: Int, in lines: [String]) -> Range<Int> {
        var start = index
        while start > 0, isMemberPreamble(lines[start - 1]) {
            start -= 1
        }
        var end = index + 1
        while end < lines.count, continuesMember(lines[end]) {
            end += 1
        }
        while end > index + 1, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            end -= 1
        }
        return start ..< end
    }

    private static func isMemberPreamble(_ line: String) -> Bool {
        guard line.hasPrefix("    "), !line.hasPrefix("     ") else { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return ["//", "/*", "*", "@"].contains(where: trimmed.hasPrefix)
    }

    /// A line inside the member: blank, indented past the member, or a `}` / `)` closing it at member
    /// indentation (a signature's `): T {`, a body's `}`).
    private static func continuesMember(_ line: String) -> Bool {
        if line.trimmingCharacters(in: .whitespaces).isEmpty || line.hasPrefix("     ") {
            return true
        }
        return line.hasPrefix("    }") || line.hasPrefix("    )")
    }

    private static func match(_ line: String, _ pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let found = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(found.range(at: 1), in: line)
        else { return nil }
        return String(line[range])
    }
}
