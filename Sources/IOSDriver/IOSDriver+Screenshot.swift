import AmooCore

public extension IOSDriver {
    /// Prefers the companion (XCUIScreen), which also scales and encodes on the device — simctl
    /// screenshot can time out while XCUITest is active and always returns native pixels.
    ///
    /// With background input on a Mac, the host captures the app's own windows instead, since the
    /// companion's display capture shows whatever covers them.
    func takeScreenshot(_ options: ScreenshotRequestOptions) async throws -> ScreenshotData {
        if let input = macBackground {
            do {
                if let appID = await macBackgroundAppID() {
                    return try await input.screenshot(appID: appID, options: options)
                }
                DriverNotes.add("take_screenshot captured the whole display: no app is bound to the session.")
            } catch {
                Self.macLogger.error(
                    "Background screenshot failed",
                    error: error,
                    context: "feature=macos-background action=screenshot"
                )
                DriverNotes.add("take_screenshot captured the whole display, other windows included: \(error).")
            }
        }
        do {
            return try await companion.takeScreenshot(options: options)
        } catch {
            return try await Self.hostScreenshot(
                backend: backend,
                device: deviceID,
                format: options.format,
                after: error
            )
        }
    }
}
