import AmooCore
import StudioProtocol
@testable import TestCodeGenerator
import XCTest

/// A context's `elementNaming` sets the type suffix of generated XCUITest element variables, and its
/// `dismissKeyboardHelper` replaces the generated keyboard dismissal in every emitter.
final class ElementNamingContextTests: XCTestCase {
    private func makeTest(
        _ operations: [StudioToolOperation],
        platform: Platform = .ios,
        context: StudioTestContext?
    ) -> StudioAuthoredTest {
        StudioAuthoredTest(
            formatVersion: 1,
            name: "Naming",
            description: "",
            platform: platform,
            steps: [],
            testContext: context,
            compiledPlan: .init(compiler: "test", compilerVersion: "1", toolOperations: operations)
        )
    }

    private func names(_ operations: [StudioToolOperation], naming: StudioTestContext.ElementNaming?) throws -> String {
        try XCUITestEmitter().generate(makeTest(operations, context: StudioTestContext(elementNaming: naming))).source
    }

    private let typed: [StudioToolOperation] = [
        .init(id: "1", tool: "set_text", arguments: ["id": "email", "element_type": "textField", "value": "a"]),
        .init(id: "2", tool: "assert_visible", arguments: ["label": "Welcome", "element_type": "staticText"]),
        .init(id: "3", tool: "tap_element", arguments: ["label": "Instead"]),
        .init(id: "4", tool: "tap_element", arguments: ["id": "app.tab.tasks", "element_type": "button"])
    ]

    func testWithoutElementNamingNamesKeepTheirDefaultSuffixes() throws {
        let source = try names(typed, naming: nil)
        for name in ["let emailField = ", "let welcomeLabel = ", "let instead = ", "let tasksTab = "] {
            XCTAssertTrue(source.contains(name), "\(name)\n\(source)")
        }
    }

    func testSuffixesReplaceTheDefaultForTheirTypeAndAnIdRoleStillWins() throws {
        let naming = StudioTestContext.ElementNaming(
            suffixes: ["textField": "TextField", "staticText": "Text", "button": "Button"]
        )
        let source = try names(typed, naming: naming)
        for name in ["let emailTextField = ", "let welcomeText = ", "let instead = ", "let tasksTab = "] {
            XCTAssertTrue(source.contains(name), "\(name)\n\(source)")
        }
    }

    func testAlwaysSuffixGivesEveryNameOneFromTheQueryOrTheFallback() throws {
        let always = try names(typed, naming: StudioTestContext.ElementNaming(alwaysSuffix: true))
        XCTAssertTrue(always.contains("let insteadView = "), always)
        XCTAssertTrue(always.contains("let emailField = "), always)

        let fallback = try names(
            typed,
            naming: StudioTestContext.ElementNaming(alwaysSuffix: true, fallbackSuffix: "Element")
        )
        XCTAssertTrue(fallback.contains("let insteadElement = "), fallback)
        try CompileVerification.verifySwiftCompiles(fallback)
    }

    /// A consumer-shaped context: suffixes for the common types, always suffixed, `View` otherwise.
    private let consumer = StudioTestContext.ElementNaming(
        suffixes: [
            "button": "Button", "textField": "TextField", "secureTextField": "SecureTextField",
            "staticText": "Text", "switch": "Switch", "slider": "Slider", "scrollView": "ScrollView",
            "tabBar": "TabBar"
        ],
        alwaysSuffix: true,
        fallbackSuffix: "View"
    )

    func testANameEndingInARoleWordTakesNoFallbackAndIsRespelledByTheSuffixes() {
        let expected = [
            "app.toolbar.searchButton": "searchButton",
            "appToolbarSearchButton": "appToolbarSearchButton",
            "app.toolbar.searchField": "searchTextField",
            "app.form.emailTextField": "emailTextField",
            "app.settings.wifiToggle": "wifiSwitch",
            "app.sign_in.password_field": "passwordTextField",
            "app.home.feed": "feedView"
        ]
        for (id, name) in expected {
            XCTAssertEqual(TestIdentifierNaming.elementVariableBase(id: id, naming: consumer), name, id)
        }
        XCTAssertEqual(TestIdentifierNaming.elementVariableBase(id: "app.toolbar.searchField"), "searchField")
    }

