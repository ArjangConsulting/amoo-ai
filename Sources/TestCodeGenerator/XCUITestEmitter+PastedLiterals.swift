import Foundation
import StudioProtocol

extension XCUITestEmitter {
    /// `helpers`, text amoo pastes, with a comma after the last entry of each collection literal it
    /// writes over several lines when the context asks for `trailingCommas` (which act only with a
    /// `maxLineLength`). It takes the helpers alone, never the finished file, so code the repository
    /// or an extension wrote is left as written.
    static func pasted(_ helpers: String, context: StudioTestContext?) -> String {
        guard let style = context?.codeStyle, style.trailingCommas, style.maxLineLength != nil else { return helpers }
        var lines = helpers.components(separatedBy: "\n")
        var openIndents: [String] = []
        for index in lines.indices {
            let indent = String(lines[index].prefix { $0 == " " })
            let text = lines[index].dropFirst(indent.count)
            if text.hasPrefix("]"), openIndents.last == indent {
                openIndents.removeLast()
                if lines[index - 1].last != ",", !lines[index - 1].contains("//") {
                    lines[index - 1] += ","
                }
            }
            // An assigned, passed or chosen literal; not a capture list, a type or a subscript.
            if text.hasSuffix("= [") || text.hasSuffix("([") || text == "? [" || text == ": [" {
                openIndents.append(indent)
            }
        }
        return lines.joined(separator: "\n")
    }
}
