import AmooCore
import AmooLogging
import AmooTools
import Foundation

private let envUpLogger = AmooLogger.forType(EnvUpOptions.self)

/// `runtime` with the companion port it will serve on: the caller's `--port`, the one it already
/// has, or the first free one, chosen and recorded under one lock so another `env up` choosing at
/// the same moment skips it. `port` stays `nil` when none is free.
func reservingCompanionPort(
    _ options: EnvUpOptions,
    runtime: DeviceRuntime,
    store: DeviceRuntimeStore
) async throws -> DeviceRuntime {
    var runtime = runtime
    if let port = options.port ?? runtime.port {
        runtime.port = port
        return runtime
    }
    let allocation = try await RuntimeAllocationLock.acquire("port", in: store.directory)
    defer { allocation.release() }
    let reservedPorts = Set(store.all().compactMap(\.port))
    guard let port = await pickFreeCompanionPort(reservedPorts: reservedPorts, isListening: {
        await isTCPPortReachable(host: "127.0.0.1", port: $0, timeoutSeconds: 0.3)
    }) else { return runtime }
    runtime.port = port
    envUpLogger.info("Reserved a companion port", context: "runtime=\(runtime.id) port=\(port)")
    return try store.refresh(runtime)
}

/// Removes run screenshot folders untouched for `runScreenshotRetention`, keeping every live runtime's.
func pruneRunScreenshots(store: DeviceRuntimeStore) {
    let live = Set(store.all().compactMap(\.runID))
    let removed = DriverToolExecutor.pruneScratchScreenshots(olderThan: runScreenshotRetention, keeping: live)
    if removed > 0 {
        envUpLogger.info("Pruned old run screenshots", context: "folders=\(removed)")
    }
}

/// How long a run's screenshots are kept after their last write.
let runScreenshotRetention: TimeInterval = 7 * 24 * 3600
