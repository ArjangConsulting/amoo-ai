import AmooCore
import Foundation

/// Warming a companion, listing devices and listing a device's apps.
extension DriverToolExecutor {
    // MARK: - Companion lifecycle

    func executeCompanionWarm(arguments: [String: String]) async throws -> ToolResult {
        guard let manager = sessionManager else {
            return .error(ToolCatalog.longLivedOnlyMessage)
        }
        let platformRaw = arguments["platform"] ?? defaultPlatform?.rawValue ?? "ios"
        guard let platform = Platform(rawValue: platformRaw.lowercased()) else {
            return .error("Unknown platform '\(platformRaw)'. Expected 'ios', 'android' or 'macos'.")
        }
        do {
            let status = try await manager.warmCompanion(
                platform: platform,
                deviceHint: arguments["device_hint"],
                appID: arguments["app_id"]
            )
            return .success(status, structuredContent: .object(["status": .string(status)]))
        } catch {
            return .error("companion_warm failed: \(error)")
        }
    }

    // MARK: - Device discovery / app inventory

    func executeListDevices(arguments: [String: String]) async throws -> ToolResult {
        guard let manager = sessionManager else {
            return .error("Session management not configured. Device discovery requires it.")
        }
        let platformFilter: Platform?
        if let raw = arguments["platform"] {
            guard let parsed = Platform(rawValue: raw.lowercased()) else {
                return .error("Unknown platform '\(raw)'. Expected 'ios', 'android' or 'macos'.")
            }
            platformFilter = parsed
        } else {
            platformFilter = nil
        }

        let includeOffline = boolArgument(arguments["include_offline"]) ?? false
        let devices = try await manager.listAvailableDevices(
            platform: platformFilter,
            includeOffline: includeOffline
        )
        var rows: [Value] = []
        var lines: [String] = []
        let leases = await manager.deviceLeases()
        for device in devices {
            let lease = leases[device.id]
            var row: [String: Value] = [
                "id": .string(device.id), "name": .string(device.name),
                "platform": .string(device.platform.rawValue), "os_version": .string(device.osVersion),
                "state": .string(device.state.rawValue)
            ]
            row["lease"] = try lease.map(Value.init)
            rows.append(.object(row))
            let owner = lease.map { " owner=\($0.owner) expires=\($0.expiresAt ?? "session end")" } ?? " free"
            let status = "\(device.name) (\(device.id)) — \(device.state.rawValue)"
            lines.append("[\(device.platform.rawValue)] \(status)\(owner)")
        }
        let text = lines.isEmpty ? "No devices found." : lines.joined(separator: "\n")
        return .success(text, structuredContent: .object(["devices": .array(rows)]))
    }

    func formatListApps(_ apps: [AppInfo], arguments: [String: String] = [:]) throws -> ToolResult {
        var rows: [Value] = []
        var lines: [String] = []
        let page = try QueryPage(arguments)
        for app in apps.dropFirst(page.offset).prefix(page.limit) {
            var fields: [String: Value] = ["app_id": .string(app.appID)]
            if let name = app.name {
                fields["name"] = .string(name)
            }
            if let version = app.version {
                fields["version"] = .string(version)
            }
            rows.append(.object(fields))
            let suffix = [app.name, app.version].compactMap(\.self).joined(separator: " ")
            lines.append(suffix.isEmpty ? app.appID : "\(app.appID) — \(suffix)")
        }
        let text = lines.isEmpty ? "No installed apps reported." : lines.joined(separator: "\n")
        return .success(
            text,
            structuredContent: paginationFields(key: "apps", rows: rows, total: apps.count, page: page)
        )
    }
}