    func testMappedNamesFollowTheSameRule() {
        let mapped = { (expression: String, naming: StudioTestContext.ElementNaming?) in
            TestIdentifierNaming.mappedElementVariableBase(
                expression: expression, elementType: nil, queriedElementType: nil, naming: naming
            )
        }
        XCTAssertEqual(mapped("AppID.Toolbar.searchButton", consumer), "searchButton")
        XCTAssertEqual(mapped("AppID.searchField", consumer), "searchTextField")
        XCTAssertEqual(mapped("AppID.home", consumer), "homeView")
        XCTAssertEqual(mapped("AppID.searchField", nil), "searchField")
    }

    func testAConsumerContextNamesIdAuthoredStepsWithoutDoubling() throws {
        let source = try names([
            .init(id: "1", tool: "tap_element", arguments: ["id": "app.toolbar.searchButton"]),
            .init(id: "2", tool: "assert_visible", arguments: ["id": "app.home.feed"])
        ], naming: consumer)
        XCTAssertTrue(source.contains("let searchButton = "), source)
        XCTAssertTrue(source.contains("let feedView = "), source)
        XCTAssertFalse(source.contains("searchButtonView"), source)
    }

    /// With no recorded type, a text step's own lookup takes the type it implies (a secure field for
    /// a credential). A lookup an earlier wait declared keeps that name: the fill reuses it.
    func testATextStepTypesItsOwnLookupOnly() throws {
        let source = try names([
            .init(id: "1", tool: "wait_for_element", arguments: ["id": "app.toolbar.search"]),
            .init(id: "2", tool: "set_text", arguments: ["id": "app.toolbar.search", "value": "a"]),
            .init(id: "3", tool: "set_text", arguments: ["id": "app.toolbar.query", "value": "b"]),
            .init(id: "4", tool: "set_text", arguments: [
                "id": "app.login.password", "value": "{{password}}", "credential": "qa#password"
            ])
        ], naming: consumer)
        XCTAssertTrue(source.contains("let searchView = "), source)
        XCTAssertTrue(source.contains("replaceText(in: searchView, "), source)
        XCTAssertTrue(source.contains("let queryTextField = "), source)
        XCTAssertTrue(source.contains("let passwordSecureTextField = "), source)
        XCTAssertFalse(source.contains("searchView2"), source)

        let recorded = StudioToolOperation(
            id: "1", tool: "set_text", arguments: ["id": "app.search", "value": "a", "element_type": "searchField"]
        )
        XCTAssertEqual(TestIdentifierNaming.elementType(of: recorded), "searchField")
    }

