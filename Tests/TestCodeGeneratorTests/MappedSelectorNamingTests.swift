import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// Local names for ids mapped through `selectorExpressions`: the accessor's last member, every
/// argument value without its label, then a type suffix from the recorded type or the lookup.
final class MappedSelectorNamingTests: XCTestCase {
    private func source(
        _ arguments: [[String: String]],
        expressions: [String: String],
        idLookupTemplate: String? = "app.element(id: {{id}})"
    ) throws -> String {
        let test = StudioAuthoredTest(
            formatVersion: 1,
            name: "Catalog",
            description: "",
            platform: .ios,
            steps: [],
            testContext: StudioTestContext(selectorExpressions: expressions, idLookupTemplate: idLookupTemplate),
            compiledPlan: .init(
                compiler: "test",
                compilerVersion: "1",
                toolOperations: arguments.enumerated().map { index, arguments in
                    .init(id: "op-\(index)", tool: "tap_element", arguments: arguments)
                }
            )
        )
        return try XCUITestEmitter().generate(test).source
    }

    private let itemCard = ["app.shop.catalog.item_card.{{key}}": "AppID.shopCatalogItemCard({{key}})"]

    func testCapturesFollowTheAccessorWhateverTheirShape() throws {
        let source = try source(
            [
                ["id": "app.shop.catalog.item_card.featured.1440"],
                ["id": "app.shop.catalog.item_card.1440"],
                ["id": "app.shop.catalog.item_card.chore", "element_type": "button"]
            ],
            expressions: itemCard
        )
        XCTAssertTrue(source.contains(
            #"let shopCatalogItemCardFeatured1440View = app.element(id: AppID.shopCatalogItemCard("featured.1440"))"#
        ), source)
        XCTAssertTrue(source.contains(
            #"let shopCatalogItemCard1440View = app.element(id: AppID.shopCatalogItemCard("1440"))"#
        ), source)
        XCTAssertTrue(source.contains(
            #"let shopCatalogItemCardChoreButton = app.element(id: AppID.shopCatalogItemCard("chore"))"#
        ), source)
        XCTAssertFalse(source.contains("let _"), source)
    }

    func testArgumentLabelsNeverReachTheName() throws {
        let source = try source(
            [["id": "featured.1440"]],
            expressions: ["{{section}}.{{item}}": "AppID.Shop.itemCard(section: {{section}}, id: {{item}})"]
        )
        XCTAssertTrue(source.contains("let itemCardFeatured1440View = "), source)
    }

    func testAnExactEntryKeepsItsMemberAndARoleAlreadyInTheNameIsNotRepeated() throws {
        let source = try source(
            [["id": "save"], ["id": "save.later", "element_type": "button"]],
            expressions: ["save": "AppID.Profile.save", "save.later": "AppID.saveLaterButton"]
        )
        XCTAssertTrue(source.contains("let saveView = app.element(id: AppID.Profile.save)"), source)
        XCTAssertTrue(source.contains("let saveLaterButton = app.element(id: AppID.saveLaterButton)"), source)
    }

    func testATypedLookupSuppliesTheSuffixWhenNoTypeWasRecorded() throws {
        let typed = try source(
            [["id": "app.shop.catalog.item_card.1440"]],
            expressions: itemCard,
            idLookupTemplate: "app.buttons[{{id}}]"
        )
        XCTAssertTrue(typed.contains("let shopCatalogItemCard1440Button = app.buttons["), typed)
        let untemplated = try source(
            [["id": "app.shop.catalog.item_card.1440"]],
            expressions: itemCard,
            idLookupTemplate: nil
        )
        XCTAssertTrue(untemplated.contains(
            #"let shopCatalogItemCard1440View = app.descendants(matching: .any)[AppID.shopCatalogItemCard("1440")]"#
        ), untemplated)
    }

    /// Only a true collision is numbered: two ids mapped to accessors with the same last member.
    func testRepeatedNamesStayDistinct() throws {
        let source = try source(
            [["id": "a.1440"], ["id": "b.1440"]],
            expressions: ["a.{{key}}": "AppID.card({{key}})", "b.{{key}}": "OtherID.card({{key}})"]
        )
        XCTAssertTrue(source.contains("let card1440View = app.element(id: AppID.card"), source)
        XCTAssertTrue(source.contains("let card1440View2 = app.element(id: OtherID.card"), source)
    }

    func testALabelTheQueryMatchesOnNamesTheElement() throws {
        let source = try source(
            [
                ["id": "app.player.toggle", "label": "Pause"],
                ["id": "app.player.toggle", "label": "Play"],
                ["id": "app.player.toggle"],
                ["id": "app.player.toggle", "contains_text": "Resume, from 1:20"]
            ],
            expressions: ["app.player.toggle": "AppID.playPauseButton"]
        )
        XCTAssertTrue(source.contains("let playPauseButtonPauseView = "), source)
        XCTAssertTrue(source.contains("let playPauseButtonPlayView = "), source)
        XCTAssertTrue(source.contains("let playPauseButtonView = app.element(id: AppID.playPauseButton)"), source)
        XCTAssertTrue(source.contains("let playPauseButtonResumeView = "), source)
        XCTAssertFalse(source.contains("View2"), source)
    }

    func testAnExpressionWithNoAccessorFallsBackToTheRecordedId() {
        XCTAssertNil(TestIdentifierNaming.mappedElementVariableBase(
            expression: #"prefix + "1440""#, elementType: nil, queriedElementType: nil
        ))
        XCTAssertEqual(
            TestIdentifierNaming.mappedElementVariableBase(
                expression: #".card(Section.featured, "a,b", 3)"#, elementType: "textField", queriedElementType: nil
            ),
            "cardFeaturedAB3Field"
        )
        XCTAssertEqual(TestIdentifierNaming.queriedElementType(in: "app.descendants(matching: .any)[x]"), nil)
        XCTAssertEqual(TestIdentifierNaming.queriedElementType(in: "app.descendants(matching: .cell)[x]"), "cell")
    }
}
