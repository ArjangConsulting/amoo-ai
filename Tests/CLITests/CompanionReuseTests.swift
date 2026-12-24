import AmooCore
@testable import CLI
import CompanionProtocol
import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2
import GRPCService
import TestCommons
import XCTest

/// What a start records of its companion's build describes the one that runs, not the one on disk.
final class CompanionReuseTests: XCTestCase {
    private struct ReadyCompanion: CompanionClient {
        func getCapabilities() async throws -> [CapabilityDescriptor] {
            [CapabilityDescriptor(key: "protocol.amoo.v1", tier: .required, supported: true)]
        }

        func startSession() async throws {}
        func endSession() async throws {}
        func tap(at _: Point) async throws {}
        func swipe(from _: Point, to _: Point, duration _: Duration) async throws {}
        func typeText(_: String) async throws {}
        func pressBack() async throws {}
        func getScreenContext() async throws -> ScreenContext {
            ScreenContext(summary: "ready")
        }
    }

    /// Runs `body` with the port of a companion that is already serving.
    private func withRunningCompanion(_ body: (Int) async throws -> Void) async throws {
        let transport = HTTP2ServerTransport.Posix(
            address: .ipv4(host: "127.0.0.1", port: 0), transportSecurity: .plaintext
        )
        let server = GRPCServer(
            transport: transport, services: [CompanionServiceHandler(companion: ReadyCompanion())]
        )
        let serving = Task { try await server.serve() }
        defer { serving.cancel() }
        let address = try await transport.listeningAddress
        let port = try XCTUnwrap(address.ipv4?.port)
        try await body(port)
    }

    /// The real readiness check, asked again until it passes: the server is known to be serving, but on a
    /// loaded machine it can miss the check's short deadlines, and the manager would then launch another.
    @Sendable
    private static func answersEventually(host: String, port: Int) async -> Bool {
        let ready = try? await waitUntil(timeout: .seconds(60)) {
            await isCompanionReady(host: host, port: port)
        } matching: { $0 }
        return ready ?? false
    }

    /// A checkout whose Android build is older than its sources when `stale`.
    private func companionDirectory(stale: Bool) throws -> String {
        let companion = try makeScratchDirectory().url
        let files = [
            ("app/src/main/Companion.kt", 2.0),
            ("app/build/outputs/apk/debug/app-debug.apk", stale ? 1 : 3),
            ("app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk", stale ? 1 : 3)
        ]
        for (path, modified) in files {
            let url = companion.appending(path: path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data("x".utf8).write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: url.path
            )
        }
        return companion.path
    }

    private func recordedStaleness(
        before: Bool?,
        staleOnDisk: Bool,
        force: Bool
    ) async throws -> Bool? {
        let registry = try CompanionRegistry(directory: makeScratchDirectory().url)
        let directory = try companionDirectory(stale: staleOnDisk)
        var recorded: Bool?
        try await withRunningCompanion { port in
            registry.register(CompanionRegistration(
                pid: getpid(),
                platform: "android",
                deviceID: "emulator-5554",
                port: port,
                startedAt: Date(),
                staleBuild: before
            ))
            let manager = AndroidCompanionManager(
                processRunner: MockCLIProcessRunner(results: []), isReady: Self.answersEventually
            )
            let config = AndroidCompanionConfig(port: port, companionDir: directory, serial: "emulator-5554")
            XCTAssertEqual(manager.isBuildStale(config: config), staleOnDisk)
            let record = registerCompanionProcess(
                platform: .android, deviceID: "emulator-5554", port: port, appID: nil, registry: registry
            )
            try await manager.ensureRunning(config: config, force: force, recordedIn: record)
            recorded = registry.registration(platform: "android", port: port)?.staleBuild
        }
        return recorded
    }

    func testAReusedCompanionKeepsWhatWasRecordedOfIt() async throws {
        for before in [true, false, nil] {
            for staleOnDisk in [true, false] {
                let recorded = try await recordedStaleness(before: before, staleOnDisk: staleOnDisk, force: false)
                XCTAssertEqual(recorded, before, "staleOnDisk=\(staleOnDisk)")
            }
        }
    }

    func testALaunchedCompanionIsRecordedAsTheBuildOnDisk() async throws {
        for staleOnDisk in [true, false] {
            let recorded = try await recordedStaleness(before: !staleOnDisk, staleOnDisk: staleOnDisk, force: true)
            XCTAssertEqual(recorded, staleOnDisk)
        }
    }
}
