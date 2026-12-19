import AmooCore

extension DriverToolExecutor {
    func executeAdaptiveDevice(
        arguments: [String: String],
        driver: any PlatformDriver
    ) async throws -> ToolResult {
        guard let raw = arguments["preset"], let preset = DisplayPreset(rawValue: raw) else {
            throw ToolExecutionError(code: "invalid_argument", message: "preset must be phone, unfolded, or tablet")
        }
        let observed = try await driver.setDisplayPreset(preset)
        var fields = await deviceObservation(driver: driver)
        fields.merge([
            "preset": .string(raw), "verified": .bool(true),
            "width_pixels": .int(observed.widthPixels), "height_pixels": .int(observed.heightPixels),
            "density_dpi": .int(observed.densityDPI), "postcondition_verified": .bool(false),
            "outcome_status": .string("inconclusive")
        ], uniquingKeysWith: { _, value in value })
        return ToolResult(
            content: "Display preset verified: \(raw), \(observed.widthPixels)x\(observed.heightPixels) pixels,"
                + " \(observed.densityDPI) dpi. Re-query elements after resizing.",
            structuredContent: .object(fields)
        )
    }
}