    /// A tap's `expect_id` postcondition (a first-match wait) on the field a later fill types into:
    /// the wait is written inline, so the fill's lookup alone holds the one name, and the implied text
    /// field type respells the id's `Field` rather than doubling it.
    func testAnExpectationWaitOnTheFieldAFillUsesLeavesTheFieldOneName() throws {
        let operations: [StudioToolOperation] = [
            .init(id: "1", tool: "tap_element", arguments: ["id": "app.toolbar.searchButton"]),
            .init(id: "2", tool: "assert_visible", arguments: [
                "id": "app.toolbar.searchField", "first": "true", "timeout_ms": "15000"
            ]),
            .init(id: "3", tool: "set_text", arguments: ["id": "app.toolbar.searchField", "value": "milk"])
        ]
        let unmapped = try names(operations, naming: consumer)
        XCTAssertTrue(unmapped.contains(
            #"waitForHittability(app.descendants(matching: .any).matching(identifier: "app.toolbar.searchField")"#
                + ".firstMatch,"
                + #" named: "searchTextField""#
        ), unmapped)
        XCTAssertTrue(unmapped.contains("let searchTextField = textInput("), unmapped)
        XCTAssertTrue(unmapped.contains("replaceText(in: searchTextField, "), unmapped)
        XCTAssertFalse(unmapped.contains("searchTextField2"), unmapped)
        XCTAssertFalse(unmapped.contains("FieldTextField"), unmapped)

        let context = StudioTestContext(
            selectorExpressions: ["app.toolbar.searchField": "AppID.Toolbar.searchField"],
            elementNaming: consumer
        )
        let mapped = try XCUITestEmitter().generate(makeTest(operations, context: context)).source
        XCTAssertTrue(mapped.contains("let searchTextField = textInput("), mapped)
        XCTAssertTrue(mapped.contains(#"named: "searchTextField""#), mapped)
        XCTAssertFalse(mapped.contains("searchTextField2"), mapped)
        XCTAssertFalse(mapped.contains("FieldTextField"), mapped)
        try CompileVerification.verifySwiftCompiles(unmapped)
    }

    // MARK: - dismissKeyboardHelper

    private let dismissals: [StudioToolOperation] = [
        .init(id: "1", tool: "dismiss_keyboard", arguments: [:]),
        .init(id: "2", tool: "dismiss_keyboard", arguments: ["method": "return"])
    ]

    private func bound(_ template: String) -> StudioTestContext {
        StudioTestContext(dismissKeyboardHelper: template)
    }

    func testABoundKeyboardCallReplacesTheGeneratedOneInEveryEmitterAndNothingIsPasted() throws {
        let context = bound("dismissKeyboard({{method}})")
        let ios = try XCUITestEmitter().generate(makeTest(dismissals, context: context)).source
        let views = try EspressoEmitter().generate(makeTest(dismissals, platform: .android, context: context)).source
        let compose = try ComposeEspressoEmitter()
            .generate(makeTest(dismissals, platform: .android, context: context)).source

        for source in [ios, views, compose] {
            XCTAssertTrue(source.contains(#"dismissKeyboard("hide")"#), source)
            XCTAssertTrue(source.contains(#"dismissKeyboard("return")"#), source)
            XCTAssertFalse(source.contains("closeSoftKeyboard"), source)
            XCTAssertFalse(source.contains("performImeAction"), source)
        }
        XCTAssertFalse(ios.contains("func dismissKeyboard("), ios)
        XCTAssertFalse(ios.contains("func keyboardIsShown("), ios)
    }

    func testUsingReturnKeyFillsABoolLiteral() throws {
        let ios = try XCUITestEmitter()
            .generate(makeTest(dismissals, context: bound("hideKeyboard(submit: {{usingReturnKey}})"))).source
        XCTAssertTrue(ios.contains("hideKeyboard(submit: false)"), ios)
        XCTAssertTrue(ios.contains("hideKeyboard(submit: true)"), ios)
    }

    func testATemplateThatCannotPressReturnIsRefusedForAReturnStepOnly() throws {
        let hideOnly = try XCUITestEmitter()
            .generate(makeTest(Array(dismissals.prefix(1)), context: bound("hideKeyboard()"))).source
        XCTAssertTrue(hideOnly.contains("hideKeyboard()"), hideOnly)

        XCTAssertThrowsError(try XCUITestEmitter().generate(makeTest(dismissals, context: bound("hideKeyboard()")))) {
            XCTAssertTrue("\($0)".contains("dismissKeyboardHelper"), "\($0)")
        }
    }

    func testAnUnknownPlaceholderIsRefused() {
        XCTAssertThrowsError(
            try EspressoEmitter().generate(makeTest(dismissals, platform: .android, context: bound("hide({{mode}})")))
        ) {
            XCTAssertTrue("\($0)".contains("{{mode}}"), "\($0)")
        }
    }
}
