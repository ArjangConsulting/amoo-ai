extension TestIdentifierNaming {
    /// `name` in at most `limit` characters: a trailing role word (`Button`) stays, whole words go from
    /// before it, and a single word still too long is cut at its end. A keyword left over takes
    /// `Element`, as in `camelCase`.
    static func shortened(_ name: String, to limit: Int) -> String {
        guard name.count > limit else { return name }
        var words = camelWords(name)
        var role = ""
        if words.count > 1, let last = words.last, isRoleWord(last), last.count < limit {
            role = words.removeLast()
        }
        while words.count > 1, words.joined().count + role.count > limit {
            words.removeLast()
        }
        let kept = words.joined().prefix(limit - role.count) + role
        guard reservedLocalNames.contains(String(kept)) else { return String(kept) }
        let ending = "Element"
        return kept.prefix(limit - ending.count) + ending
    }

    /// A role a name ends in, or the `Element` / `Elements` that ends a name with none and a query's.
    private static func isRoleWord(_ word: String) -> Bool {
        isElementRole(word) || ["Element", "Elements"].contains(word)
    }
}
