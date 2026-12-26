import Foundation

/// The `environment` tool argument shared by live launches and recorded plans.
public enum AppLaunchEnvironment {
    public static func parse(_ raw: String?) -> [String: String] {
        guard let raw, !raw.isEmpty else { return [:] }
        let separator: Character = raw.contains("\n") ? "\n" : ","
        var result: [String: String] = [:]
        for pair in raw.split(separator: separator) {
            let trimmed = pair.trimmingCharacters(in: .whitespaces)
            if let equals = trimmed.firstIndex(of: "=") {
                let key = String(trimmed[..<equals]).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty {
                    result[key] = String(trimmed[trimmed.index(after: equals)...])
                }
            }
        }
        return result
    }
}

/// The `launch_args` tool argument shared by live launches and recorded plans.
public enum AppLaunchArguments {
    /// One argument per line when `raw` holds a newline, so an argument may contain a comma;
    /// otherwise comma-separated.
    public static func parse(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        let separator: Character = raw.contains("\n") ? "\n" : ","
        return raw.split(separator: separator).map(String.init)
    }

    /// The `launch_args` value that ``parse(_:)`` reads back as `arguments`.
    public static func joined(_ arguments: [String]) -> String {
        guard arguments.contains(where: { $0.contains(",") }) else { return arguments.joined(separator: ",") }
        // The trailing newline keeps a single argument from being split at its commas.
        return arguments.map { $0 + "\n" }.joined()
    }
}

/// A launch operation that states whether it guarantees a fresh process.
public protocol AppLaunchReporting: Sendable {
    func launchAppWithReceipt(
        appID: String, arguments: [String], environment: [String: String]
    ) async throws -> AppLaunchReceipt
}

/// Provider assertion promises, available without reading device state.
public protocol InspectionCapabilityProviding: Sendable {
    func inspectionCapabilities() async -> InspectionCapabilities
}

public extension AppManagement {
    /// Providers that cannot guarantee a new process must report unknown delivery.
    func launchAppWithReceipt(
        appID: String, arguments: [String], environment: [String: String]
    ) async throws -> AppLaunchReceipt {
        try await launchApp(appID: appID, arguments: arguments, environment: environment)
        return AppLaunchReceipt(
            appID: appID,
            freshProcess: nil,
            environmentDelivery: "unknown",
            environmentKeys: Array(environment.keys),
            argumentsDelivery: "unknown",
            argumentCount: arguments.count
        )
    }
}

public extension PlatformDriver {
    func inspectionCapabilities() async -> InspectionCapabilities {
        InspectionCapabilities()
    }
}
