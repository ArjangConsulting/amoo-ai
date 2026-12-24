import XCTest

extension XCUIElement.ElementType {
    /// The exact type's name, as `XCUIElementTypeQueryProvider` spells its query in the singular
    /// (`searchField` for `app.searchFields`), for a generated test whose lookup is typed. `nil` for a
    /// type a generated query has no use for; `amooTypeName` still classifies it.
    var toolkitName: String? {
        Self.toolkitNames[self]
    }

    private static let toolkitNames: [Self: String] = [
        .button: "button", .link: "link", .key: "key", .menuItem: "menuItem", .tab: "tab",
        .radioButton: "radioButton", .checkBox: "checkBox", .popUpButton: "popUpButton",
        .menuButton: "menuButton", .toolbarButton: "toolbarButton",
        .textField: "textField", .searchField: "searchField", .textView: "textView",
        .secureTextField: "secureTextField", .staticText: "staticText",
        .image: "image", .icon: "icon", .cell: "cell",
        .scrollView: "scrollView", .table: "table", .collectionView: "collectionView",
        .navigationBar: "navigationBar", .tabBar: "tabBar", .toolbar: "toolbar",
        .switch: "switch", .toggle: "toggle", .slider: "slider", .stepper: "stepper",
        .segmentedControl: "segmentedControl", .picker: "picker", .pickerWheel: "pickerWheel",
        .datePicker: "datePicker", .alert: "alert", .sheet: "sheet", .webView: "webView",
        .progressIndicator: "progressIndicator", .activityIndicator: "activityIndicator",
        .pageIndicator: "pageIndicator", .map: "map", .window: "window"
    ]
}
