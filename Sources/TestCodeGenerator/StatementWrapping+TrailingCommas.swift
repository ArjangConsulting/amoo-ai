extension StatementWrapping {
    /// Swift `source` with a comma after the last entry of each collection literal that already spans
    /// lines, as a pasted helper writes some; the ones `wrapping` breaks get theirs there. A bracket
    /// right after a name or a closing bracket is a subscript, which takes no comma.
    static func endingLiteralsWithCommas(_ source: String) -> String {
        var lines = source.components(separatedBy: "\n")
        var openIndents: [String] = []
        var inRawString = false
        for index in lines.indices {
            let line = lines[index]
            let quotes = line.components(separatedBy: "\"\"\"").count - 1
            if inRawString || quotes > 0 {
                if quotes % 2 == 1 {
                    inRawString.toggle()
                }
                continue
            }
            let indent = String(line.prefix { $0 == " " })
            if line.dropFirst(indent.count).hasPrefix("]"), openIndents.last == indent {
                openIndents.removeLast()
                if let last = lines[index - 1].last, last != ",", last != "[" {
                    lines[index - 1] += ","
                }
            }
            if line.hasSuffix(" [") || line.hasSuffix("([") || line == indent + "[" {
                openIndents.append(indent)
            }
        }
        return lines.joined(separator: "\n")
    }
}
