import Foundation

extension String {
    /// This source without whitespace or commas. Generated Kotlin wraps a statement that does not fit
    /// its line, adding line breaks, indentation and trailing commas, so a check of a statement's text
    /// compares both sides in this form to read the same whether or not the statement was wrapped.
    var unwrapped: String {
        String(filter { !$0.isWhitespace && $0 != "," })
    }

    /// Whether this source holds `statement`, wrapped over several lines or not.
    func containsUnwrapped(_ statement: String) -> Bool {
        unwrapped.contains(statement.unwrapped)
    }
}

extension String {
    /// The private helpers this generated source declares and never references: each name the
    /// `declaration` pattern captures that appears only once, in its own declaration.
    func unreferencedHelpers(declaredBy declaration: String) -> [String] {
        let whole = NSRange(startIndex..., in: self)
        guard let pattern = try? NSRegularExpression(pattern: declaration) else { return [] }
        let names = pattern.matches(in: self, range: whole).compactMap { found in
            Range(found.range(at: 1), in: self).map { String(self[$0]) }
        }
        return names.filter { name in
            let uses = try? NSRegularExpression(pattern: "\\b\(name)\\b")
            return uses?.numberOfMatches(in: self, range: whole) == 1
        }
    }

    /// A Kotlin `private fun` nothing calls.
    var unreferencedKotlinHelpers: [String] {
        unreferencedHelpers(declaredBy: #"(?m)^    private fun (?:<[^>]*> )?([A-Za-z_][A-Za-z0-9_]*)\("#)
    }

    /// A Swift helper function, in the class or its extension, nothing calls.
    var unreferencedSwiftHelpers: [String] {
        unreferencedHelpers(declaredBy: #"(?m)^    (?:@\w+ )*(?:private )?func ((?!test)[A-Za-z_][A-Za-z0-9_]*)\("#)
    }
}
