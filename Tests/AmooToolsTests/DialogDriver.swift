import AmooCore
@testable import AmooTools

/// A device showing one system dialog over a screen whose `account.sign_out` appears once it is answered.
actor DialogDriver: PlatformDriver {
    enum Dialog { case savePassword, accountVerification, appAlert, appAccountAlert, anr(String) }

    /// What the second hierarchy read meets, the one made just before a press.
    enum BeforePress { case sheetCloses, readFails }

    static let sheetHost = "com.apple.SafariViewService"
    static let alertHost = "com.apple.springboard"

    private let platform: Platform
    private var dialog: Dialog?
    private(set) var taps: [String] = []
    /// Presses the dialog ignores, as a sheet still sliding in does.
    private var droppedPresses: Int
    private var sheetButtonY: Double = 880
    /// The sheet shows only in a read of `sheetHost`; the app's tree is the application element alone.
    private let hosted: Bool
    private(set) var hostReads = 0
    private(set) var swipes = 0
    /// Every tap fails to send, as one into a window the companion cannot reach does.
    private let pressesFail: Bool
    /// The app's `account.sign_out` (and an app "Save" button) stay on screen above the dialog, as
    /// above a half sheet.
    private let appBehind: Bool
    /// The app's controls show only while the dialog is up, so a look after answering it misses.
    private let appLeavesWithDialog: Bool
    /// Full-screen reads that take longer than a dialog look's budget, as on a busy host.
    private var slowFullReads: Int
    /// The sheet shows only in a read of `sheetHost`, while the app's own reads (and its hierarchy) show
    /// the app intact without it: the link that shows the sheet in the app's tree is not there.
    private let sheetOnlyInHost: Bool
    /// Element swipes the companion reports missing before the element appears.
    private var swipeMissesBeforeFound: Int
    /// The sheet's host is in the foreground with nothing readable for this many reads of it, then the
    /// sheet shows: "Save Password?" on its way after a sign-in.
    private var sheetArrivesAfterHostReads: Int
    /// The sheet's host stays in the foreground and never shows a sheet.
    private let hostRunsWithoutSheet: Bool
    /// "Save Password?" arrives as a swipe is sent, so the swipe reports sent and lands on it.
    private var sheetArrivesWithSwipe: Bool
    /// State queries that still find the sheet's host in the foreground after its sheet was answered,
    /// as while the sheet animates away.
    private var hostLeavesAfterQueries: Int
    private(set) var hostQueriesAfterAnswer = 0
    private let beforePress: BeforePress?
    /// The hierarchy reports the sheet, and its buttons, under nodes marked invisible.
    private let wrapsSheetInHiddenNodes: Bool
    private var hierarchyReads = 0

    init(
        platform: Platform,
        dialog: Dialog?,
        droppedPresses: Int = 0,
        hosted: Bool = false,
        pressesFail: Bool = false,
        appBehind: Bool = false,
        appLeavesWithDialog: Bool = false,
        slowFullReads: Int = 0,
        sheetOnlyInHost: Bool = false,
        swipeMissesBeforeFound: Int = 0,
        sheetArrivesAfterHostReads: Int = 0,
        hostRunsWithoutSheet: Bool = false,
        sheetArrivesWithSwipe: Bool = false,
        hostLeavesAfterQueries: Int = 0,
        beforePress: BeforePress? = nil,
        wrapsSheetInHiddenNodes: Bool = false
    ) {
        self.platform = platform
        self.dialog = dialog
        self.droppedPresses = droppedPresses
        self.hosted = hosted
        self.pressesFail = pressesFail
        self.appBehind = appBehind
        self.appLeavesWithDialog = appLeavesWithDialog
        self.slowFullReads = slowFullReads
        self.sheetOnlyInHost = sheetOnlyInHost
        self.swipeMissesBeforeFound = swipeMissesBeforeFound
        self.sheetArrivesAfterHostReads = sheetArrivesAfterHostReads
        self.hostRunsWithoutSheet = hostRunsWithoutSheet
        self.sheetArrivesWithSwipe = sheetArrivesWithSwipe
        self.hostLeavesAfterQueries = hostLeavesAfterQueries
        self.beforePress = beforePress
        self.wrapsSheetInHiddenNodes = wrapsSheetInHiddenNodes
    }

    /// Safari's view service draws over the app from the background, which the companion reports as
    /// `suspended`.
    func appState(appID: String) async throws -> AppState {
        guard appID == Self.sheetHost else { return .notRunning }
        if dialog == nil, taps.contains("Not Now") {
            hostQueriesAfterAnswer += 1
            if hostLeavesAfterQueries > 0 {
                hostLeavesAfterQueries -= 1
                return .running
            }
        }
        if hostRunsWithoutSheet || (dialog == nil && sheetArrivesAfterHostReads > 0) {
            return .running
        }
        return dialog != nil && (hosted || sheetOnlyInHost) ? .suspended : .notRunning
    }

    /// What a read of `appID` shows: with `sheetOnlyInHost`, the sheet's host shows the sheet and the
    /// app shows the rest.
    private func read(_ selector: ElementSelector, appID: String?) -> [ElementInfo] {
        if case .accountVerification = dialog {
            // SpringBoard draws it: only a read of SpringBoard shows it, and the app stays as it was.
            let alert = dialogElements()
            return screen(selector).filter { alert.contains($0) == (appID == Self.alertHost) }
        }
        guard appID != Self.alertHost else { return [] }
        guard sheetOnlyInHost, dialog != nil else { return screen(selector) }
        let sheet = dialogElements()
        return screen(selector).filter { sheet.contains($0) == (appID == Self.sheetHost) }
    }

    func getViewHierarchy(appID: String?) async throws -> ViewNode {
        hierarchyReads += 1
        if hierarchyReads == 2 {
            switch beforePress {
            case .sheetCloses: dialog = nil
            case .readFails: throw AmooError.commandFailed(command: "getViewHierarchy", output: "unreadable")
            case nil: break
            }
        }
        var children = read(ElementSelector(), appID: appID).map { element in
            ViewNode(
                id: element.id,
                label: element.label,
                type: element.type,
                frame: element.frame,
                isEnabled: element.isEnabled,
                isVisible: element.isVisible
            )
        }
        if let index = children.firstIndex(where: { $0.type == .sheet || $0.type == .alert }) {
            let buttons = Array(children.dropFirst(index + 1))
            children.removeLast(buttons.count)
            children[index].children = buttons
            if wrapsSheetInHiddenNodes {
                children[index].children = [ViewNode(id: "", type: .other, isVisible: false, children: buttons)]
                children[index] = ViewNode(id: "", type: .other, isVisible: false, children: [children[index]])
            }
        }
        let window = Rect(x: 0, y: 0, width: 440, height: 956)
        return ViewNode(id: "app", label: "ExampleApp", frame: window, children: children)
    }

    /// Fails while a dialog is up, and reports an element it cannot find as the iOS companion does.
    func swipe(
        direction _: Direction,
        distance _: Double,
        duration _: Duration,
        element: ElementSelector?
    ) async throws {
        guard dialog == nil else {
            throw AmooError.commandFailed(command: "swipeInDirection", output: "swipe not sent")
        }
        if let element, screen(element).isEmpty || swipeMissesBeforeFound > 0 {
            swipeMissesBeforeFound -= 1
            throw AmooError.commandFailed(command: "swipeInDirection", output: "Element not found for swipe")
        }
        swipes += 1
        if sheetArrivesWithSwipe {
            sheetArrivesWithSwipe = false
            dialog = .savePassword
        }
    }

    func findElements(_ selector: ElementSelector) async throws -> [ElementInfo] {
        try await findElements(selector, appID: nil)
    }

    func findElements(_ selector: ElementSelector, appID: String?) async throws -> [ElementInfo] {
        if appID == Self.sheetHost {
            hostReads += 1
            if sheetArrivesAfterHostReads > 0 {
                sheetArrivesAfterHostReads -= 1
                if sheetArrivesAfterHostReads == 0 {
                    dialog = .savePassword
                }
            }
        }
        if selector == ElementSelector(), slowFullReads > 0 {
            slowFullReads -= 1
            try await Task.sleep(for: .milliseconds(2500))
        }
        guard hosted, dialog != nil else { return read(selector, appID: appID) }
        guard appID == Self.sheetHost else {
            return [
                Self.element("", "ExampleApp", .other, Rect(x: 0, y: 0, width: 440, height: 956)),
                Self.element("", "", .other, Rect(x: 0, y: 0, width: 440, height: 956))
            ].filter { element in selector.id.map { $0 == element.id } ?? true }
        }
        return screen(selector)
    }

    func waitForElement(_ selector: ElementSelector, timeout: AmooCore.Duration) async throws {
        guard try await !findElements(selector).isEmpty else {
            throw AmooError.timeout(operation: "waitForElement", duration: timeout)
        }
    }

    func deviceInfo() async throws -> DeviceInfo {
        DeviceInfo(id: "device", name: "Device", platform: platform, osVersion: "27", state: .booted)
    }

    func currentApp() async throws -> CurrentApp {
        let front = platform == .android && dialog != nil ? "android" : "com.exampleapp.android.qa"
        return CurrentApp(bundleID: front, targetBundleID: "com.exampleapp.android.qa")
    }

    /// Everything on screen, the dialog included.
    private func screen(_ selector: ElementSelector) -> [ElementInfo] {
        var all = dialogElements()
        let appShown = appLeavesWithDialog ? dialog != nil : dialog == nil || appBehind
        if appShown {
            let frame = Rect(x: 20, y: 300, width: 400, height: 50)
            let signOut = Self.element("account.sign_out", "Sign out", .button, frame)
            all.insert(signOut, at: 0)
        }
        if appShown, appBehind {
            let frame = Rect(x: 20, y: 200, width: 400, height: 50)
            all.insert(Self.element("account.save", "Save", .button, frame), at: 0)
        }
        return all.filter { element in
            (selector.id.map { $0 == element.id } ?? true) && (selector.label.map { $0 == element.label } ?? true)
        }
    }

    /// The dialog's own elements; none when it is not up.
    private func dialogElements() -> [ElementInfo] {
        var all: [ElementInfo] = []
        switch dialog {
        case .savePassword:
            all = [
                Self.element("", "Save Password?", .sheet, Rect(x: 0, y: 500, width: 440, height: 456)),
                Self.element("", "Not Now", .button, Rect(x: 20, y: sheetButtonY, width: 180, height: 50)),
                Self.element("", "Save", .button, Rect(x: 240, y: 880, width: 180, height: 50))
            ]
        case .accountVerification:
            all = [
                Self.element("", "Apple Account Verification", .alert, Rect(x: 60, y: 380, width: 320, height: 200)),
                Self.element("", "Not Now", .button, Rect(x: 60, y: 520, width: 160, height: 50)),
                Self.element("", "Settings", .button, Rect(x: 220, y: 520, width: 160, height: 50))
            ]
        case .appAlert:
            all = [
                Self.element("", "Discard changes?", .alert, Rect(x: 60, y: 380, width: 320, height: 200)),
                Self.element("", "Cancel", .button, Rect(x: 60, y: 520, width: 160, height: 50)),
                Self.element("", "Discard", .button, Rect(x: 220, y: 520, width: 160, height: 50))
            ]
        case .appAccountAlert:
            all = [
                Self.element("", "Apple Account Verification", .alert, Rect(x: 60, y: 380, width: 320, height: 200)),
                Self.element("", "Not Now", .button, Rect(x: 60, y: 520, width: 160, height: 50))
            ]
        case let .anr(title):
            all = [
                Self.element("alertTitle", title, .staticText, Rect(x: 40, y: 400, width: 360, height: 40)),
                Self.element("aerr_close", "Close app", .button, Rect(x: 40, y: 460, width: 360, height: 48)),
                Self.element("aerr_wait", "Wait", .button, Rect(x: 40, y: 520, width: 360, height: 48))
            ]
        case nil:
            all = []
        }
        return all
    }

    private static func element(_ id: String, _ label: String, _ type: ElementType, _ frame: Rect) -> ElementInfo {
        ElementInfo(id: id, label: label, type: type, frame: frame)
    }

    func tap(at point: Point) async throws {
        guard !pressesFail else {
            throw AmooError.commandFailed(command: "tap", output: "tap not sent")
        }
        let labels = screen(ElementSelector()).filter { element in
            guard let frame = element.frame, element.type == .button else { return false }
            return (frame.x ... frame.x + frame.width).contains(point.x)
                && (frame.y ... frame.y + frame.height).contains(point.y)
        }.map(\.label)
        taps += labels
        guard droppedPresses == 0 else {
            droppedPresses -= 1
            sheetButtonY = 800
            return
        }
        dialog = nil
    }
}
