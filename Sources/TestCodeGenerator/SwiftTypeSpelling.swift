import Foundation

/// Whether the text between two brackets spells a Swift type, so the brackets are an array or
/// dictionary type (`[String: Int]`) and not a literal. Types are told by their capital letter:
/// `Kind` is one, `Kind.first`, `first` and `Kind()` are values.
enum SwiftTypeSpelling {
    static func matches(_ text: String) -> Bool {
        let topLevel = SourceScanner.topLevel(text)
        if let colon = topLevel.first(where: { $0.1 == ":" })?.0 {
            return isType(text[..<colon]) && isType(text[text.index(after: colon)...])
        }
        return isType(text[...])
    }

    private static func isType(_ raw: Substring) -> Bool {
        var text = raw.trimmingCharacters(in: .whitespaces)
        while let last = text.last, "?!".contains(last) {
            text.removeLast()
        }
        if text.contains("->") {
            return true
        }
        if text.hasPrefix("["), text.hasSuffix("]") {
            return matches(String(text.dropFirst().dropLast()))
        }
        let named = #"^((any|some) )?[A-Z]\w*(<.*>)?(\.[A-Z]\w*(<.*>)?)*$"#
        return text.range(of: named, options: .regularExpression) != nil
    }
}
