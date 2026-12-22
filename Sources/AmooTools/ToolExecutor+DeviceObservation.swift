import AmooCore

extension DriverToolExecutor {
    /// Bounded device facts observed together after a display transition or capture.
    /// `screen_state` is `unsupported` on a driver with no way to read it (iOS and macOS), and `unknown`
    /// when a driver that has one could not.
    /// `geometry` reported with a capture skips the separate geometry call (on iOS another full capture).
    func deviceObservation(driver: any PlatformDriver, geometry known: ScreenSize? = nil) async -> [String: Value] {
        let deadline = ContinuousClock.now + .seconds(3)
        async let state = try? OperationDeadline.read(until: deadline) { try await driver.screenState() }
        async let app = try? OperationDeadline.read(until: deadline) { try await driver.currentApp() }
        async let geometry = known == nil
            ? try? OperationDeadline.read(until: deadline) { try await driver.screenGeometry() } : known
        let (screenState, currentApp, screen) = await (state, app, geometry)
        var fields: [String: Value] = [
            "screen_state": .string(screenState?.rawValue ?? (driver.canReadScreenState ? "unknown" : "unsupported")),
            "foreground_app_id": .string(currentApp?.bundleID ?? "unknown"),
            "target_app_id": .string(currentApp?.targetBundleID ?? "unknown")
        ]
        if let screen {
            fields["viewport"] = .object([
                "width_pixels": .double(screen.widthPixels), "height_pixels": .double(screen.heightPixels),
                "width_points": .double(screen.widthPoints), "height_points": .double(screen.heightPoints),
                "scale": .double(screen.scale)
            ])
        }
        return fields
    }
}
