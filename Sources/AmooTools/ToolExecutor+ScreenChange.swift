import AmooCore

extension DriverToolExecutor {
    /// Names what the screen shows now when a tap whose expectation was not met brought up identifiers
    /// that were not there before, such as another sheet's. `nil` when it did not, or nothing can be told.
    func screenChangeNote(_ context: TapOutcomeContext, driver: any PlatformDriver) async -> String? {
        guard let before = context.hierarchyBefore else { return nil }
        let appID = context.appID
        let now = await Self.withinBudget(milliseconds: 2000) {
            try? await driver.getViewHierarchy(appID: appID)
        }
        return now.flatMap { Self.screenChangeNote(before: before, now: $0) }
    }

    static func screenChangeNote(before: ViewNode, now: ViewNode) -> String? {
        func identifiers(_ node: ViewNode) -> [String] {
            (node.isVisible && !node.id.isEmpty ? [node.id] : []) + node.children.flatMap(identifiers)
        }
        var seen = Set(identifiers(before))
        let new = identifiers(now).filter { seen.insert($0).inserted }
        guard !new.isEmpty else { return nil }
        let more = new.count > 8 ? " (+\(new.count - 8) more)" : ""
        return " The screen changed after the tap; identifiers now on screen that were not before: "
            + new.prefix(8).joined(separator: ", ") + more + "."
    }
}
