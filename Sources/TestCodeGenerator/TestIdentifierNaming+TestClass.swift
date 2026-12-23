extension TestIdentifierNaming {
    /// The generated test class's name and the name its test method is built from.
    ///
    /// A test class is named for what it tests with a `Test` suffix, the usual XCTest and JUnit
    /// convention (`Search` → `SearchTest`). A name that already ends in `Test` or `Tests` is the
    /// class name as given, so `SearchTest` stays `SearchTest` instead of becoming `SearchTestTest`,
    /// and the method is named from what is left (`testSearch`, not `testSearchTest`).
    ///
    /// A name in another script leaves no word to use: it is `GeneratedTest`, plus the number it holds
    /// (`GeneratedTest2`), which tells it from an existing file of the same name.
    static func testClass(_ raw: String) -> (className: String, base: String) {
        if let number = numberAlone(raw) {
            return ("GeneratedTest\(number)", "Generated\(number)")
        }
        let pascal = pascalCase(raw)
        for suffix in ["Tests", "Test"] where pascal.hasSuffix(suffix) && pascal.count > suffix.count {
            let base = String(pascal.dropLast(suffix.count))
            // A name such as `_Test` leaves nothing that can start an identifier.
            if base.first.map({ $0.isLetter || $0 == "_" }) == true, base != "_" {
                return (pascal, base)
            }
        }
        return ("\(pascal)Test", pascal)
    }
}
