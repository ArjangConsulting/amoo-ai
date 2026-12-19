import AmooCore
import AmooTools
import Foundation
import MobileDevices

/// Checks that answer without a companion: argument names, `device_boot device_hint=…`, and runtimes.
/// `nil` means proceed.
func devicePreflight(
    _ options: DeviceCommandOptions,
    discoverDevices: (Platform?, Bool) async throws -> [DeviceInfo] = discoverCommandDevices
) async -> CLIResult? {
    if let invalid = ToolCatalog.validateArguments(tool: options.tool, arguments: options.arguments) {
        return deviceCommandResult(
            options: options, content: invalid.content, verdict: .fail, structured: invalid.structuredContent
        )
    }
    if options.tool == "list_devices" {
        return await runDeviceDiscovery(options: options, discover: discoverDevices)
    }
    // `device_hint` resolution (AVD names, simulator names) lives in the CLI's bootstrapper, which
    // `amoo device` has no session manager for; without this the hint was silently ignored and
    // `driver.boot()` returned whatever device was first.
    if options.tool == "device_boot", let hint = options.arguments["device_hint"], !hint.isEmpty {
        return await runDeviceBootHint(options: options, hint: hint)
    }
    do {
        let store = DeviceRuntimeStore()
        try enforceDeviceAccess(
            deviceID: options.deviceID,
            runtime: presentedRuntime(flag: options.runtimeID, store: store),
            store: store
        )
    } catch {
        return deviceAccessRefusal(options: options, error: error)
    }
    return nil
}

/// Resolves the runtime's endpoint into `options`, then runs the preflight checks; a failure is the
/// finished result to print.
func prepareDeviceCommand(_ options: DeviceCommandOptions) async -> DeviceCommandPreparation {
    if ToolCatalog.longLivedOnlyTools.contains(options.tool) {
        return .finished(deviceCommandResult(
            options: options, content: ToolCatalog.longLivedOnlyMessage, verdict: .fail, structured: nil
        ))
    }
    switch options.applyingRuntime() {
    case let .failure(error):
        return .finished(deviceAccessRefusal(options: options, error: error))
    case let .success(adopted):
        if let early = await devicePreflight(adopted) {
            return .finished(early)
        }
        return .ready(adopted)
    }
}

enum DeviceCommandPreparation {
    case ready(DeviceCommandOptions)
    case finished(CLIResult)
}

func deviceAccessRefusal(options: DeviceCommandOptions, error: Error) -> CLIResult {
    var refused = deviceCommandResult(options: options, content: "\(error)", verdict: .fail, structured: nil)
    refused.exitCode = 3
    return refused
}

private func runDeviceBootHint(options: DeviceCommandOptions, hint: String) async -> CLIResult {
    let bootstrapper = DefaultSessionBootstrapper(
        iOSCompanionManager: CompanionManager(),
        androidCompanionManager: AndroidCompanionManager()
    )
    do {
        let info = try await bootstrapper.bootDevice(hint: hint, platform: options.platform)
        return deviceCommandResult(
            options: options,
            content: "Device booted and verified: \(info.name) (\(info.id))",
            verdict: .pass,
            structured: .object(["verified": .bool(true), "device_id": .string(info.id)])
        )
    } catch {
        return deviceCommandResult(
            options: options,
            content: "device_boot failed: \(error)",
            verdict: .fail,
            structured: nil
        )
    }
}

extension DeviceCommandOptions {
    /// Fills the port and device from the presented runtime (`--runtime-id` / `AMOO_RUNTIME_ID`), so a runtime id
    /// alone reaches the companion `amoo env up` started. An explicit `--port` / `--device` wins, and so does
    /// an explicit `--platform`; without one, the runtime's platform is used instead of the iOS default.
    /// An unknown, expired or mismatched runtime passed with the flag is an error, and so is a stale
    /// `AMOO_RUNTIME_ID`: the call would otherwise run against whatever device is booted.
    /// `enforceDeviceAccess` still refuses a device another session holds.
    func applyingRuntime(
        store: DeviceRuntimeStore = DeviceRuntimeStore(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Result<Self, DeviceAccessError> {
        let presented: String
        do {
            guard let found = try presentedRuntime(flag: runtimeID, environment: environment, store: store) else {
                return .success(self)
            }
            presented = found
        } catch let error as DeviceAccessError {
            return .failure(error)
        } catch {
            return .failure(.unknownRuntime(runtimeID ?? ""))
        }
        guard let held = store.runtime(id: presented) else {
            return .failure(.unknownRuntime(presented))
        }
        var adopted = self
        if platformIsDefault, held.amooPlatform != platform {
            adopted.platform = held.amooPlatform
            adopted.platformIsDefault = false
            // An explicit `--port` is never replaced; only the iOS default it was parsed with is.
            if portIsDefault {
                adopted.port = defaultPort(for: held.amooPlatform)
            }
        }
        guard held.amooPlatform == adopted.platform else {
            return .failure(.wrongPlatform(held, requested: platform))
        }
        if portIsDefault, let port = held.port {
            adopted.port = port
            adopted.portIsDefault = false
        }
        // iOS parsing turns an omitted `--device` into "booted".
        if adopted.deviceID == nil || adopted.deviceID == "booted" {
            adopted.deviceID = held.deviceID
        }
        adopted.runID = held.runID
        adopted.screenshotCapture = held.screenshotCapture
        return .success(adopted)
    }
}
