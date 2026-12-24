import AmooCore
import CompanionProtocol
import Foundation
import IOSDriver
import TestSession

extension DefaultSessionBootstrapper {
    /// Background input on a Mac without Accessibility and Screen Recording would run every step in
    /// the foreground, so the session refuses to start and names what to grant.
    static func checkMacInputPermissions(
        _ request: SessionBootstrapRequest,
        input: any MacBackgroundInputting = SystemMacBackgroundInput()
    ) throws {
        guard request.platform == .macos, request.macInput == .background else { return }
        let missing = input.missingPermissions()
        guard missing.isEmpty else {
            throw BootstrapError.launchFailed(
                "mac_input background needs \(missing.joined(separator: " and ")) for the app amoo runs in."
                    + " Grant it in System Settings > Privacy & Security and restart that app,"
                    + " or start the session without mac_input."
            )
        }
    }

    func waitForScreenReady(driver: any PlatformDriver) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(screenStabilizationTimeoutSeconds)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            do {
                let observation = try await OperationDeadline.read(until: deadline) { try await driver.observeScreen() }
                if !observation.hierarchy.children.isEmpty {
                    return true
                }
                try await Task.sleep(until: min(deadline, .now + .milliseconds(300)), clock: .continuous)
            } catch is CancellationError {
                throw CancellationError()
            } catch { try await Task.sleep(until: min(deadline, .now + .milliseconds(300)), clock: .continuous) }
        }
        return false
    }

    func waitForCompanionReady(_ companion: any CompanionClient) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        var lastError: (any Error)?
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            do {
                let capabilities = try await OperationDeadline
                    .read(until: deadline) { try await companion.getCapabilities() }
                guard capabilities.contains(where: { $0.key == "protocol.amoo.v1" && $0.supported }) else {
                    throw BootstrapError.connectionFailed(
                        "Companion protocol is incompatible with this Amoo CLI. Update/reinstall the companion "
                            + "with `amoo companion install --platform ios` (or android), then restart the session."
                    )
                }
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as BootstrapError {
                throw error
            } catch {
                if error.localizedDescription.localizedCaseInsensitiveContains("rpc isn't implemented")
                    || error.localizedDescription.localizedCaseInsensitiveContains("unimplemented") {
                    throw BootstrapError.connectionFailed(
                        "The running companion does not implement the RPCs required by this Amoo CLI. "
                            + "Update/reinstall it with `amoo companion install --platform ios` (or android)."
                    )
                }
                lastError = error
                try await Task.sleep(until: min(deadline, .now + .milliseconds(300)), clock: .continuous)
            }
        }
        throw BootstrapError.connectionFailed(
            lastError?.localizedDescription ?? "Companion gRPC readiness timed out."
        )
    }
}
