import Foundation
import StudioProtocol
import Testing

struct StudioTestContextCodeStyleTests {
    private func decode(_ json: String) throws -> StudioTestContext {
        try JSONDecoder().decode(StudioTestContext.self, from: Data(json.utf8))
    }

    @Test("a context without codeStyle has none")
    func absent() throws {
        #expect(try decode("{}").codeStyle == nil)
    }

    @Test("codeStyle decodes its limit and explicit types, and round-trips")
    func decodesAndRoundTrips() throws {
        let context = try decode(#"{"codeStyle":{"maxLineLength":100,"explicitTypes":true}}"#)
        #expect(context.codeStyle == StudioTestContext.CodeStyle(maxLineLength: 100, explicitTypes: true))
        let split = try decode(#"{"codeStyle":{"maxBodyLines":40}}"#)
        #expect(split.codeStyle == StudioTestContext.CodeStyle(maxBodyLines: 40))
        let short = try decode(#"{"codeStyle":{"maxFileLines":500}}"#)
        #expect(short.codeStyle == StudioTestContext.CodeStyle(maxFileLines: 500))
        let commas = try decode(#"{"codeStyle":{"trailingCommas":true}}"#)
        #expect(commas.codeStyle == StudioTestContext.CodeStyle(trailingCommas: true))
        let names = try decode(#"{"codeStyle":{"maxIdentifierLength":40}}"#)
        #expect(names.codeStyle == StudioTestContext.CodeStyle(maxIdentifierLength: 40))
        for context in [context, split, short, commas, names] {
            let encoded = try JSONEncoder().encode(context)
            #expect(try JSONDecoder().decode(StudioTestContext.self, from: encoded) == context)
        }
    }

    @Test("an omitted codeStyle field takes its default and is not written back")
    func defaults() throws {
        let style = try #require(try decode(#"{"codeStyle":{"maxLineLength":120}}"#).codeStyle)
        #expect(style.explicitTypes == false)
        let encoded = try JSONEncoder().encode(style)
        #expect(String(bytes: encoded, encoding: .utf8) == #"{"maxLineLength":120}"#)
    }

    @Test("a misspelt codeStyle key is an error naming the key, not a setting that does nothing")
    func strictKeys() {
        #expect {
            try decode(#"{"codeStyle":{"maxLineLenght":100}}"#)
        } throws: { error in
            String(describing: error).contains("maxLineLenght")
        }
    }

    @Test("elementNaming and dismissKeyboardHelper decode and round-trip")
    func namingAndKeyboard() throws {
        let context = try decode(#"""
        {"elementNaming":{"suffixes":{"textField":"TextField"},"alwaysSuffix":true,"fallbackSuffix":"View"},
         "dismissKeyboardHelper":"dismissKeyboard({{method}})"}
        """#)
        #expect(context.elementNaming == StudioTestContext.ElementNaming(
            suffixes: ["textField": "TextField"],
            alwaysSuffix: true,
            fallbackSuffix: "View"
        ))
        #expect(context.dismissKeyboardHelper == "dismissKeyboard({{method}})")
        let encoded = try JSONEncoder().encode(context)
        #expect(try JSONDecoder().decode(StudioTestContext.self, from: encoded) == context)
    }

    @Test("a misspelt elementNaming key is an error")
    func namingStrictKeys() {
        #expect {
            try decode(#"{"elementNaming":{"suffix":{}}}"#)
        } throws: { error in
            String(describing: error).contains("suffix")
        }
    }
}
