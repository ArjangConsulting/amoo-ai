import Foundation

/// The words a generated identifier is built from. Lint rules for both languages (SwiftLint's
/// `identifier_name`, ktlint's and detekt's naming rules) accept ASCII letters and digits only.
extension TestIdentifierNaming {
    /// Letters no accent folding reaches → how they are spelled in plain letters.
    private static let spelledOut: [Character: String] = [
        "ß": "ss", "ẞ": "SS", "æ": "ae", "Æ": "Ae", "œ": "oe", "Œ": "Oe", "ø": "o", "Ø": "O",
        "ł": "l", "Ł": "L", "đ": "d", "Đ": "D", "ð": "d", "Ð": "D", "þ": "th", "Þ": "Th", "ı": "i"
    ]

    /// The runs of ASCII letters and digits in `raw` once accents are folded away (`Café` → `Cafe`,
    /// `Straße` → `Strasse`). Text in another script gives no word, so a name built from it takes its
    /// fallback.
    static func identifierWords(_ raw: String) -> [String] {
        raw.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            .map { spelledOut[$0] ?? String($0) }
            .joined()
            .split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) })
            .map(String.init)
    }

    /// The digits left of a name in another script (`ورود 2` → `2`), which say nothing about what it
    /// names; `nil` when `raw` has a word or is plain ASCII, such as `2024`.
    static func numberAlone(_ raw: String) -> String? {
        let words = identifierWords(raw)
        guard !words.isEmpty, words.allSatisfy({ $0.allSatisfy(\.isNumber) }), !raw.allSatisfy(\.isASCII) else {
            return nil
        }
        return words.joined()
    }

    static func words(from raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        // Drop apostrophes so "Don't" reads as one word ("dont"), not "Don" + "t".
        return identifierWords(raw.filter { $0 != "'" && $0 != "\u{2019}" })
    }

    /// The words of a label or visible text, none when only a number is left of it, so the name comes
    /// from the element's id instead.
    static func textWords(from raw: String?) -> [String] {
        raw.flatMap(numberAlone) == nil ? words(from: raw) : []
    }
}
