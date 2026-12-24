import AmooCore

extension DriverToolExecutor {
    /// Uninstalls `appID`. An app that is not there to begin with is what the caller asked for, so a reset
    /// that uninstalls before it installs works on a fresh device. Android's `adb uninstall` fails for one.
    func executeUninstall(driver: any PlatformDriver, appID: String) async throws -> ToolResult {
        do {
            try await driver.uninstallApp(appID: appID)
        } catch {
            // Only a list that can be read, and lacks the app, makes the failure harmless.
            guard let apps = try? await driver.listApps(), !apps.contains(where: { $0.appID == appID }) else {
                throw error
            }
            return .success("App not installed, nothing to uninstall: \(appID)")
        }
        return .success("App uninstalled: \(appID)")
    }
}
