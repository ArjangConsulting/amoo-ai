import StudioProtocol

/// `codeStyle.typedLookups`: a lookup whose type the run proved queries that type (`app.buttons`), so
/// the element's name and the query that finds it agree.
extension XCUITestEmitter {
    /// One `XCUIElement.ElementType`, as a typed lookup spells it.
    struct TypedQuery: Equatable {
        /// The case name: `button`, `searchField`.
        let elementType: String
        /// The `XCUIElementTypeQueryProvider` property: `buttons`, `searchFields`.
        let property: String
    }

    /// The typed query for the element `operation` acts on through `idKey`, or `nil` when the context
    /// does not ask for one or the run did not prove the type. Only the operation's own target has a
    /// recorded type, so a drag's destination (`to_id`) and a `parent_id` stay untyped.
    static func typedQuery(
        _ operation: StudioToolOperation,
        context: StudioTestContext?,
        idKey: String
    ) -> TypedQuery? {
        guard context?.codeStyle?.typedLookups == true, ["id", "element_id"].contains(idKey) else { return nil }
        if let toolkit = operation.arguments["toolkit_type"], let property = queryProperties[toolkit] {
            return TypedQuery(elementType: toolkit, property: property)
        }
        guard let recorded = operation.arguments["element_type"], singleToolkitTypes.contains(recorded),
              let property = queryProperties[recorded] else { return nil }
        return TypedQuery(elementType: recorded, property: property)
    }

    /// `operation` as its element's name should read it: under a typed lookup, with the type the query
    /// checks as its `element_type`, so a link found with `app.links` is named for a link.
    static func namedAsTyped(_ operation: StudioToolOperation, context: StudioTestContext?, idKey: String)
        -> StudioToolOperation {
        guard let typed = typedQuery(operation, context: context, idKey: idKey) else { return operation }
        var arguments = operation.arguments
        arguments["element_type"] = typed.elementType
        return StudioToolOperation(id: operation.id, tool: operation.tool, arguments: arguments)
    }

    /// amoo element types that stand for one XCUITest type each. `button` also covers links, keys,
    /// menu items and tabs, `textField` search fields and text views, `switch` toggles, `picker`
    /// segmented controls, wheels and date pickers, and `image` icons, so those need `toolkit_type`.
    private static let singleToolkitTypes: Set<String> = [
        "staticText", "secureTextField", "cell", "scrollView", "table", "collectionView",
        "navigationBar", "tabBar", "slider", "alert", "sheet", "webView"
    ]

    /// `XCUIElement.ElementType` case names to their query property.
    private static let queryProperties: [String: String] = [
        "button": "buttons", "link": "links", "key": "keys", "menuItem": "menuItems", "tab": "tabs",
        "radioButton": "radioButtons", "checkBox": "checkBoxes", "popUpButton": "popUpButtons",
        "menuButton": "menuButtons", "toolbarButton": "toolbarButtons",
        "textField": "textFields", "searchField": "searchFields", "textView": "textViews",
        "secureTextField": "secureTextFields", "staticText": "staticTexts",
        "image": "images", "icon": "icons", "cell": "cells",
        "scrollView": "scrollViews", "table": "tables", "collectionView": "collectionViews",
        "navigationBar": "navigationBars", "tabBar": "tabBars", "toolbar": "toolbars",
        "switch": "switches", "toggle": "toggles", "slider": "sliders", "stepper": "steppers",
        "segmentedControl": "segmentedControls", "picker": "pickers", "pickerWheel": "pickerWheels",
        "datePicker": "datePickers", "alert": "alerts", "sheet": "sheets", "webView": "webViews",
        "progressIndicator": "progressIndicators", "activityIndicator": "activityIndicators",
        "pageIndicator": "pageIndicators", "map": "maps", "window": "windows"
    ]
}
