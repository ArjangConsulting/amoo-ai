import AmooCore
import Foundation

/// Startup errors retain their failed stage across the CLI/bootstrapper boundary.
public protocol SessionStartupFailure: Error {
    var startupStage: String { get }
}

/// Produces fully configured drivers for new sessions. Implemented in the CLI
/// layer so the tool executor stays decoupled from the build toolchain.
public protocol SessionBootstrapper: Sendable {
    /// Boot/select a device, ensure the companion is reachable, install + launch
    /// the app, and return a ready-to-use driver bound to that session.
    func bootstrap(_ request: SessionBootstrapRequest) async throws -> BootstrapResult

    /// Enumerate currently usable devices for the given platform (or all when nil).
    func listDevices(platform: Platform?) async throws -> [DeviceInfo]

    /// Advisory ownership snapshot; acquisition still checks the live lock.
    func deviceLeases() async -> [String: SessionDeviceLease]

    /// Like `listDevices(platform:)`, but when `includeOffline` is true also reports installed
    /// simulators/emulators that are not currently booted. Defaults to `listDevices(platform:)`.
    func listDevices(platform: Platform?, includeOffline: Bool) async throws -> [DeviceInfo]

    /// Boot the simulator/emulator matching `hint` (a UDID/serial, a name, or the class hints
    /// `"simulator"` / `"device"`), or resolve it if already running, and return its info.
    /// Defaults to throwing — only a bootstrapper wired to the build toolchain can do this.
    func bootDevice(hint: String, platform: Platform) async throws -> DeviceInfo

    /// Kick off building + installing the companion test bundle in the background and return
    /// immediately. Poll `companionStatus` for progress. Defaults to throwing.
    func warmCompanion(platform: Platform, deviceHint: String?, appID: String?) async throws -> String

    /// A one-line, non-blocking report of where the companion is: reachable, built, building,
    /// failed, or not started. Defaults to throwing.
    func companionStatus(platform: Platform, deviceHint: String?) async throws -> String

    /// Stops the companion a session on `deviceID` left running, now rather than after the idle
    /// timeout. Defaults to doing nothing.
    func stopCompanion(platform: Platform, deviceID: String) async

    /// Stops and forgets the companion for a device — including one a dead amoo process left behind —
    /// so the next `start_session` launches a fresh one. Defaults to throwing.
    func resetCompanion(platform: Platform, deviceHint: String?) async throws -> String
}

public extension SessionBootstrapper {
    func deviceLeases() async -> [String: SessionDeviceLease] {
        [:]
    }

    func listDevices(platform: Platform?, includeOffline _: Bool) async throws -> [DeviceInfo] {
        try await listDevices(platform: platform)
    }

    func bootDevice(hint _: String, platform _: Platform) async throws -> DeviceInfo {
        throw SessionBootstrapError.unsupported
    }

    func warmCompanion(platform _: Platform, deviceHint _: String?, appID _: String?) async throws -> String {
        throw SessionBootstrapError.unsupported
    }

    func companionStatus(platform _: Platform, deviceHint _: String?) async throws -> String {
        throw SessionBootstrapError.unsupported
    }

    func stopCompanion(platform _: Platform, deviceID _: String) async {}

    func resetCompanion(platform _: Platform, deviceHint _: String?) async throws -> String {
        throw SessionBootstrapError.unsupported
    }
}

public enum SessionBootstrapError: Error, CustomStringConvertible {
    /// The active bootstrapper is not wired to the build toolchain, so it cannot boot a device by
    /// hint or manage the companion lifecycle directly.
    case unsupported
    case freshInstallRequiresArtifact

    public var description: String {
        switch self {
        case .freshInstallRequiresArtifact:
            "freshInstall requires a build artifact; no app data was removed."
        case .unsupported:
            "This server is not configured for device/companion management; do it from the CLI instead."
        }
    }
}

/// Groups the parameters needed to bootstrap a new test session.
public struct SessionBootstrapRequest: Sendable {
    public let appID: String
    public let platform: Platform
    public let deviceHint: String?
    public let buildPath: String?
    /// Remove the app and local data before reinstalling the supplied artifact.
    public let freshInstall: Bool
    public let buildMode: SessionBuildMode
    public let arguments: [String]
    public let environment: [String: String]
    /// Explicit companion port for this session. `nil` lets the bootstrapper choose a per-device
    /// port, so sessions on different simulators/emulators can run side by side.
    public let port: Int?
    /// How input reaches the app on this Mac (`platform` macOS only).
    public let macInput: MacInputMode

    public init(
        appID: String,
        platform: Platform,
        deviceHint: String? = nil,
        buildPath: String? = nil,
        buildMode: SessionBuildMode = .auto,
        freshInstall: Bool = false,
        arguments: [String] = [],
        environment: [String: String] = [:],
        port: Int? = nil,
        macInput: MacInputMode = .foreground
    ) {
        self.port = port
        self.macInput = macInput
        self.appID = appID
        self.platform = platform
        self.deviceHint = deviceHint
        self.buildPath = buildPath
        self.buildMode = buildMode
        self.freshInstall = freshInstall
        self.arguments = arguments
        self.environment = environment
    }
}

public struct BootstrapResult: Sendable {
    public let driver: any PlatformDriver
    public let deviceID: String
    public let platform: Platform
    public let appArtifactSHA256: String?
    public let startup: AppStartupState?
    /// Releases per-session resources (e.g. the gRPC client connection).
    /// Does NOT tear down the companion process itself — that stays alive for reuse.
    public let cleanup: @Sendable () async -> Void

    public init(
        driver: any PlatformDriver,
        deviceID: String,
        platform: Platform,
        appArtifactSHA256: String? = nil,
        startup: AppStartupState? = nil,
        cleanup: @escaping @Sendable () async -> Void
    ) {
        self.driver = driver
        self.deviceID = deviceID
        self.platform = platform
        self.appArtifactSHA256 = appArtifactSHA256
        self.startup = startup
        self.cleanup = cleanup
    }
}
