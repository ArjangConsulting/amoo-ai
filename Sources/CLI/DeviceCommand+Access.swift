import AmooCore
import AmooTools
import AndroidDriver
import CompanionProtocol
import IOSDriver
import ProcessRunner
import StudioProtocol

extension DeviceCommandOptions {
    func acquireDeviceAccess(store: DeviceRuntimeStore = DeviceRuntimeStore()) throws -> DeviceAccessLock? {
        try acquireRuntimeDeviceAccess(deviceID: deviceID, runtimeID: runtimeID, store: store)
    }
}

func makeDeviceToolExecutor(_ options: DeviceCommandOptions, driver: any PlatformDriver) -> DriverToolExecutor {
    DriverToolExecutor(
        driver: driver,
        foreignBuildDetector: ForeignBuildDetector(),
        webInspector: makeWebInspecting(processRunner: SystemProcessRunner()),
        defaultPlatform: options.platform,
        defaultDeviceID: options.deviceID,
        credentialResolver: CredentialResolver(store: KeychainCredentialStore()),
        screenshotPolicy: { ScreenshotPolicy.resolve() },
        accessibilityPolicy: { AccessibilityCheckResolution.resolve() },
        runTelemetry: .persistent(),
        run: RunCapture(
            runID: options.runID,
            // A failed call keeps its screen unless the runtime or the project says otherwise. A Mac
            // capture shows the whole desktop, not an app under test, so it is never taken.
            screenshots: options.platform == .macos
                ? .off : options.screenshotCapture ?? ScreenshotPolicy.resolve().capture ?? .failures
        )
    )
}

func makeDeviceCommandDriver(
    _ options: DeviceCommandOptions,
    companion: GRPCCompanionClient
) async -> any PlatformDriver {
    switch options.platform {
    case .ios:
        await makeIOSDriver(companion: companion, deviceID: options.deviceID ?? "booted")
    case .android:
        AndroidDriver(companion: companion, inspectionMode: .productionDefault(), serial: options.deviceID)
    case .macos:
        IOSDriver.mac(companion: companion, input: registeredMacInput(port: options.port))
    }
}

/// How the Mac companion on `port` was told to deliver input (`companion start --mac-input`), so
/// every later call drives the way the companion was started. Foreground when it was not started
/// through `amoo companion start`.
func registeredMacInput(port: Int, registry: CompanionRegistry = CompanionRegistry()) -> MacInputMode {
    registry.registration(platform: CompanionPlatform.macos.rawValue, port: port)?.macInput
        .flatMap(MacInputMode.init(rawValue:)) ?? .foreground
}

/// Refuses a device another session controls, then guards a free device against simultaneous
/// control. The runtime's owner takes no lock: its runtime already is the exclusion, and its own
/// calls (a `screenshot` during a `flow`) may overlap. Returns `nil` when nothing needs holding.
func acquireRuntimeDeviceAccess(
    deviceID: String?,
    runtimeID: String?,
    store: DeviceRuntimeStore = DeviceRuntimeStore()
) throws -> DeviceAccessLock? {
    let presented = try presentedRuntime(flag: runtimeID, store: store)
    try enforceDeviceAccess(deviceID: deviceID, runtime: presented, store: store)
    guard let deviceID, deviceID != "booted" else { return nil }
    if case .owned = store.access(deviceID: deviceID, presenting: presented) {
        return nil
    }
    let access = try DeviceAccessLock(deviceID: deviceID, store: store)
    try enforceDeviceAccess(deviceID: deviceID, runtime: presented, store: store)
    return access
}
