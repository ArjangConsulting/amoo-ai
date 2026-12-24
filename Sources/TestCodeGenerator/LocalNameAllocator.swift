import StudioProtocol

/// Keeps repeated references legal without giving up the semantic name of the element.
///
/// Tracks the names actually handed out rather than a per-base counter: a selector ending in a
/// digit (`…field2`) would otherwise claim `field2` and collide with the second reference to
/// `field`, emitting two `let field2` bindings in one function.
///
/// Under the context's `codeStyle.maxIdentifierLength` a longer name is shortened, and a numbered one
/// is shortened further so its number fits too.
struct LocalNameAllocator {
    /// The shortest limit that still leaves room for a word, a role and a number.
    private static let shortestLimit = 20

    private var used: Set<String> = []
    private let limit: Int?
    /// Each name given out unnumbered → the names numbered because it was taken, in order.
    private(set) var numbered: [String: [String]] = [:]

    init(for context: StudioTestContext?) throws {
        limit = context?.codeStyle?.maxIdentifierLength
        if let limit, limit < Self.shortestLimit {
            throw TestCodeGeneratorError.invalidContextValue(
                key: "codeStyle.maxIdentifierLength",
                reason: "\(limit) is too short for a readable name; use \(Self.shortestLimit) or more."
            )
        }
    }

    mutating func next(_ base: String) -> String {
        let name = shortened(base, leaving: 0)
        if used.insert(name).inserted {
            return name
        }
        var suffix = 2
        while true {
            let candidate = "\(shortened(base, leaving: String(suffix).count))\(suffix)"
            if used.insert(candidate).inserted {
                numbered[name, default: []].append(candidate)
                return candidate
            }
            suffix += 1
        }
    }

    private func shortened(_ base: String, leaving digits: Int) -> String {
        limit.map { TestIdentifierNaming.shortened(base, to: $0 - digits) } ?? base
    }
}
