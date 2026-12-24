import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// Generated identifiers hold ASCII letters and digits only: accents fold, letters with no accent to
/// fold are spelled out, and text in another script names nothing.
final class AsciiIdentifierTests: XCTestCase {
    func testLettersThatDoNotDecomposeAreSpelledOutInBothCases() {
        let spelled = [
            "straße": "strasse", "STRAẞE": "sTRASSE", "æble": "aeble", "Æble": "aeble",
            "œuvre": "oeuvre", "Œuvre": "oeuvre", "øre": "ore", "Øre": "ore", "łódź": "lodz", "Łódź": "lodz",
            "đak": "dak", "Đak": "dak", "ðar": "dar", "Ðar": "dar", "þing": "thing", "Þing": "thing",
            "kapı": "kapi", "İptal": "iptal", "ǿre": "ore", "Ｗｉｆｉ": "wifi"
        ]
        for (raw, name) in spelled {
            XCTAssertEqual(TestIdentifierNaming.elementVariableBase(label: raw), name, raw)
        }
    }

    func testALabelInAnotherScriptFallsBackToTheIdsWords() {
        for label in ["ادامه", "مرحله 2", "続ける"] {
            let name = TestIdentifierNaming.elementVariableBase(id: "app.toolbar.next_button", label: label)
            XCTAssertEqual(name, "nextButton", label)
        }
        XCTAssertEqual(TestIdentifierNaming.elementVariableBase(label: "ادامه", elementType: "button"), "button")
        XCTAssertEqual(TestIdentifierNaming.elementVariableBase(label: "ادامه"), "element")
        XCTAssertEqual(TestIdentifierNaming.elementVariableBase(label: "iPhone版"), "iPhone")
    }

    func testCamelCaseTakesItsFallbackWhenNoWordIsLeft() {
        for raw in ["", "🔥", "ورود", "ورود 2"] {
            XCTAssertEqual(TestIdentifierNaming.camelCase(raw, fallback: "steps3"), "steps3", raw)
        }
        XCTAssertEqual(TestIdentifierNaming.camelCase("sign-in", fallback: "steps3"), "signIn")
    }

    /// `generate test --out` numbers a name whose class exists already (`<name> 2`).
    func testATestNameInAnotherScriptIsAGeneratedTestAndKeepsItsNumber() {
        XCTAssertEqual(TestIdentifierNaming.testClass("ورود").className, "GeneratedTest")
        XCTAssertEqual(TestIdentifierNaming.testClass("ورود 2").className, "GeneratedTest2")
        XCTAssertEqual(TestIdentifierNaming.testClass("ورود 2").base, "Generated2")
        XCTAssertEqual(TestIdentifierNaming.testClass("🔥 3").className, "GeneratedTest3")
        XCTAssertEqual(TestIdentifierNaming.testClass("Café menu").className, "CafeMenuTest")
        XCTAssertEqual(TestIdentifierNaming.testClass("2 factor").className, "_2FactorTest")
    }

    /// The same for a mapped id, which the repository's accessor names.
    func testANumberLeftOfALabelDoesNotNameAMappedElement() {
        for (label, name) in ["مرحله 2": "nextButton", "Step 2": "nextButtonStep2View"] {
            XCTAssertEqual(
                TestIdentifierNaming.mappedElementVariableBase(
                    expression: "AppID.nextButton",
                    label: label,
                    elementType: nil,
                    queriedElementType: nil
                ),
                name,
                label
            )
        }
    }
}
