/// Keeps repeated references legal without giving up the semantic name of the element.
///
/// Tracks the names actually handed out rather than a per-base counter: a selector ending in a
/// digit (`…field2`) would otherwise claim `field2` and collide with the second reference to
/// `field`, emitting two `let field2` bindings in one function.
struct LocalNameAllocator {
    private var used: Set<String> = []

    mutating func next(_ base: String) -> String {
        if used.insert(base).inserted {
            return base
        }
        var suffix = 2
        while true {
            let candidate = "\(base)\(suffix)"
            if used.insert(candidate).inserted {
                return candidate
            }
            suffix += 1
        }
    }
}
